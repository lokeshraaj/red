#!/usr/bin/env bash
set -euo pipefail

# Stage M4 Phase C/D — Cloud ARM64 Kernel, DTB & Modules Build (MSM8917 / riva)
# Clones msm89x7-mainline v7.1.3-r1, pulls nura/pmaports .config, applies repo
# patches under patches/msm89x7-v7.1.3/, cross-compiles Image.gz, modules, and
# msm8917-xiaomi-riva.dtb, and stages output into $M4_KERNEL_OUT.

REPO_ROOT="$PWD"
PATCH_DIR="$REPO_ROOT/patches/msm89x7-v7.1.3"
SRC_DIR="${M4_KERNEL_SRC:-$HOME/linux-msm89x7-m4}"
PMAPORTS_DIR="${PMB_APORTS:-$HOME/pmaports}"
OUT_KERNEL="${M4_KERNEL_OUT:-$REPO_ROOT/out/m4-kernel}"

rm -rf "$SRC_DIR" "$OUT_KERNEL"
mkdir -p "$OUT_KERNEL/boot/dtbs/qcom" "$OUT_KERNEL/usr"

echo "=== 1. Cloning nura/pmaports (sparse) for linux-postmarketos-qcom-msm89x7 config ==="
if [ ! -d "$PMAPORTS_DIR/.git" ]; then
  git clone --depth 1 --filter=blob:none --sparse https://gitlab.nura.eco/nura/pmaports.git "$PMAPORTS_DIR"
  git -C "$PMAPORTS_DIR" sparse-checkout set device/testing/linux-postmarketos-qcom-msm89x7
fi
KCFG="$PMAPORTS_DIR/device/testing/linux-postmarketos-qcom-msm89x7/config-postmarketos-qcom-msm89x7.aarch64"
[ -f "$KCFG" ] || { echo "ERROR: Missing $KCFG"; exit 1; }

echo "=== 2. Cloning msm89x7-mainline/linux (v7.1.3-r1) ==="
git clone --depth 1 --branch v7.1.3-r1 https://github.com/msm89x7-mainline/linux.git "$SRC_DIR"

echo "=== 3. Applying Stage M4 patches ==="
shopt -s nullglob
PATCHES=("$PATCH_DIR"/*.patch)
if [ "${#PATCHES[@]}" -eq 0 ]; then
  echo "ERROR: No patches found in $PATCH_DIR"
  exit 1
fi
for p in "${PATCHES[@]}"; do
  echo "Applying patch: $(basename "$p")"
  git -C "$SRC_DIR" apply --check "$p"
  git -C "$SRC_DIR" apply "$p"
done

# Ensure scripts/setlocalversion does not append -dirty or +
rm -rf "$SRC_DIR/.git"
touch "$SRC_DIR/.scmversion"

echo "=== 4. Preparing ARM64 kernel .config ==="
cd "$SRC_DIR"
cp "$KCFG" .config

# Cross-compile cleanly with Ubuntu aarch64-linux-gnu-gcc without massive DWARF5/BTF bloat
./scripts/config \
  --disable LOCALVERSION_AUTO \
  --disable DEBUG_INFO \
  --disable DEBUG_INFO_DWARF5 \
  --disable DEBUG_INFO_BTF \
  --disable DEBUG_INFO_BTF_MODULES \
  --enable DEBUG_INFO_NONE \
  --disable CFI \
  --disable CFI_CLANG \
  --enable MODULE_COMPRESS_ZSTD \
  --enable IKCONFIG \
  --enable IKCONFIG_PROC \
  --module VIDEO_QCOM_CAMSS \
  --module I2C_QCOM_CCI \
  --module I2C_CHARDEV \
  --module VIDEO_S5K3L8

make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- olddefconfig

echo "Verifying mandatory Kconfig symbols:"
for sym in \
  CONFIG_VIDEO_QCOM_CAMSS=m \
  CONFIG_I2C_QCOM_CCI=m \
  CONFIG_I2C_CHARDEV=m \
  CONFIG_VIDEO_S5K3L8=m \
  CONFIG_VIDEO_V4L2_SUBDEV_API=y \
  CONFIG_MEDIA_CONTROLLER=y \
  CONFIG_QCOM_IOMMU=y \
  CONFIG_USB_CONFIGFS_NCM=y \
  CONFIG_WCN36XX=m \
  CONFIG_VIDEO_QCOM_VENUS=m \
  CONFIG_MODULE_COMPRESS_ZSTD=y \
  CONFIG_IKCONFIG=y
do
  grep -q "^${sym}$" .config || { echo "ERROR: Missing Kconfig $sym"; exit 1; }
  echo "  [OK] $sym"
done

JOBS="$(nproc)"
echo "=== 5. Building ARM64 Image.gz, riva DTB & modules (-j${JOBS}) ==="
make -j"$JOBS" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
  KBUILD_BUILD_VERSION="1-m4-cloud" \
  Image.gz qcom/msm8917-xiaomi-riva.dtb modules

KREL="$(make -s ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- kernelrelease)"
echo "Built kernel release: $KREL"
echo "$KREL" > "$OUT_KERNEL/kernel.release"

echo "=== 6. Staging kernel, DTB & stripped ZSTD modules ==="
cp arch/arm64/boot/Image.gz "$OUT_KERNEL/boot/vmlinuz"
cp arch/arm64/boot/dts/qcom/msm8917-xiaomi-riva.dtb "$OUT_KERNEL/boot/dtbs/qcom/msm8917-xiaomi-riva.dtb"
cp .config "$OUT_KERNEL/kernel.config"

make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
  INSTALL_MOD_PATH="$OUT_KERNEL/usr" \
  INSTALL_MOD_STRIP=1 \
  modules_install

rm -f "$OUT_KERNEL/usr/lib/modules/$KREL/build" "$OUT_KERNEL/usr/lib/modules/$KREL/source"

echo "=== 7. Validating DTB camera/CCI nodes & module dependencies ==="
dtc -I dtb -O dts "$OUT_KERNEL/boot/dtbs/qcom/msm8917-xiaomi-riva.dtb" -o "$OUT_KERNEL/riva-decompiled.dts"
python3 - "$OUT_KERNEL/riva-decompiled.dts" << 'DTCHECK'
import re, sys
dts = open(sys.argv[1], encoding="utf-8").read()
assert re.search(r"camss@1b34000\s*\{[^}]*status\s*=\s*\"okay\"", dts, re.S), "camss@1b34000 not okay!"
assert re.search(r"camss@1b34000\s*\{[^}]*vdda-supply", dts, re.S), "camss@1b34000 missing vdda-supply!"
assert re.search(r"cci@1b0c000\s*\{[^}]*status\s*=\s*\"okay\"", dts, re.S), "cci@1b0c000 not okay!"
assert "cam-sensor-rear-default-state" in dts, "Missing cam-sensor-rear-default-state!"
assert "samsung,s5k3l8" in dts, "Missing samsung,s5k3l8 in DTB!"
print("  [OK] DTB camss@1b34000, cci@1b0c000, samsung,s5k3l8 & rear GPIO pinctrl validated.")
DTCHECK

rm -f "$OUT_KERNEL/riva-decompiled.dts"
file "$OUT_KERNEL/boot/vmlinuz"
find "$OUT_KERNEL/usr/lib/modules/$KREL" -name "*camss*.ko*" -o -name "*cci*.ko*" -o -name "i2c-dev.ko*" -o -name "s5k3l8.ko*"

# Free ~2-3 GB kernel build dir before pmbootstrap stage
rm -rf "$SRC_DIR"
