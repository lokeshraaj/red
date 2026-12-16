#!/usr/bin/env bash
set -euo pipefail

# Stage M4 Phase D — RAM-Only Native Alpine Boot Image Packager (Custom Kernel + DTB)
# Packages the custom-compiled kernel/DTB/modules from $M4_KERNEL_OUT into a
# minimal RAM-only Alpine initramfs (CDC-NCM 172.16.42.1 + SSH + v4l2-ctl +
# media-ctl + i2c-tools), verifies ARM64 ELFs, layout & eMMC safety, and writes
# out/ramboot-riva-m4/alpine-ramboot-m4.img.

WORK_DIR="${PMB_WORK:-$HOME/.local/var/pmbootstrap}"
APORTS_DIR="${PMB_APORTS:-$HOME/pmaports}"
M4_KERNEL_OUT="${M4_KERNEL_OUT:-$PWD/out/m4-kernel}"
OUT_DIR="${RAMBOOT_OUT:-$PWD/out/ramboot-riva-m4}"
ROOTFS_STAGE="$PWD/out/ramboot-m4-rootfs"

[ -f "$M4_KERNEL_OUT/boot/vmlinuz" ] || { echo "ERROR: Missing $M4_KERNEL_OUT/boot/vmlinuz"; exit 1; }
[ -f "$M4_KERNEL_OUT/boot/dtbs/qcom/msm8917-xiaomi-riva.dtb" ] || { echo "ERROR: Missing riva DTB"; exit 1; }
KREL="$(tr -d '\r\n' < "$M4_KERNEL_OUT/kernel.release")"

rm -rf "$WORK_DIR" "$OUT_DIR" "$ROOTFS_STAGE"
mkdir -p "$OUT_DIR" "$ROOTFS_STAGE"

echo "=== 1. Installing pmbootstrap & preparing pmaports ==="
PMB_SRC="${PMB_SRC:-$HOME/pmbootstrap-src}"
if [ ! -d "$PMB_SRC/.git" ]; then
  git clone --depth 1 https://gitlab.nura.eco/nura/pmbootstrap.git "$PMB_SRC"
fi
python3 -m pip install --user --break-system-packages "$PMB_SRC"
export PATH="$HOME/.local/bin:$PATH"

if [ ! -d "$APORTS_DIR/.git" ]; then
  git clone --depth 1 https://gitlab.nura.eco/nura/pmaports.git "$APORTS_DIR"
else
  git -C "$APORTS_DIR" sparse-checkout disable 2>/dev/null || true
  git -C "$APORTS_DIR" checkout -f HEAD 2>/dev/null || true
fi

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

echo "=== 2. Building minimal Alpine aarch64 userspace chroot (without stock kernel APK) ==="
pmbootstrap --details-to-stdout -y chroot --suffix=rootfs_qcom-msm89x7 \
  --add=alpine-baselayout,busybox,busybox-extras,busybox-openrc,musl,openrc,openssh-server,openssh-keygen,iproute2,iw,v4l-utils,i2c-tools,kmod,firmware-qcom-adreno-a300 \
  -- /bin/sh -c '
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
    if [ -d /usr/lib/firmware/qcom/venus-1.8 ]; then
      ln -sf qcom/venus-1.8/venus.mbn.zst /usr/lib/firmware/venus.mbn.zst
      ln -sf qcom/venus-1.8/venus.mdt.zst /usr/lib/firmware/venus.mdt.zst
    fi
  '

CHROOT="$WORK_DIR/chroot_rootfs_qcom-msm89x7"

echo "=== 3. Staging rootfs + installing custom M4 modules ($KREL) ==="
sudo rsync -a \
  --exclude='/boot/*' \
  --exclude='/var/cache/apk/*' \
  --exclude='/proc/*' \
  --exclude='/sys/*' \
  --exclude='/dev/*' \
  --exclude='/tmp/*' \
  --exclude='/run/*' \
  --exclude='/lib/modules/*' \
  --exclude='/usr/lib/modules/*' \
  "$CHROOT/" "$ROOTFS_STAGE/"

sudo mkdir -p "$ROOTFS_STAGE/usr/lib/modules"
sudo cp -a "$M4_KERNEL_OUT/usr/lib/modules/$KREL" "$ROOTFS_STAGE/usr/lib/modules/"
if [ -d "$ROOTFS_STAGE/lib" ] && [ ! -L "$ROOTFS_STAGE/lib" ]; then
  sudo mkdir -p "$ROOTFS_STAGE/lib/modules"
  sudo ln -sfn "../../usr/lib/modules/$KREL" "$ROOTFS_STAGE/lib/modules/$KREL"
fi
sudo depmod -b "$ROOTFS_STAGE/usr" "$KREL"
sudo chroot "$ROOTFS_STAGE" /sbin/modinfo -k "$KREL" qcom_camss i2c-qcom-cci i2c-dev s5k3l8 usb_f_ncm >/dev/null

sudo mkdir -p "$ROOTFS_STAGE"/{proc,sys,dev,dev/pts,tmp,run,mnt,var/run,root/.ssh}
sudo chmod 1777 "$ROOTFS_STAGE/tmp"
sudo mknod -m 666 "$ROOTFS_STAGE/dev/null" c 1 3 || true
sudo mknod -m 666 "$ROOTFS_STAGE/dev/zero" c 1 5 || true
sudo mknod -m 600 "$ROOTFS_STAGE/dev/console" c 5 1 || true
sudo mknod -m 666 "$ROOTFS_STAGE/dev/tty" c 5 0 || true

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

sudo chroot "$ROOTFS_STAGE" /bin/sh -c "echo 'root:alpine' | chpasswd"
if [ -f "$ROOTFS_STAGE/etc/ssh/sshd_config" ]; then
  sudo sed -i 's/^#*PermitRootLogin.*/PermitRootLogin yes/' "$ROOTFS_STAGE/etc/ssh/sshd_config"
  sudo sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication yes/' "$ROOTFS_STAGE/etc/ssh/sshd_config"
fi
sudo chroot "$ROOTFS_STAGE" /usr/bin/ssh-keygen -A
sudo chroot "$ROOTFS_STAGE" /bin/sh -c "command -v udhcpd && command -v sshd && command -v media-ctl && command -v v4l2-ctl && command -v i2cdetect"
sudo chroot "$ROOTFS_STAGE" /usr/sbin/sshd -t

sudo tee "$ROOTFS_STAGE/usr/bin/ramboot-usb-net" >/dev/null << 'EOF'
#!/bin/sh
# Configure USB CDC-NCM gadget and host DHCP for Xiaomi Redmi 5A (riva, MSM8917)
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

echo "$UDC" > "$G/UDC"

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

ip addr flush dev "$USB_IF" 2>/dev/null || true
ip addr add 172.16.42.1/24 dev "$USB_IF"
ip link set "$USB_IF" up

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
# 100% RAM-Only Native Alpine Linux /init for Xiaomi Redmi 5A (riva) - Stage M4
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

hostname -F /etc/hostname 2>/dev/null || hostname riva-alpine-ram
ip link set lo up || log_msg "WARN: failed to bring up lo"

USB_NET_READY=0
if /usr/bin/ramboot-usb-net >> "$LOG" 2>&1; then
  if ip addr show 2>/dev/null | grep -q "172.16.42.1/24"; then
    USB_NET_READY=1
    log_msg "USB networking verified: 172.16.42.1/24 up."
  fi
else
  log_msg "WARN: USB gadget setup failed; see $LOG"
fi

if [ -d /run/sshd ]; then
  if /usr/sbin/sshd -E /run/sshd.log; then
    log_msg "sshd started successfully."
  else
    log_msg "ERROR: sshd failed to start (see /run/sshd.log)."
  fi
fi

# Optional non-blocking hardware modules (WCNSS, Venus, CCI, I2C-dev, CAMSS, S5K3L8)
for mod in qcom_wcnss_pil wcn36xx venus_core venus_enc venus_dec i2c-qcom-cci i2c-dev qcom_camss s5k3l8; do
  if modprobe "$mod" 2>>"$LOG"; then
    log_msg "Optional module loaded: $mod"
  else
    log_msg "Optional module skipped/unavailable (non-fatal): $mod"
  fi
done

log_msg "=== Redmi 5A Stage M4 RAM Boot Complete (Zero eMMC Mounted, usb_net=${USB_NET_READY}) ==="
while true; do
  /bin/sh
  sleep 1
done
EOF
sudo chmod 0755 "$ROOTFS_STAGE/init"
sudo chroot "$ROOTFS_STAGE" /bin/sh -n /init
sudo chroot "$ROOTFS_STAGE" /bin/sh -n /usr/bin/ramboot-usb-net

echo "=== 4. Stripping bloat while preserving media-ctl, v4l2-ctl & i2ctools ==="
sudo rm -f "$ROOTFS_STAGE"/usr/bin/qemu-* "$ROOTFS_STAGE"/bin/qemu-* \
  "$ROOTFS_STAGE"/usr/bin/eapol_test "$ROOTFS_STAGE"/usr/bin/edid-decode \
  "$ROOTFS_STAGE"/usr/bin/rds-ctl "$ROOTFS_STAGE"/usr/bin/cec-* \
  "$ROOTFS_STAGE"/usr/bin/dvb* "$ROOTFS_STAGE"/usr/bin/ir-* \
  "$ROOTFS_STAGE"/usr/bin/ivtv* \
  "$ROOTFS_STAGE"/usr/bin/cx18-ctl "$ROOTFS_STAGE"/usr/bin/decode_tm6000 \
  "$ROOTFS_STAGE"/usr/bin/udevadm "$ROOTFS_STAGE"/usr/bin/systemd* 2>/dev/null || true
sudo rm -rf "$ROOTFS_STAGE/etc/udev/hwdb.bin" "$ROOTFS_STAGE/usr/lib/udev" \
  "$ROOTFS_STAGE/usr/lib/systemd" "$ROOTFS_STAGE"/usr/lib/libsystemd* \
  "$ROOTFS_STAGE/usr/share/man" "$ROOTFS_STAGE/usr/share/doc" "$ROOTFS_STAGE/usr/share/info" \
  "$ROOTFS_STAGE/usr/lib/firmware/qcom/apq8016" 2>/dev/null || true

sudo python3 - "$ROOTFS_STAGE" "$KREL" << 'MODPRUNEEOF'
import os, sys
root, krel = sys.argv[1], sys.argv[2]
mod_base = os.path.join(root, "usr", "lib", "modules", krel)
assert os.path.isfile(os.path.join(mod_base, "modules.dep")), f"Missing modules.dep in {mod_base}"
dep_map = {}
with open(os.path.join(mod_base, "modules.dep"), encoding="utf-8") as f:
    for line in f:
        if ":" in line:
            m, deps = line.split(":", 1)
            dep_map[m.strip()] = [x.strip() for x in deps.split() if x.strip()]
seeds = (
    "usb_f_ncm", "libcomposite", "u_ether",
    "wcn36xx", "qcom_wcnss_pil", "wcnss_ctrl",
    "qcom-camss", "i2c-qcom-cci", "i2c-dev", "v4l2-cci", "s5k3l8",
    "venus-", "msm.ko", "panel-xiaomi-riva",
)
kept = set()
stack = [m for m in dep_map if any(s in m for s in seeds)]
while stack:
    cur = stack.pop()
    if cur not in kept:
        kept.add(cur)
        stack.extend(dep_map.get(cur, []))
for req in ("qcom-camss", "i2c-qcom-cci", "i2c-dev", "s5k3l8", "usb_f_ncm"):
    assert any(req in m for m in kept), f"Required module {req} missing from closure!"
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

sudo depmod -b "$ROOTFS_STAGE/usr" "$KREL"
sudo chroot "$ROOTFS_STAGE" /sbin/modinfo -k "$KREL" qcom_camss i2c-qcom-cci i2c-dev s5k3l8 usb_f_ncm >/dev/null

UNCOMPRESSED_ROOTFS_KB=$(sudo du -sk "$ROOTFS_STAGE" | awk '{print $1}')
echo "Uncompressed Alpine M4 rootfs size: ${UNCOMPRESSED_ROOTFS_KB} KiB"

echo "=== 5. Packing initramfs.cpio.gz and alpine-ramboot-m4.img ==="
(
  cd "$ROOTFS_STAGE"
  sudo find . -print0 | sudo cpio --null -ov --format=newc 2>/dev/null | gzip -9 > "$OUT_DIR/initramfs.cpio.gz"
)

cp "$M4_KERNEL_OUT/boot/vmlinuz" "$OUT_DIR/Image.gz"
cp "$M4_KERNEL_OUT/boot/dtbs/qcom/msm8917-xiaomi-riva.dtb" "$OUT_DIR/msm8917-xiaomi-riva.dtb"
cat "$OUT_DIR/Image.gz" "$OUT_DIR/msm8917-xiaomi-riva.dtb" > "$OUT_DIR/Image.gz-dtb"

CMDLINE="earlycon=msm_hsl_uart,0x78b0000 console=ttyMSM0,115200 console=tty0 ignore_loglevel ramoops.mem_address=0xb0000000 ramoops.mem_size=0x800000 ramoops.console_size=0x80000 ramoops.record_size=0x20000 ramoops.dump_oops=1 PMOS_NO_OUTPUT_REDIRECT"
python3 - "$OUT_DIR/Image.gz-dtb" "$OUT_DIR/initramfs.cpio.gz" "$CMDLINE" "$OUT_DIR/alpine-ramboot-m4.img" << 'MKBOOTPY'
import hashlib, struct, sys

k_path, r_path, cmdline, out_path = sys.argv[1:5]
with open(k_path, "rb") as f:
    kernel = f.read()
with open(r_path, "rb") as f:
    ramdisk = f.read()

page_size = 2048
base = 0x80000000
k_addr = base + 0x00200000
t_addr = base + 0x03400000
r_addr = base + 0x03600000
s_addr = 0x00000000

cmd_bytes = cmdline.encode("ascii")
cmd_main = cmd_bytes[:512].ljust(512, b"\x00")
cmd_extra = cmd_bytes[512:].ljust(1024, b"\x00")

sha = hashlib.sha1()
for data in (kernel, ramdisk):
    sha.update(data)
    sha.update(struct.pack("<I", len(data)))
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
with open(out_path, "wb") as f:
    f.write(pad_page(hdr))
    f.write(pad_page(kernel))
    f.write(pad_page(ramdisk))
MKBOOTPY

echo "=== 6. Running automated Stage M4 verification suite ==="
python3 scripts/verify-ramboot-image.py --m4-camera "$OUT_DIR/alpine-ramboot-m4.img" | tee "$OUT_DIR/m4-ramboot-verification-report.txt"

(
  cd "$OUT_DIR"
  rm -f Image.gz msm8917-xiaomi-riva.dtb Image.gz-dtb initramfs.cpio.gz
  sha256sum alpine-ramboot-m4.img m4-ramboot-verification-report.txt > SHA256SUMS
  ls -lh
  cat SHA256SUMS
)
