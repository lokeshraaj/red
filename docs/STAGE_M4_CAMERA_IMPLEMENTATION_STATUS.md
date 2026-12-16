# Stage M4 Implementation Status — Redmi 5A (`riva`) Native Camera Bring-Up

**Baseline Repository Commit:** `f09a9be`  
**Target Kernel:** `linux-postmarketos-qcom-msm89x7` `v7.1.3-r1`  
**Current Phase:** **Phase C Step 1 + Phase D Verified** (GitHub Actions Run `49899180981`, `alpine-ramboot-m4.img` `SHA-256: db9c7133279fbe938efbfe57c7da6894e9332264aecde348cd74e3086858e077`); Step C2 (`s5k3l8.c`) remains gated on resolving `UNKNOWN` S5K3L8 register tables, and Phase E awaits explicit phone-test approval.

---

## Subphase Progress

| Phase | Description | Status | Notes |
|---|---|---|---|
| **Phase A** | Source-level investigation (CAMSS, CCI, sensors, DTBs) | **DONE** | Audited `v7.1.3-r1` (`camss.c`, `i2c-qcom-cci.c`, `s5k3m5.c`, `msm8917.dtsi`, `msm8937-xiaomi-land.dts`, `msm8917-xiaomi-rolex.dts`), `pmaports-nura`, `patchwork.linuxtv.org` (`s5k5e8` `#175732`/`#174868`), and `crDroid 10.12` DTB (`boot-unpatched-crdroid-10.12.img`). |
| **Phase B** | Technical design, test plan & status documentation | **DONE** | Created `docs/STAGE_M4_CAMERA_PORT_DESIGN.md`, `docs/STAGE_M4_CAMERA_TEST_PLAN.md`, `docs/STAGE_M4_CAMERA_IMPLEMENTATION_STATUS.md`, and `PROJECT_STATUS.md`. |
| **Phase C Step 1** | Minimal DTS patch (`&camss` + `&cci` + rear TLMM pins) | **DONE** | `patches/msm89x7-v7.1.3/0001-arm64-dts-qcom-msm8917-xiaomi-riva-enable-camss-cci.patch` compiled into `msm8917-xiaomi-riva.dtb` (`7.1.3-msm89x7`). |
| **Phase C Step 2** | `drivers/media/i2c/s5k3l8.c` + sensor endpoint binding | **GATED** | Blocked on `UNKNOWN` S5K3L8 register sequences unless authorized to extract from device `libmmcamera_s5k3l8_ofilm_riva.so` or verified open source. |
| **Phase D** | Cloud ARM64 build & automated validation workflow | **COMPLETE & VERIFIED** | Run `49899180981` (`8e47062`) passed (`152` AArch64 ELFs, `camss`/`cci` DT nodes `okay`, `qcom-camss`/`i2c-qcom-cci`/`i2c-dev`/`media-ctl`, `rsize=12,554,144` ending at `0x841f8fa0 < 0x84a00000`, `SHA-256` verified locally). |
| **Phase E** | Incremental RAM-only hardware testing on phone | **PENDING (APPROVAL REQUIRED)** | Gate 1 image ready at `artifacts/ramboot-m4/alpine-ramboot-m4.img`. Zero phone operations performed in Stage M4. |

---

## Planned Artifact & Patch File Inventory (Not Yet Applied in Phase B)

| File / Area | Change Type | Purpose | Blocking Dependencies |
|---|---|---|---|
| `arch/arm64/boot/dts/qcom/msm8917-xiaomi-riva.dts` | DTS patch | Enable `&camss` (`pm8937_l2`), `&cci` (`cci0_default`), `&tlmm` rear GPIOs (`gpio35`, `gpio36`), and `&cci_i2c0` rear sensor node | Step C1 ready for CSID TPG + CCI bus; Step C2 needs `0x10`/`0x2d` addr & `link-frequencies` |
| `drivers/media/i2c/s5k3l8.c` | New kernel driver | `v4l2-cci` subdev driver for rear Samsung S5K3L8 (`24 MHz` MCLK, `pm8937_l22/l23/l6/l17`) | Blocked on **UNKNOWN** S5K3L8 register init, mode tables, PLL link-freq & `CHIP_ID` |
| `drivers/media/i2c/Kconfig` & `Makefile` | Build patch | Add `CONFIG_VIDEO_S5K3L8` (`select V4L2_CCI_I2C`) | Same as `s5k3l8.c` |
| `config-postmarketos-qcom-msm89x7.aarch64` | Kconfig override | Enable `CONFIG_VIDEO_S5K3L8=m` (and optionally `CONFIG_I2C_CHARDEV=m` for Step C1 bus diagnostics) | None |
| `.github/workflows/` & `scripts/` | CI workflow & checks | Compile patched kernel/DTB, pack RAM-boot image, validate ELF/DTB/layout/SHA256 | Phase D |
| *(Follow-up)* `drivers/media/i2c/s5k5e8.c` | Optional future patch | Upstream `patchwork` v4 `#175732` / v5 `#174868` for front 5 MP `s5k5e8` (`0x2d`, `csiphy1`) | Intentionally deferred until rear `S5K3L8` design/testing completes |

---

## Explicit Unknowns Blocking Step C2 (`s5k3l8.c`)

1. **S5K3L8 initialization, mode, PLL, and `CHIP_ID` registers:** `UNKNOWN` in public mainline/downstream kernel trees (lives in proprietary `/vendor/lib/libmmcamera_s5k3l8_ofilm_riva.so`).
2. **Rear sensor 7-bit CCI slave address on `riva`:** `UNKNOWN` (`0x10` in `msm8937-xiaomi-land.dts`, `0x2d` alternate strap).
3. **Rear CSI-2 exact lane mapping on `riva` PCB:** `UNKNOWN` (expected `data-lanes = <0 1 2 3>`, `clock-lanes = <7>` per `land.dts`).
4. **Rear VCM actuator IC (`qcom,actuator@0`):** `UNKNOWN` (`cam_vaf = pm8937_l17` @ `2.85 V` verified; I2C IC model/address unverified).
