# Stage M4 Test Plan — Redmi 5A (`riva`) Native Camera Bring-Up

**Target:** `msm8917-xiaomi-riva.dtb` + `qcom-camss` + `i2c-qcom-cci` + `s5k3l8` (rear 13 MP priority)  
**Safety Mandate:** All hardware tests MUST use **RAM-only boot** via `lk2nd` (`fastboot boot`), preserving `crDroid 10.12` and the operational Android-hosted IP camera on internal eMMC. Zero eMMC flashes or erases. **Every physical-phone test requires separate explicit user approval.**

---

## Gate 0 — Cloud Build & Static Validation (No Phone Attached)

Performed automatically in GitHub Actions before producing any downloadable artifact:

| Check ID | Verification Target | Pass Criteria |
|---|---|---|
| **C0.1** | Kconfig dependencies | `CONFIG_VIDEO_QCOM_CAMSS`, `CONFIG_I2C_QCOM_CCI`, `CONFIG_VIDEO_V4L2_CCI_I2C`, `CONFIG_VIDEO_S5K3L8` resolved cleanly via `make olddefconfig` without unmet deps |
| **C0.2** | Sensor & CAMSS compilation | `s5k3l8.ko`, `qcom-camss.ko`, `i2c-qcom-cci.ko` compile cleanly under `ARCH=arm64 LLVM=1` with zero new warnings |
| **C0.3** | Device-tree compilation | `qcom/msm8917-xiaomi-riva.dtb` builds without `dtc` warnings on `&camss`, `&cci`, `&cci_i2c0`, or `&tlmm` phandles |
| **C0.4** | DTB structural inspection | Parsed DTB confirms `camss@1b34000` (`status = "okay"`), `cci@1b0c000` (`status = "okay"`), valid `remote-endpoint` graph symmetry, `pm8937_l2/l6/l17/l22/l23` phandles, and `24000000` Hz MCLK |
| **C0.5** | ARM64 ELF & module deps | `readelf -h` confirms `AArch64` on all `.ko` / binaries; `depmod` resolves zero missing symbols |
| **C0.6** | Boot image memory & eMMC safety | `alpine-ramboot*.img` ramdisk ends strictly `< 0x84A00000` (`qseecom_mem`), `SHA256SUMS` generated, `/init` verified free of `mmcblk0` mount/write calls |

---

## Gate 1 — RAM-Boot Baseline, CCI & CAMSS TPG Verification (Incremental Step 1, Phone Approved Only)

Tests SoC infrastructure (`camss`, `cci`, clocks, IOMMU, regulators) **independently** of the `s5k3l8` sensor silicon:

1. **Boot & Network Health:**
   - RAM-boot via two-stage `lk2nd-msm8952.img` -> `alpine-ramboot-m4.img`.
   - Verify SSH over `UsbNcm` (`172.16.42.1`) and confirm `findmnt` shows zero `mmcblk0` mounts.
2. **CCI & Regulator Bring-Up:**
   - Load `i2c-qcom-cci` (`modprobe i2c-qcom-cci`).
   - Check `dmesg` for `i2c-qcom-cci 1b0c000.cci` probe success and clock rates.
   - Verify `/dev/i2c-*` bus creation and run safe read-only probe against rear EEPROM (`0x50`) / sensor candidate addresses (`0x10`, `0x2d`) once sensor rails are powered.
3. **CAMSS Initialization & CSID Test Pattern Generator:**
   - Load `qcom-camss` (`modprobe qcom-camss`).
   - Check `dmesg` for `1b34000.camss` probe, `VFE0_GDSC`/`VFE1_GDSC` attach, `apps_iommu`, and zero probe deferral loops (`devices_deferred`).
   - Configure `media-ctl` pipeline: `msm_csid0` (`testgen = Color bars`) -> `msm_ispif0` -> `msm_vfe0_rdi0` -> `msm_vfe0_video0`.
   - Capture 5 frames with `v4l2-ctl --stream-mmap --stream-count=5 --stream-to=/tmp/tpg.raw`.
   - **Pass Criteria:** Zero IOMMU faults or `VFE` / `ISPIF` timeouts; non-zero `/tmp/tpg.raw` matching expected color-bar byte pattern.

---

## Gate 2 — Sensor Probe & Subdevice Binding (Incremental Step 2, Phone Approved Only)

Requires verified `s5k3l8` register tables & 7-bit CCI address resolved prior to build:

1. **Power Sequence & `CHIP_ID` Check:**
   - Load `s5k3l8.ko` and verify `dmesg` shows clean regulator enable (`pm8937_l22`, `l23`, `l6`, `l17`), `24 MHz` MCLK enable, reset GPIO sequence, and expected `CHIP_ID` readback over CCI.
   - Confirm `mdss_dsi0` and `usb_hs_phy` (`UsbNcm`) remain completely undisturbed during sensor probe & `pm_runtime` autosuspend (`pm8937_l2` / `l6` refcount safety).
2. **V4L2 Async & Media Graph Check:**
   - Run `media-ctl -p -d /dev/media0` and confirm `s5k3l8` entity is bound and linked to `msm_csiphy0:0`.
   - Run `v4l2-ctl -d /dev/v4l-subdevX --list-ctrls` to confirm `link_frequency`, `pixel_rate`, `exposure`, `analogue_gain`, `vblank`, `hblank` are registered and readable.
3. **Pass Criteria:** Sensor subdev appears in `media-ctl -p`, `CHIP_ID` verified in `dmesg`, zero `-ETIMEDOUT` / `-ENXIO` CCI errors, USB/SSH unaffected.

---

## Gate 3 — Actual Frame Capture & Image Validation (Final Camera Acceptance)

A `/dev/video*` node appearing is **NOT** a pass. Capture must prove valid sensor frames:

1. **CSIPHY + CSID + VFE RDI Stream Test:**
   - Link `s5k3l8 -> msm_csiphy0 -> msm_csid0 -> msm_ispif0 -> msm_vfe0_rdi0 -> video_device` (`RDI0`).
   - Negotiate matching Bayer `1X10` format and frame size across every pad in `media-ctl -V`.
   - Capture `>= 30` continuous frames via `v4l2-ctl --stream-mmap --stream-count=30 --stream-to=/tmp/s5k3l8_capture.raw`.
2. **Packet & Error Counter Audit:**
   - Verify steady FPS cadence in `v4l2-ctl` timestamps (`dmesg` clean of CSIPHY LP/HS errors, CSID ECC/CRC errors, or ISPIF overflow IRQs).
3. **Pixel & Bayer Integrity Verification (Off-Device on Windows/Cloud):**
   - Pull `/tmp/s5k3l8_capture.raw` over `scp` (from RAM `/tmp`).
   - Verify file size equals `N * ALIGN(width * 10 / 8, bpl_align) * height`.
   - Unpack MIPI RAW10 (`SGRBG10P` / `SRGGB10P`) and demosaic to RGB PNG using Python (`numpy`/`OpenCV` or `rawpy`) across all 4 Bayer orderings (`RGGB`, `GRBG`, `BGGR`, `GBRG`) to confirm true color accuracy (no green/magenta tint swap), proper exposure modulation (dark vs. lit scene delta), and zero torn/shifted stride lines.
4. **Stage M4 Exit Criteria:**
   - Reproducible capture of `>= 30` valid frames at target resolution & FPS (e.g., 1080p/binned mode) + debayered frame visually verified + `NV12 -> qcom-venus H.264` smoke pipe verified before Phase 8/M5 streaming integration.
