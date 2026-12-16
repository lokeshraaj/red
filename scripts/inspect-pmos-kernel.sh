#!/usr/bin/env bash
set -euo pipefail

APORTS_DIR="${PMB_APORTS:-$HOME/pmaports}"
WORK_DIR="${PMB_WORK:-$HOME/.local/var/pmbootstrap}"
OUT_DIR="${1:-$PWD/out/pmos-audit}"
mkdir -p "$OUT_DIR"

REPORT="$OUT_DIR/pmos-kernel-camera-audit.txt"
{
  echo "=== 1. device-qcom-msm89x7 APKBUILD & deviceinfo ==="
  cat "$APORTS_DIR/device/testing/device-qcom-msm89x7/APKBUILD" || true
  echo ""
  cat "$APORTS_DIR/device/testing/device-qcom-msm89x7/deviceinfo" || true

  echo ""
  echo "=== 2. firmware-qcom-msm89x7 APKBUILD ==="
  cat "$APORTS_DIR/device/testing/firmware-qcom-msm89x7/APKBUILD" || true

  echo ""
  echo "=== 3. linux-postmarketos-qcom-msm89x7 APKBUILD & kernel config checks ==="
  KDIR="$APORTS_DIR/device/testing/linux-postmarketos-qcom-msm89x7"
  grep -E '^(pkgver|pkgrel|source|_flavor)=' "$KDIR/APKBUILD" || true
  KCFG=$(find "$KDIR" -name 'config-*' | head -n1 || true)
  if [ -n "$KCFG" ]; then
    echo "Kernel config file: $KCFG"
    grep -E 'CONFIG_(WCN36XX|QCOM_WCNSS_PIL|VIDEO_QCOM_VENUS|VIDEO_QCOM_CAMSS|VIDEO_S5K3L8|VIDEO_S5K5E8|MEDIA_SUPPORT|MEDIA_CAMERA_SUPPORT|V4L_PLATFORM_DRIVERS|USB_CHIPIDEA|PHY_QCOM_USB_HS)=' "$KCFG" || true
  fi

  echo ""
  echo "=== 4. Mainline/pmOS kernel DTB inspection for msm8917-xiaomi-riva.dtb ==="
  DTB_PATH="$PWD/out/pmos-riva/dtbs/msm8917-xiaomi-riva.dtb"
  if [ -f "$DTB_PATH" ] && command -v dtc >/dev/null 2>&1; then
    dtc -I dtb -O dts -o "$OUT_DIR/msm8917-xiaomi-riva.dts" "$DTB_PATH" 2>/dev/null
    echo "Decompiled DTB lines: $(wc -l < "$OUT_DIR/msm8917-xiaomi-riva.dts")"
    grep -nE 'camss|cci|csiphy|csid|venus|wcnss|pronto|s5k3l8|s5k5e8|usb|extcon|mmc@' "$OUT_DIR/msm8917-xiaomi-riva.dts" | head -n 60 || true
  fi

  echo ""
  echo "=== 5. Check rootfs /boot/extlinux/extlinux.conf inside built chroot ==="
  ROOTFS_CHROOT="$WORK_DIR/chroot_rootfs_qcom-msm89x7"
  if [ -f "$ROOTFS_CHROOT/boot/extlinux/extlinux.conf" ]; then
    cat "$ROOTFS_CHROOT/boot/extlinux/extlinux.conf"
  fi
  ls -la "$ROOTFS_CHROOT/lib/firmware/qcom/" 2>/dev/null | head -n 30 || true
} > "$REPORT"

cat "$REPORT"
