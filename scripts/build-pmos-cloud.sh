#!/usr/bin/env bash
set -euo pipefail

WORK_DIR="${PMB_WORK:-$HOME/.local/var/pmbootstrap}"
EXPORT_DIR="${PMOS_EXPORT_DIR:-$PWD/out/pmos-riva}"
APORTS_DIR="${PMB_APORTS:-$HOME/pmaports}"

echo "=== 1. Checking host disk & loop devices ==="
df -h .
sudo modprobe loop || true
ls -la /dev/loop-control /dev/loop0 2>/dev/null || true

echo "=== 2. Installing pmbootstrap from official Nura/postmarketOS GitLab repo ==="
PMB_SRC="${PMB_SRC:-$HOME/pmbootstrap-src}"
rm -rf "$PMB_SRC"
git clone --depth 1 https://gitlab.nura.eco/nura/pmbootstrap.git "$PMB_SRC"
python3 -m pip install --user --break-system-packages "$PMB_SRC"
export PATH="$HOME/.local/bin:$PATH"
pmbootstrap --version

echo "=== 3. Fetching pmaports (edge) & verifying xiaomi-riva / qcom-msm89x7 ==="
rm -rf "$WORK_DIR"
mkdir -p "$EXPORT_DIR"
if [ ! -d "$APORTS_DIR/.git" ]; then
  git clone --depth 1 https://gitlab.nura.eco/nura/pmaports.git "$APORTS_DIR"
fi
find "$APORTS_DIR/device" -maxdepth 3 \( -name "*xiaomi-riva*" -o -name "*msm89x7*" \) | sort

DEV_NAME="xiaomi-riva"
if [ ! -d "$APORTS_DIR/device/testing/device-xiaomi-riva" ] && \
   [ ! -d "$APORTS_DIR/device/community/device-xiaomi-riva" ] && \
   [ ! -d "$APORTS_DIR/device/downstream/device-xiaomi-riva" ]; then
  if [ -d "$APORTS_DIR/device/testing/device-qcom-msm89x7" ] || \
     [ -d "$APORTS_DIR/device/community/device-qcom-msm89x7" ]; then
    DEV_NAME="qcom-msm89x7"
  fi
fi
echo "Selected pmaports device: $DEV_NAME"
ls -la "$APORTS_DIR/device/testing/device-$DEV_NAME" "$APORTS_DIR/device/testing/firmware-$DEV_NAME" 2>/dev/null || true
grep -E '^(pkgname|subpackages|depends)=' "$APORTS_DIR/device/testing/device-$DEV_NAME/APKBUILD" "$APORTS_DIR/device/testing/firmware-$DEV_NAME/APKBUILD" 2>/dev/null || true

echo "=== 4. Configuring pmbootstrap non-interactively (~/.config/pmbootstrap_v3.cfg) ==="
mkdir -p "$HOME/.config"
cat << EOF > "$HOME/.config/pmbootstrap_v3.cfg"
[pmbootstrap]
aports = $APORTS_DIR
work = $WORK_DIR
device = $DEV_NAME
ui = console
user = riva
hostname = redmi5a-alpine
jobs = 4
ssh_keys = False
extra_packages = openssh,iw,v4l-utils,ffmpeg,python3,curl,nano
EOF
yes "" | pmbootstrap init || true
pmbootstrap config

echo "=== 5. Building postmarketOS (native Alpine) image (--no-fde) ==="
if pmbootstrap install --help | grep -q -- '--password'; then
  pmbootstrap --details-to-stdout -y install --no-fde --password=pmosriva
else
  printf 'pmosriva\npmosriva\n' | pmbootstrap --details-to-stdout -y install --no-fde
fi

echo "=== 6. Exporting images & generating checksums ==="
pmbootstrap export "$EXPORT_DIR"
ls -lh "$EXPORT_DIR"
find "$EXPORT_DIR/dtbs" -name "*riva*" || true

# Follow symlinks from pmbootstrap export into concrete artifact files
STAGE_DIR="$PWD/out/pmos-riva-bundle"
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"
cp -rL "$EXPORT_DIR"/* "$STAGE_DIR"/

if [ -d "$STAGE_DIR/dtbs" ]; then
  tar -czf "$STAGE_DIR/dtbs.tar.gz" -C "$STAGE_DIR" dtbs
  rm -rf "$STAGE_DIR/dtbs"
fi

for img in "$STAGE_DIR"/*.img; do
  [ -f "$img" ] || continue
  # Keep lk2nd.img uncompressed for fastboot boot/flash convenience; compress huge rootfs .img
  if [ "$(basename "$img")" = "lk2nd.img" ]; then
    continue
  fi
  echo "Compressing $(basename "$img") with xz..."
  xz -T0 -6 -k "$img"
  rm -f "$img"
done

(
  cd "$STAGE_DIR"
  sha256sum * > SHA256SUMS
  ls -lh
  cat SHA256SUMS
)
