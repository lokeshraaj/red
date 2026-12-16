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
python3 -m pip install --user --break-system-packages "$PMB_SRC" mkbootimg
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
  --add=alpine-baselayout,busybox,busybox-openrc,musl,openrc,openssh-server,openssh-client,iproute2,iw,wpa_supplicant,v4l-utils,kmod,linux-postmarketos-qcom-msm89x7,firmware-qcom-adreno-a300 \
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
sudo chroot "$ROOTFS_STAGE" /usr/bin/ssh-keygen -A || true
sudo chroot "$ROOTFS_STAGE" /bin/busybox --list | grep -E '^(udhcpd|sh|mount|ip)$' || true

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
mkbootimg \
  --kernel "$OUT_DIR/Image.gz-dtb" \
  --ramdisk "$OUT_DIR/initramfs.cpio.gz" \
  --cmdline "$CMDLINE" \
  --header_version 0 \
  --pagesize 2048 \
  --base 0x80000000 \
  --kernel_offset 0x00008000 \
  --ramdisk_offset 0x01000000 \
  --tags_offset 0x00000100 \
  --output "$OUT_DIR/alpine-ramboot.img"

echo "=== 8. Verifying generated boot.img header, architecture, sizes & SHA-256 ==="
python3 - "$OUT_DIR/alpine-ramboot.img" "$UNCOMPRESSED_ROOTFS_KB" << 'PYEOF' | tee "$OUT_DIR/ramboot-verification-report.txt"
import os, struct, sys

img_path = sys.argv[1]
rootfs_kb = int(sys.argv[2])
with open(img_path, "rb") as f:
    hdr = f.read(1632)

magic = hdr[0:8].decode("ascii", "replace")
k_size, k_addr, r_size, r_addr, s_size, s_addr, t_addr, pg_sz, hdr_ver, os_ver = struct.unpack("<10I", hdr[8:48])
cmdline = hdr[64:576].split(b"\x00", 1)[0].decode("ascii", "replace")
total_bytes = os.path.getsize(img_path)

print(f"Boot Image        : {os.path.basename(img_path)} ({total_bytes} bytes / {total_bytes/1048576:.2f} MiB)")
print(f"Magic             : {magic}")
print(f"Header Version    : {hdr_ver}")
print(f"Page Size         : {pg_sz}")
print(f"Kernel Size       : {k_size} bytes ({k_size/1048576:.2f} MiB)")
print(f"Kernel Addr       : 0x{k_addr:08X} (end=0x{k_addr + k_size:08X})")
print(f"Ramdisk Size      : {r_size} bytes ({r_size/1048576:.2f} MiB)")
print(f"Ramdisk Addr      : 0x{r_addr:08X}")
print(f"Tags Addr         : 0x{t_addr:08X}")
print(f"Cmdline           : {cmdline}")
print(f"Uncompressed Root : {rootfs_kb} KiB ({rootfs_kb/1024:.2f} MiB)")
assert magic == "ANDROID!", "Invalid magic!"
assert hdr_ver == 0 and pg_sz == 2048, "Header mismatch!"
assert k_addr == 0x80008000 and r_addr == 0x81000000 and t_addr == 0x80000100, "Address mismatch!"
assert k_addr + k_size < r_addr, "Kernel overlaps ramdisk load address!"
assert total_bytes < 0x1ff00000, "Exceeds fastboot max-download-size!"
print("HEADER_ASSERTIONS : PASS")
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
