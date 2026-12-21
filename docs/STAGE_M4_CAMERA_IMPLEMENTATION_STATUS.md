# Stage M4 Implementation Status — Redmi 5A (`riva`) Native Camera Bring-Up

**Baseline Repository Commit:** `d7861c1`  
**Target Kernel:** `linux-postmarketos-qcom-msm89x7` `v7.1.3-r1`  
**Current Phase:** **Phase C Step 2 + Phase D Complete (`Run #49907202228`); Phase E Gate 1 PASSED; Gates 2–3 Pending Artifact Download & USB Connection**

---

## Subphase Progress

| Phase | Description | Status | Notes |
|---|---|---|---|
| **Phase A** | Source-level investigation (CAMSS, CCI, sensors, DTBs) | **DONE** | Audited `v7.1.3-r1` (`camss.c`, `i2c-qcom-cci.c`, `s5k3m5.c`, `msm8917.dtsi`, `msm8937-xiaomi-land.dts`, `msm8917-xiaomi-rolex.dts`), `pmaports-nura`, `patchwork.linuxtv.org` (`s5k5e8` `#175732`/`#174868`), and `crDroid 10.12` DTB (`boot-unpatched-crdroid-10.12.img`). |
| **Phase B** | Technical design, test plan & status documentation | **DONE** | Created `docs/STAGE_M4_CAMERA_PORT_DESIGN.md`, `docs/STAGE_M4_CAMERA_TEST_PLAN.md`, `docs/STAGE_M4_CAMERA_IMPLEMENTATION_STATUS.md`, and `PROJECT_STATUS.md`. |
| **Phase C Step 1** | Minimal DTS patch (`&camss` + `&cci` + rear TLMM pins) | **DONE** | `patches/msm89x7-v7.1.3/0001-arm64-dts-qcom-msm8917-xiaomi-riva-enable-camss-cci.patch` compiled & verified on hardware (`Run #49899180981`). |
| **Phase E Gate 1** | Live RAM-boot `CAMSS` / `CCI` / CSID TPG verification | **PASSED ON PHONE** | Two-stage RAM boot (`8e47062`) verified `qcom-camss` (`/dev/media0`, `/dev/video0..5`, `/dev/v4l-subdev0..13`), `i2c-qcom-cci` (`i2c-3`/`i2c-4`, `0x0c` DW9714 + `0x50`/`0x58` EEPROM), zero eMMC mounts, and bit-exact CSID0 Test Pattern frames (`tpg.raw`, `tpg1.raw`); rebooted cleanly back to `crDroid`. |
| **Phase C Step 2** | `drivers/media/i2c/s5k3l8.c` + sensor endpoint binding | **DONE (CLOUD BUILT)** | Resolved exact S5K3L8 config from `/vendor/etc/camera/camera_config.xml` + read-only local `/vendor/lib/libmmcamera_s5k3l8_ofilm_riva.so` (`0x10` 7-bit addr, `CHIP_ID=0x30c8`, `562 MHz` MIPI link freq, 4 lanes `0x1F`/`0x4320`, 487-reg init + 4 modes, 7-step power-up, DW9714 `0x0c`). Added `0002` (`s5k3l8.c`) & `0003` (`riva.dts`) patches cleanly (`d7861c1`). |
| **Phase D** | Cloud ARM64 build & automated validation workflow | **COMPLETE & VERIFIED** | Step C2 Run `49907202228` (`d7861c1`) succeeded in CI and uploaded `riva-alpine-ramboot-m4` (`21,704,099` B ZIP) with `--m4-camera` Kconfig, DTB, `s5k3l8.ko.zst`, `media-ctl`, `v4l2-ctl`, and `i2cdetect` checks passing. |
| **Phase E Gates 2–3** | Sensor `CHIP_ID` probe & live RAW10 Bayer capture | **PENDING (USB + ARTIFACT BLOCKED)** | Blocked after server restart: browser artifact download requires opening the conversation in a Hub window (or `gh` CLI auth), and phone is currently disconnected from USB (`adb devices`/`fastboot devices` empty). |

---

## Verified Hardware Findings (Resolved `UNKNOWN` Items)

1. **S5K3L8 Silicon Register Tables & PLL Settings (`RESOLVED`):** Decoded 487-write init sequence, 4 resolution mode tables (`4208x3120@30`, `2104x1560@30`, `1920x1080@60`, `1280x720@90`), `HTS=5808`, `vt_pixel_clk=566.4 MHz`, `op_pixel_clk=449.6 MHz`, `MIPI link-frequency=562 MHz` (`1124 Mbps/lane`), and `CHIP_ID=0x30c8` at `0x0000`.
2. **Rear Sensor 7-bit CCI Address (`RESOLVED`):** `0x10` (`0x20` 8-bit) on `&cci_i2c0`.
3. **Rear CSI-2 Lane Mapping (`RESOLVED`):** `/vendor/etc/camera/camera_config.xml` confirms `CSIDCore = 0`, `LaneMask = 0x1F` (4 data lanes + CLK), `LaneAssign = 0x4320`, `MountAngle = 90`.
4. **Rear VCM Actuator IC (`RESOLVED`):** `dw9714` at 7-bit address `0x0c` (verified ACKing on `i2c-3` via `i2cdetect -y 3`). *(Optional lens node deferred until sensor frame capture passes Gate 3; `pm8937_l17` `afvdd` already wired.)*
