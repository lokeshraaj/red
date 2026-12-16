#!/usr/bin/env bash
set -euo pipefail

WORK_DIR="${PMB_WORK:-$HOME/.local/var/pmbootstrap}"
APORTS_DIR="${PMB_APORTS:-$HOME/pmaports}"
OUT_DIR="${RAMBOOT_OUT:-$PWD/out/ramboot-riva}"
ROOTFS_STAGE="$PWD/out/ramboot-rootfs"

rm -rf "$WORK_DIR" "$OUT_DIR" "$ROOTFS_STAGE"
mkdir -p "$OUT_DIR" "$ROOTFS_STAGE"

echo "=== 1. Installing pmbootstrap from official Nura/postmarketOS GitLab ==="
PMB_SRC="${PMB_SRC:-$HOME/pmbootstrap-src}"
rm -rf "$PMB_SRC"
git clone --depth 1 https://gitlab.nura.eco/nura/pmbootstrap.git "$PMB_SRC"
python3 -m pip install --user --break-system-packages "$PMB_SRC"
export PATH="$HOME/.local/bin:$PATH"
pmbootstrap --version

echo "=== 2. Cloning pmaports (edge) & inspecting kernel RD compression ==="
if [ ! -d "$APORTS_DIR/.git" ]; then
  git clone --depth 1 https://gitlab.nura.eco/nura/pmaports.git "$APORTS_DIR"
fi

KCFG="$APORTS_DIR/device/testing/linux-postmarketos-qcom-msm89x7/config-postmarketos-qcom-msm89x7.aarch64"
echo "Kernel initramfs decompression support:"
grep -E 'CONFIG_RD_(GZIP|XZ|LZ4|ZSTD)=' "$KCFG" || true
echo "Kernel USB gadget & networking support:"
grep -E 'CONFIG_(USB_G_NCM|USB_ETH|USB_ETH_RNDIS|USB_CONFIGFS|USB_CONFIGFS_RNDIS|USB_CONFIGFS_NCM|DEVTMPFS|TMPFS|BLK_DEV_INITRD|ARM64_VA_BITS)=' "$KCFG" || true

echo "=== 3. Configuring pmbootstrap for qcom-msm89x7 (aarch64) ==="
mkdir -p "$HOME/.config"
cat << EOF > "$HOME/.config/pmbootstrap_v3.cfg"
[pmbootstrap]
aports = $APORTS_DIR
work = $WORK_DIR
device = qcom-msm89x7
ui = none
user = riva
hostname = riva-alpine-ram
jobs = 4
ssh_keys = False
EOF
yes "" | pmbootstrap init || true

echo "=== 4. Installing kernel + DTB + minimal Alpine packages into chroot ==="
pmbootstrap --details-to-stdout -y chroot --suffix=rootfs_qcom-msm89x7 \
  --add=alpine-baselayout,busybox,busybox-extras,busybox-openrc,musl,openrc,openssh-server,openssh-client,iproute2,iw,wpa_supplicant,v4l-utils,kmod,linux-postmarketos-qcom-msm89x7,firmware-qcom-adreno-a300 \
  -- /bin/sh -c '
    echo "Installed kernel packages:"
    apk info | grep -E "linux-postmarketos|firmware-qcom|openssh|wpa_supplicant|v4l-utils" || true
    # Fetch only relevant MSM8917/8916 firmware (venus-1.8, wcnss) without keeping unrelated 150MB+ SoC blobs
    if apk add --no-cache linux-firmware-qcom; then
      mkdir -p /tmp/keep-fw
      for pat in venus-1.8 msm8916 msm8917 wcnss a300; do
        find /lib/firmware /usr/lib/firmware -iname "*${pat}*" -exec cp -a --parents {} /tmp/keep-fw/ \; 2>/dev/null || true
      done
      apk del linux-firmware-qcom
      if [ -d /tmp/keep-fw/lib/firmware ] || [ -d /tmp/keep-fw/usr/lib/firmware ]; then
        cp -a /tmp/keep-fw/* / 2>/dev/null || true
      fi
      rm -rf /tmp/keep-fw
    fi
    ls -la /lib/firmware/qcom /usr/lib/firmware/qcom 2>/dev/null | head -n 30 || true
  '

CHROOT="$WORK_DIR/chroot_rootfs_qcom-msm89x7"
echo "Kernel & DTB inside chroot:"
ls -lh "$CHROOT/boot/"
find "$CHROOT/boot" -name "*xiaomi-riva*" -exec ls -lh {} +

echo "=== 5. Extracting minimal Alpine rootfs into RAM-only initramfs tree ==="
# Copy chroot filesystem excluding /boot (kernel/dtb go in boot.img header), caches, and dev/proc/sys
sudo rsync -a \
  --exclude='/boot/*' \
  --exclude='/var/cache/apk/*' \
  --exclude='/proc/*' \
  --exclude='/sys/*' \
  --exclude='/dev/*' \
  --exclude='/tmp/*' \
  --exclude='/run/*' \
  "$CHROOT/" "$ROOTFS_STAGE/"

sudo mkdir -p "$ROOTFS_STAGE"/{proc,sys,dev,dev/pts,tmp,run,mnt,var/run,root/.ssh}
sudo chmod 1777 "$ROOTFS_STAGE/tmp"
sudo mknod -m 666 "$ROOTFS_STAGE/dev/null" c 1 3 || true
sudo mknod -m 666 "$ROOTFS_STAGE/dev/zero" c 1 5 || true
sudo mknod -m 600 "$ROOTFS_STAGE/dev/console" c 5 1 || true
sudo mknod -m 666 "$ROOTFS_STAGE/dev/tty" c 5 0 || true

# Configure networking, SSH, and RAM-only /init (NEVER mounts eMMC mmcblk0!)
sudo tee "$ROOTFS_STAGE/etc/hostname" >/dev/null << 'EOF'
riva-alpine-ram
EOF

sudo tee "$ROOTFS_STAGE/etc/hosts" >/dev/null << 'EOF'
127.0.0.1 localhost riva-alpine-ram
EOF

sudo tee "$ROOTFS_STAGE/etc/resolv.conf" >/dev/null << 'EOF'
nameserver 1.1.1.1
nameserver 8.8.8.8
EOF

# Set root password 'alpine' and allow SSH login for diagnostics
sudo chroot "$ROOTFS_STAGE" /bin/sh -c "echo 'root:alpine' | chpasswd"
if [ -f "$ROOTFS_STAGE/etc/ssh/sshd_config" ]; then
  sudo sed -i 's/^#*PermitRootLogin.*/PermitRootLogin yes/' "$ROOTFS_STAGE/etc/ssh/sshd_config"
  sudo sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication yes/' "$ROOTFS_STAGE/etc/ssh/sshd_config"
fi
sudo chroot "$ROOTFS_STAGE" /usr/bin/ssh-keygen -A
ls -la "$ROOTFS_STAGE/etc/ssh/ssh_host_"*
sudo chroot "$ROOTFS_STAGE" /bin/sh -c "command -v udhcpd && command -v sshd && command -v iw && command -v v4l2-ctl"

sudo tee "$ROOTFS_STAGE/init" >/dev/null << 'EOF'
#!/bin/sh
# 100% RAM-Only Native Alpine Linux /init for Xiaomi Redmi 5A (riva)
# STRICT GUARD: Does NOT mount /dev/mmcblk0* (Android eMMC untouched).
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev 2>/dev/null || true
mkdir -p /dev/pts /dev/shm /run /tmp /var/run/sshd
mount -t devpts devpts /dev/pts
mount -t tmpfs tmpfs /run
mount -t tmpfs tmpfs /tmp

hostname -F /etc/hostname 2>/dev/null || hostname riva-alpine-ram
ip link set lo up

# Load core mainline modules (never mounting eMMC)
KVER=$(uname -r)
for mod in usb_f_rndis g_ether qcom_wcnss_pil wcn36xx venus_core venus_enc venus_dec qcom_camss; do
  modprobe "$mod" 2>/dev/null || true
done

# Bring up USB gadget networking (172.16.42.1/24) via ConfigFS if g_ether didn't auto-create usb0
mkdir -p /sys/kernel/config
mount -t configfs none /sys/kernel/config 2>/dev/null || true
if ! ip link show usb0 >/dev/null 2>&1 && [ -d /sys/kernel/config/usb_gadget ]; then
  UDC=$(ls /sys/class/udc 2>/dev/null | head -n1)
  if [ -n "$UDC" ] && [ ! -d /sys/kernel/config/usb_gadget/g1 ]; then
    mkdir -p /sys/kernel/config/usb_gadget/g1
    cd /sys/kernel/config/usb_gadget/g1
    echo 0x18d1 > idVendor
    echo 0x4ee7 > idProduct
    mkdir -p strings/0x409
    echo "riva-ram" > strings/0x409/serialnumber
    echo "Alpine" > strings/0x409/manufacturer
    echo "Redmi 5A Alpine RAM" > strings/0x409/product
    mkdir -p functions/rndis.usb0 configs/c.1/strings/0x409
    echo "RNDIS" > configs/c.1/strings/0x409/configuration
    ln -s functions/rndis.usb0 configs/c.1/ 2>/dev/null || true
    echo "$UDC" > UDC 2>/dev/null || true
    cd /
  fi
fi

if ip link show usb0 >/dev/null 2>&1; then
  ip addr add 172.16.42.1/24 dev usb0 2>/dev/null || true
  ip link set usb0 up
  # Serve DHCP lease to Windows USB RNDIS host (172.16.42.2)
  cat << 'UDHCPD' > /tmp/udhcpd.conf
start 172.16.42.2
end 172.16.42.10
interface usb0
option subnet 255.255.255.0
option lease 86400
UDHCPD
  udhcpd -S /tmp/udhcpd.conf 2>/dev/null || true
fi

# Start OpenSSH daemon
/usr/sbin/sshd -E /tmp/sshd.log 2>/dev/null || /usr/sbin/sshd 2>/dev/null || true

echo "=== Redmi 5A Native Alpine RAM Boot Ready (Zero eMMC Mounted) ===" > /dev/kmsg 2>/dev/null || true
echo "Kernel: $(uname -a)"
free -m

# Interactive fallback shell on console/tty0 while keeping init alive as PID 1
while true; do
  /bin/sh
  sleep 1
done
EOF
sudo chmod 0755 "$ROOTFS_STAGE/init"

# Prune unneeded docs/man/locales to keep RAM footprint tiny
sudo rm -rf "$ROOTFS_STAGE/usr/share/man" "$ROOTFS_STAGE/usr/share/doc" "$ROOTFS_STAGE/usr/share/info"

UNCOMPRESSED_ROOTFS_KB=$(sudo du -sk "$ROOTFS_STAGE" | awk '{print $1}')
echo "Uncompressed Alpine rootfs size: ${UNCOMPRESSED_ROOTFS_KB} KiB"

echo "=== 6. Packing initramfs.cpio.gz ==="
(
  cd "$ROOTFS_STAGE"
  sudo find . -print0 | sudo cpio --null -ov --format=newc 2>/dev/null | gzip -9 > "$OUT_DIR/initramfs.cpio.gz"
)

echo "=== 7. Preparing Image.gz-dtb and Android boot.img (aboot header v0) ==="
VMLINUZ="$CHROOT/boot/vmlinuz"
DTB=$(find "$CHROOT/boot" -name "msm8917-xiaomi-riva.dtb" | head -n1)
if [ -z "$DTB" ] || [ ! -f "$VMLINUZ" ]; then
  echo "ERROR: Missing vmlinuz or msm8917-xiaomi-riva.dtb!"
  exit 1
fi

file "$VMLINUZ"
if file "$VMLINUZ" | grep -qi "gzip compressed"; then
  cp "$VMLINUZ" "$OUT_DIR/Image.gz"
else
  gzip -9 -c "$VMLINUZ" > "$OUT_DIR/Image.gz"
fi
cp "$DTB" "$OUT_DIR/msm8917-xiaomi-riva.dtb"
cat "$OUT_DIR/Image.gz" "$OUT_DIR/msm8917-xiaomi-riva.dtb" > "$OUT_DIR/Image.gz-dtb"

CMDLINE="earlycon=msm_hsl_uart,0x78b0000 console=ttyMSM0,115200 console=tty0 PMOS_NO_OUTPUT_REDIRECT"
python3 - "$OUT_DIR/Image.gz-dtb" "$OUT_DIR/initramfs.cpio.gz" "$CMDLINE" "$OUT_DIR/alpine-ramboot.img" << 'MKBOOTPY'
import hashlib, struct, sys

k_path, r_path, cmdline, out_path = sys.argv[1:5]
with open(k_path, "rb") as f:
    kernel = f.read()
with open(r_path, "rb") as f:
    ramdisk = f.read()

page_size = 2048
base = 0x80000000
k_addr = base + 0x00008000
r_addr = base + 0x02000000  # 32 MiB offset avoids 25.7 MiB uncompressed kernel overlap & stays below 0x84A00000
s_addr = 0x00000000
t_addr = base + 0x00000100

cmd_bytes = cmdline.encode("ascii")
if len(cmd_bytes) > 512 + 1024 - 1:
    raise ValueError("cmdline too long")
cmd_main = cmd_bytes[:512].ljust(512, b"\x00")
cmd_extra = cmd_bytes[512:].ljust(1024, b"\x00")

sha = hashlib.sha1()
for data in (kernel, ramdisk):
    sha.update(data)
    sha.update(struct.pack("<I", len(data)))
# Second stage empty (size 0)
sha.update(struct.pack("<I", 0))
id_digest = sha.digest().ljust(32, b"\x00")

def pad_page(buf):
    rem = len(buf) % page_size
    return buf if rem == 0 else buf + b"\x00" * (page_size - rem)

hdr = struct.pack(
    "<8s10I16s512s32s1024s",
    b"ANDROID!",
    len(kernel), k_addr,
    len(ramdisk), r_addr,
    0, s_addr,
    t_addr, page_size, 0, 0,
    b"",
    cmd_main,
    id_digest,
    cmd_extra,
)
assert len(hdr) == 1632, f"Unexpected header size {len(hdr)}"

with open(out_path, "wb") as f:
    f.write(pad_page(hdr))
    f.write(pad_page(kernel))
    f.write(pad_page(ramdisk))
MKBOOTPY

echo "=== 8. Verifying generated boot.img header, architecture, sizes & SHA-256 ==="
python3 - "$OUT_DIR/alpine-ramboot.img" "$UNCOMPRESSED_ROOTFS_KB" "$OUT_DIR/Image.gz" "$OUT_DIR/msm8917-xiaomi-riva.dtb" "$OUT_DIR/initramfs.cpio.gz" << 'PYEOF' | tee "$OUT_DIR/ramboot-verification-report.txt"
import gzip, os, struct, sys

img_path, rootfs_kb, gz_path, dtb_path, rd_path = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5]
with open(img_path, "rb") as f:
    hdr = f.read(1632)
with gzip.open(gz_path, "rb") as gz:
    uncomp_k = len(gz.read())

magic = hdr[0:8].decode("ascii", "replace")
k_size, k_addr, r_size, r_addr, s_size, s_addr, t_addr, pg_sz, hdr_ver, os_ver = struct.unpack("<10I", hdr[8:48])
cmdline = (hdr[64:576] + hdr[608:1632]).split(b"\x00", 1)[0].decode("ascii", "replace")
total_bytes = os.path.getsize(img_path)

print(f"Boot Image         : {os.path.basename(img_path)} ({total_bytes} bytes / {total_bytes/1048576:.2f} MiB)")
print(f"Magic              : {magic}")
print(f"Header Version     : {hdr_ver}")
print(f"Page Size          : {pg_sz}")
print(f"Kernel Compressed  : {os.path.getsize(gz_path)} bytes ({os.path.getsize(gz_path)/1048576:.2f} MiB)")
print(f"Kernel Uncompressed: {uncomp_k} bytes ({uncomp_k/1048576:.2f} MiB)")
print(f"DTB Size           : {os.path.getsize(dtb_path)} bytes")
print(f"Kernel+DTB Packed  : {k_size} bytes ({k_size/1048576:.2f} MiB)")
print(f"Kernel Addr        : 0x{k_addr:08X} (uncompressed end=0x{k_addr + uncomp_k:08X})")
print(f"Ramdisk Compressed : {r_size} bytes ({r_size/1048576:.2f} MiB)")
print(f"Ramdisk Addr       : 0x{r_addr:08X} (end=0x{r_addr + r_size:08X})")
print(f"Tags Addr          : 0x{t_addr:08X}")
print(f"Cmdline            : {cmdline}")
print(f"Uncompressed Root  : {rootfs_kb} KiB ({rootfs_kb/1024:.2f} MiB)")
assert magic == "ANDROID!", "Invalid magic!"
assert hdr_ver == 0 and pg_sz == 2048, "Header mismatch!"
assert k_addr == 0x80008000 and r_addr == 0x82000000 and t_addr == 0x80000100, "Address mismatch!"
assert k_addr + uncomp_k < r_addr, "Uncompressed kernel overlaps ramdisk load address!"
assert r_addr + r_size < 0x84A00000, "Ramdisk overlaps qseecom_mem (0x84A00000)!"
assert total_bytes < 0x1ff00000, "Exceeds fastboot max-download-size!"
print("HEADER_ASSERTIONS  : PASS")
PYEOF

echo "Architecture check inside initramfs rootfs:" | tee -a "$OUT_DIR/ramboot-verification-report.txt"
file "$ROOTFS_STAGE/bin/busybox" "$ROOTFS_STAGE/usr/sbin/sshd" | tee -a "$OUT_DIR/ramboot-verification-report.txt"
file "$ROOTFS_STAGE/bin/busybox" | grep -q "ARM aarch64"

(
  cd "$OUT_DIR"
  rm -f Image.gz msm8917-xiaomi-riva.dtb Image.gz-dtb initramfs.cpio.gz
  sha256sum alpine-ramboot.img ramboot-verification-report.txt > SHA256SUMS
  ls -lh
  cat SHA256SUMS
)
