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
  --add=alpine-baselayout,busybox,busybox-extras,busybox-openrc,musl,openrc,openssh-server,openssh-keygen,iproute2,iw,v4l-utils,kmod,linux-postmarketos-qcom-msm89x7,firmware-qcom-adreno-a300 \
  -- /bin/sh -c '
    echo "Installed kernel packages:"
    apk info | grep -E "linux-postmarketos|firmware-qcom|openssh|iw|v4l-utils" || true
    # Fetch only relevant MSM8917/8916 firmware (venus-1.8, a300) cleanly
    if apk add --no-cache linux-firmware-qcom; then
      mkdir -p /tmp/keep-fw
      for pat in venus-1.8 msm8917 a300; do
        find /lib/firmware /usr/lib/firmware -iname "*${pat}*" -exec cp -a --parents {} /tmp/keep-fw/ \; 2>/dev/null || true
      done
      apk del linux-firmware-qcom
      if [ -d /tmp/keep-fw/lib/firmware ] || [ -d /tmp/keep-fw/usr/lib/firmware ]; then
        cp -a /tmp/keep-fw/* / 2>/dev/null || true
      fi
      rm -rf /tmp/keep-fw
    fi
    # Symlink venus firmware at top-level /usr/lib/firmware where mainline qcom-venus requests venus.mdt/mbn
    if [ -d /usr/lib/firmware/qcom/venus-1.8 ]; then
      ln -sf qcom/venus-1.8/venus.mbn.zst /usr/lib/firmware/venus.mbn.zst
      ln -sf qcom/venus-1.8/venus.mdt.zst /usr/lib/firmware/venus.mdt.zst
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
sudo chroot "$ROOTFS_STAGE" /usr/sbin/sshd -t
sudo chroot "$ROOTFS_STAGE" /usr/bin/udhcpd --help >/dev/null 2>&1 || true

sudo tee "$ROOTFS_STAGE/usr/bin/ramboot-usb-net" >/dev/null << 'EOF'
#!/bin/sh
# Configure USB CDC-NCM gadget and host DHCP for Xiaomi Redmi 5A (riva, MSM8917)
# Supports RAMBOOT_SYS_DIR / RAMBOOT_RUN_DIR overrides for host-side sandbox tests.
set -eu

SYS_DIR="${RAMBOOT_SYS_DIR:-/sys}"
RUN_DIR="${RAMBOOT_RUN_DIR:-/run}"
UDC_WAIT_SECS="${RAMBOOT_UDC_WAIT:-5}"

echo "[usb-net] Step 1: Loading libcomposite and usb_f_ncm..."
modprobe libcomposite
modprobe usb_f_ncm

echo "[usb-net] Step 2: Ensuring ConfigFS is mounted..."
mkdir -p "$SYS_DIR/kernel/config"
if [ ! -d "$SYS_DIR/kernel/config/usb_gadget" ]; then
  mount -t configfs none "$SYS_DIR/kernel/config"
fi
GADGET_ROOT="$SYS_DIR/kernel/config/usb_gadget"
[ -d "$GADGET_ROOT" ] || { echo "[usb-net] ERROR: $GADGET_ROOT unavailable"; exit 1; }

echo "[usb-net] Step 3: Waiting for MSM8917 USB Device Controller (UDC)..."
UDC=""
i=0
while [ "$i" -lt "$UDC_WAIT_SECS" ]; do
  for cand in "$SYS_DIR"/class/udc/*; do
    [ -e "$cand" ] || continue
    cname=$(basename "$cand")
    case "$cname" in
      *ci_hdrc*|*78db000*) UDC="$cname"; break ;;
    esac
    [ -z "$UDC" ] && UDC="$cname"
  done
  [ -n "$UDC" ] && break
  i=$((i + 1))
  sleep 1
done
[ -n "$UDC" ] || { echo "[usb-net] ERROR: No UDC found in $SYS_DIR/class/udc"; exit 1; }
UDC_DRV=$(readlink -f "$SYS_DIR/class/udc/$UDC/device/driver" 2>/dev/null || echo "unknown")
echo "[usb-net] Selected UDC: $UDC (driver: $UDC_DRV)"

echo "[usb-net] Step 4: Creating CDC-NCM USB ConfigFS gadget (g1)..."
G="$GADGET_ROOT/g1"
if [ -d "$G" ] && [ -w "$G/UDC" ]; then
  echo "" > "$G/UDC" 2>/dev/null || true
fi
mkdir -p "$G"
echo "0x1d6b" > "$G/idVendor"
echo "0x0104" > "$G/idProduct"
echo "0x0200" > "$G/bcdUSB"
echo "0x0100" > "$G/bcdDevice"
echo "0xEF" > "$G/bDeviceClass"
echo "0x02" > "$G/bDeviceSubClass"
echo "0x01" > "$G/bDeviceProtocol"

mkdir -p "$G/strings/0x409"
echo "riva-alpine-01" > "$G/strings/0x409/serialnumber"
echo "Alpine-postmarketOS" > "$G/strings/0x409/manufacturer"
echo "Redmi 5A CDC-NCM" > "$G/strings/0x409/product"

mkdir -p "$G/functions/ncm.usb0"
echo "02:5a:52:49:56:01" > "$G/functions/ncm.usb0/dev_addr"
echo "02:5a:52:49:56:02" > "$G/functions/ncm.usb0/host_addr"

mkdir -p "$G/configs/c.1/strings/0x409"
echo "CDC NCM Ethernet" > "$G/configs/c.1/strings/0x409/configuration"
echo "0x80" > "$G/configs/c.1/bmAttributes"
echo "250" > "$G/configs/c.1/MaxPower"

if [ ! -e "$G/configs/c.1/ncm.usb0" ]; then
  ln -s "$G/functions/ncm.usb0" "$G/configs/c.1/ncm.usb0"
fi

echo "[usb-net] Step 5: Binding gadget g1 to UDC $UDC..."
echo "$UDC" > "$G/UDC"

echo "[usb-net] Step 6: Resolving NCM network interface..."
USB_IF=""
i=0
while [ "$i" -lt "$UDC_WAIT_SECS" ]; do
  if [ -r "$G/functions/ncm.usb0/ifname" ]; then
    cand=$(tr -d '\r\n' < "$G/functions/ncm.usb0/ifname")
    if [ -n "$cand" ] && [ -e "$SYS_DIR/class/net/$cand" ]; then
      USB_IF="$cand"
      break
    fi
  fi
  for net in usb0 usb1 ncm0 eth0; do
    if [ -e "$SYS_DIR/class/net/$net" ]; then
      USB_IF="$net"
      break 2
    fi
  done
  i=$((i + 1))
  sleep 1
done
[ -n "$USB_IF" ] || { echo "[usb-net] ERROR: NCM network interface not created"; exit 1; }
echo "[usb-net] Resolved USB interface: $USB_IF"

echo "[usb-net] Step 7: Configuring IP 172.16.42.1/24 on $USB_IF..."
ip addr flush dev "$USB_IF" 2>/dev/null || true
ip addr add 172.16.42.1/24 dev "$USB_IF"
ip link set "$USB_IF" up
ip addr show dev "$USB_IF"

echo "[usb-net] Step 8: Starting udhcpd on $USB_IF (172.16.42.2-172.16.42.10)..."
mkdir -p "$RUN_DIR"
cat << UDHCPD > "$RUN_DIR/udhcpd.conf"
start 172.16.42.2
end 172.16.42.10
interface $USB_IF
pidfile $RUN_DIR/udhcpd.pid
lease_file $RUN_DIR/udhcpd.leases
option subnet 255.255.255.0
option lease 86400
UDHCPD
: > "$RUN_DIR/udhcpd.leases"
udhcpd -S "$RUN_DIR/udhcpd.conf"
echo "[usb-net] Ready: $USB_IF -> 172.16.42.1/24 + DHCP active."
EOF
sudo chmod 0755 "$ROOTFS_STAGE/usr/bin/ramboot-usb-net"

sudo tee "$ROOTFS_STAGE/init" >/dev/null << 'EOF'
#!/bin/sh
# 100% RAM-Only Native Alpine Linux /init for Xiaomi Redmi 5A (riva)
# STRICT GUARD: Does NOT mount /dev/mmcblk0* (Android eMMC untouched).
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev 2>/dev/null || true
mkdir -p /dev/pts /dev/shm /run /tmp
mount -t devpts devpts /dev/pts
mount -t tmpfs tmpfs /run
mount -t tmpfs tmpfs /tmp

# Create SSH runtime directory strictly AFTER mounting tmpfs on /run
mkdir -p /run/sshd
chmod 0755 /run/sshd
chown 0:0 /run/sshd 2>/dev/null || true

LOG=/run/ramboot-init.log
log_msg() {
  echo "[ramboot] $1" >> "$LOG"
  echo "[ramboot] $1" > /dev/kmsg 2>/dev/null || echo "[ramboot] $1"
}

if [ ! -d /run/sshd ]; then
  log_msg "ERROR: /run/sshd missing after tmpfs mount!"
fi

hostname -F /etc/hostname 2>/dev/null || hostname riva-alpine-ram
ip link set lo up || log_msg "WARN: failed to bring up lo"

# Step 1: Configure USB CDC-NCM gadget + 172.16.42.1/24 + udhcpd BEFORE SSH
USB_NET_READY=0
if /usr/bin/ramboot-usb-net >> "$LOG" 2>&1; then
  if ip addr show 2>/dev/null | grep -q "172.16.42.1/24"; then
    USB_NET_READY=1
    log_msg "USB networking verified: 172.16.42.1/24 up."
  else
    log_msg "WARN: ramboot-usb-net exited 0 but 172.16.42.1/24 missing."
  fi
else
  log_msg "WARN: USB gadget setup failed; see $LOG for diagnostics."
fi

# Step 2: Start OpenSSH ONLY after networking and /run/sshd verification
if [ -d /run/sshd ]; then
  if [ "$USB_NET_READY" -eq 1 ]; then
    log_msg "Starting sshd after USB networking ready..."
  else
    log_msg "Starting sshd on loopback/console fallback (USB net unavailable)..."
  fi
  if /usr/sbin/sshd -E /run/sshd.log; then
    log_msg "sshd started successfully."
  else
    log_msg "ERROR: sshd failed to start (see /run/sshd.log)."
  fi
else
  log_msg "ERROR: Refusing to start sshd because /run/sshd does not exist."
fi

# Step 3: Optional non-blocking hardware modules (WCNSS Wi-Fi, Venus, CAMSS)
# Never blocks USB networking/SSH and never mounts Android eMMC firmware partitions.
for mod in qcom_wcnss_pil wcn36xx venus_core venus_enc venus_dec qcom_camss; do
  if modprobe "$mod" 2>>"$LOG"; then
    log_msg "Optional module loaded: $mod"
  else
    log_msg "Optional module skipped/unavailable (non-fatal): $mod"
  fi
done

log_msg "=== Redmi 5A Native Alpine RAM Boot Complete (Zero eMMC Mounted, usb_net=${USB_NET_READY}) ==="
echo "Kernel: $(uname -a)"
free -m

# Interactive fallback shell on console/tty0 while keeping init alive as PID 1
while true; do
  /bin/sh
  sleep 1
done
EOF
sudo chmod 0755 "$ROOTFS_STAGE/init"
sudo chroot "$ROOTFS_STAGE" /bin/sh -n /init
sudo chroot "$ROOTFS_STAGE" /bin/sh -n /usr/bin/ramboot-usb-net

# Strip QEMU, udev/hwdb, systemd libs, unused v4l2-utils tools & non-riva kernel modules so ramdisk stays < 18 MiB (0x83600000 + rsize < 0x84A00000)
sudo rm -f "$ROOTFS_STAGE"/usr/bin/qemu-* "$ROOTFS_STAGE"/bin/qemu-* \
  "$ROOTFS_STAGE"/usr/bin/eapol_test "$ROOTFS_STAGE"/usr/bin/edid-decode \
  "$ROOTFS_STAGE"/usr/bin/rds-ctl "$ROOTFS_STAGE"/usr/bin/cec-* \
  "$ROOTFS_STAGE"/usr/bin/dvb* "$ROOTFS_STAGE"/usr/bin/ir-* \
  "$ROOTFS_STAGE"/usr/bin/ivtv* "$ROOTFS_STAGE"/usr/bin/media-ctl \
  "$ROOTFS_STAGE"/usr/bin/cx18-ctl "$ROOTFS_STAGE"/usr/bin/decode_tm6000 \
  "$ROOTFS_STAGE"/usr/bin/udevadm "$ROOTFS_STAGE"/usr/bin/systemd* 2>/dev/null || true
sudo rm -rf "$ROOTFS_STAGE/etc/udev/hwdb.bin" "$ROOTFS_STAGE/usr/lib/udev" \
  "$ROOTFS_STAGE/usr/lib/systemd" "$ROOTFS_STAGE"/usr/lib/libsystemd* \
  "$ROOTFS_STAGE/usr/share/man" "$ROOTFS_STAGE/usr/share/doc" "$ROOTFS_STAGE/usr/share/info" \
  "$ROOTFS_STAGE/usr/lib/firmware/qcom/apq8016" 2>/dev/null || true

# Prune unrelated SoC/PC kernel modules while preserving exact transitive modules.dep closure for riva + USB NCM + camera + display
sudo python3 - "$ROOTFS_STAGE" << 'MODPRUNEEOF'
import os, sys
root = sys.argv[1]
mod_base = None
for cand in (os.path.join(root, "usr", "lib", "modules"), os.path.join(root, "lib", "modules")):
    if os.path.isdir(cand):
        for d in os.listdir(cand):
            if os.path.isfile(os.path.join(cand, d, "modules.dep")):
                mod_base = os.path.join(cand, d)
                break
    if mod_base:
        break
assert mod_base, "modules.dep not found"
dep_map = {}
with open(os.path.join(mod_base, "modules.dep"), encoding="utf-8") as f:
    for line in f:
        if ":" in line:
            m, deps = line.split(":", 1)
            dep_map[m.strip()] = [x.strip() for x in deps.split() if x.strip()]
seeds = ("usb_f_ncm", "usb_f_rndis", "libcomposite", "u_ether", "wcn36xx", "qcom_wcnss_pil", "wcnss_ctrl", "qcom-camss", "venus-", "msm.ko", "panel-xiaomi-riva")
kept = set()
stack = [m for m in dep_map if any(s in m for s in seeds)]
while stack:
    cur = stack.pop()
    if cur not in kept:
        kept.add(cur)
        stack.extend(dep_map.get(cur, []))
removed = 0
kdir = os.path.join(mod_base, "kernel")
for dirpath, _, filenames in os.walk(kdir):
    for fn in filenames:
        if fn.endswith((".ko", ".ko.zst", ".ko.gz", ".ko.xz")):
            full = os.path.join(dirpath, fn)
            rel = os.path.relpath(full, mod_base).replace("\\", "/")
            if rel not in kept:
                os.remove(full)
                removed += 1
print(f"Kernel modules pruned: kept {len(kept)}, removed {removed}")
MODPRUNEEOF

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

CMDLINE="earlycon=msm_hsl_uart,0x78b0000 console=ttyMSM0,115200 console=tty0 ignore_loglevel ramoops.mem_address=0xb0000000 ramoops.mem_size=0x800000 ramoops.console_size=0x80000 ramoops.record_size=0x20000 ramoops.dump_oops=1 PMOS_NO_OUTPUT_REDIRECT"
python3 - "$OUT_DIR/Image.gz-dtb" "$OUT_DIR/initramfs.cpio.gz" "$CMDLINE" "$OUT_DIR/alpine-ramboot.img" << 'MKBOOTPY'
import hashlib, struct, sys

k_path, r_path, cmdline, out_path = sys.argv[1:5]
with open(k_path, "rb") as f:
    kernel = f.read()
with open(r_path, "rb") as f:
    ramdisk = f.read()

page_size = 2048
base = 0x80000000
k_addr = base + 0x00200000  # 2 MiB-aligned for ARM64 Image (text_offset=0x0)
t_addr = base + 0x03400000  # Matches lk2nd/msm8952 ABOOT_FORCE_TAGS_ADDR (52 MiB)
r_addr = base + 0x03600000  # Matches lk2nd/msm8952 ABOOT_FORCE_RAMDISK_ADDR (54 MiB); must end < 0x84A00000
s_addr = 0x00000000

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
assert k_addr == 0x80200000 and t_addr == 0x83400000 and r_addr == 0x83600000, "Address mismatch!"
assert (k_addr & 0x1FFFFF) == 0, "ARM64 kernel_addr (text_offset=0) must be 2 MiB aligned!"
assert k_addr + uncomp_k < t_addr, "Uncompressed kernel overlaps tags_addr (DTB)!"
assert t_addr + os.path.getsize(dtb_path) + 0x40000 < r_addr, "tags_addr DTB overlaps ramdisk!"
assert r_addr + r_size < 0x84A00000, "Ramdisk exceeds 20 MiB safe window before qseecom@84A00000!"
assert total_bytes < 0x1ff00000, "Exceeds fastboot max-download-size!"
print("HEADER_ASSERTIONS  : PASS")
PYEOF

echo "Architecture check inside initramfs rootfs:" | tee -a "$OUT_DIR/ramboot-verification-report.txt"
file "$ROOTFS_STAGE/bin/busybox" "$ROOTFS_STAGE/usr/sbin/sshd" "$ROOTFS_STAGE/usr/bin/busybox-extras" | tee -a "$OUT_DIR/ramboot-verification-report.txt"
file "$ROOTFS_STAGE/bin/busybox" | grep -q "ARM aarch64"

echo "Host-side offline audit & USB ConfigFS descriptor simulation:" | tee -a "$OUT_DIR/ramboot-verification-report.txt"
python3 scripts/verify-ramboot-image.py "$OUT_DIR/alpine-ramboot.img" | tee -a "$OUT_DIR/ramboot-verification-report.txt"

(
  cd "$OUT_DIR"
  rm -f Image.gz msm8917-xiaomi-riva.dtb Image.gz-dtb initramfs.cpio.gz
  sha256sum alpine-ramboot.img ramboot-verification-report.txt > SHA256SUMS
  ls -lh
  cat SHA256SUMS
)
