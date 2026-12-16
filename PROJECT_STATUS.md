# Project Status: Redmi 5A (`riva`) -> Alpine Linux -> Local IP Camera Server

**Target Hardware:** Xiaomi Redmi 5A (`riva`, Qualcomm MSM8917 / Snapdragon 425, ARM64, 2 GB RAM, 16 GB eMMC, rear `s5k3l8_ofilm_riva` 13 MP, front `s5k5e8_ofilm_riva` 5 MP)  
**Repository:** `lokeshraaj/red` (workspace: `D:\redmi\redmi-ipcam-cloud`)  
**Safety Baseline:** Android `crDroid 10.12` + Android-hosted Alpine IP camera (`/data/local/alpine`, `scrcpy` + `mediamtx`) remain untouched and operational on internal eMMC. Zero eMMC flashes performed in native migration stages.

---

## Overall Roadmap Status

| Phase / Stage | Description | Status | Key Evidence / Outcome |
|---|---|---|---|
| **Phases 1–10 (Track 1: Android-Hosted Alpine IP Camera)** | Feasibility, GitHub Codespaces / Actions CI, `scrcpy_h264_bridge`, RTSP/MJPEG (`mediamtx`), automation | **OPERATIONAL** | Working IP camera verified on local Wi-Fi (`192.168.137.52`), preserved intact on eMMC. |
| **Stage M1** | Native Alpine / postmarketOS feasibility, DTB & bootloader analysis (`lk2nd`) | **COMPLETE** | `linux-postmarketos-qcom-msm89x7` `v7.1.3-r1` + `msm8917-xiaomi-riva.dtb` identified; non-destructive `lk2nd` two-stage RAM boot designed (`docs/RAM_ONLY_ALPINE_BOOT_FEASIBILITY.md`). |
| **Stage M2** | Non-destructive RAM-only Alpine boot image, independent audit, CDC-NCM USB net & SSH | **COMPLETE** | GitHub Actions Run `#7` (`d663cc8`) `alpine-ramboot.img` (`23,805,952` B) booted via `lk2nd-msm8952` (`UsbNcm` `172.16.42.1`, `OpenSSH_10.6`, zero eMMC mounts). |
| **Stage M3** | Native Wi-Fi (`wcn36xx`) + HW video codec (`qcom-venus`) RAM verification | **COMPLETE** | Local RAM build `alpine-ramboot-m3.img` verified `wlan0` 2.4 GHz scan (`wcn36xx`) + `qcom-venus` `/dev/video0` (`NV12->H264`) & `/dev/video1` (`docs/STAGE_M3_M4_STATUS_AND_CAMERA_BLOCKER.md`). |
| **Stage M4 — Phase A** | Native camera source & DTB investigation (`CAMSS`, `CCI`, `S5K3L8`, `S5K5E8`) | **COMPLETE** | Audited `v7.1.3-r1` `camss`/`cci`/`s5k3m5.c`/`msm8937-xiaomi-land.dts`, `pmaports-nura`, `patchwork` (`s5k5e8` v4/v5), and `crDroid 10.12` DTB; verified GPIOs, MCLKs, PM8937 LDOs, RDI-only RAW10 limitation, and isolated `UNKNOWN` S5K3L8 register gap. |
| **Stage M4 — Phase B** | Technical design, test plan & status deliverables | **COMPLETE** | Authored `docs/STAGE_M4_CAMERA_PORT_DESIGN.md`, `docs/STAGE_M4_CAMERA_TEST_PLAN.md`, `docs/STAGE_M4_CAMERA_IMPLEMENTATION_STATUS.md`. |
| **Stage M4 — Phase C Step 1** | Minimal DTS implementation (`&camss` + `&cci` + rear GPIOs) | **DONE (CLOUD READY)** | Authored `patches/msm89x7-v7.1.3/0001-arm64-dts-qcom-msm8917-xiaomi-riva-enable-camss-cci.patch` (`git apply --check` passed on `v7.1.3-r1`). |
| **Stage M4 — Phase D** | GitHub Actions ARM64 kernel/DTB/ramboot build & automated validation | **IMPLEMENTED (CI PENDING)** | Added `scripts/build-m4-kernel-cloud.sh`, `scripts/build-m4-ramboot-cloud.sh`, `--m4-camera` checks in `scripts/verify-ramboot-image.py`, and `.github/workflows/build-m4-ramboot-riva.yml`. |
| **Stage M4 — Phase C Step 2** | Sensor driver `drivers/media/i2c/s5k3l8.c` & DT endpoint | **GATED (`UNKNOWN` REGISTERS)** | Awaiting resolution of S5K3L8 init/mode/PLL register tables & 7-bit CCI address before emitting driver C code. |
| **Stage M4 — Phase E** | Incremental RAM-only phone hardware camera testing | **PENDING (EXPLICIT APPROVAL REQUIRED)** | Zero phone commands run in Stage M4; requires separate user authorization. |
| **Stage M5** | Replace Android on internal eMMC with native Alpine IP camera | **HALTED (SAFETY GATE)** | Blocked until Stage M4 achieves verified native frame capture + debayer/encode pipeline. |

---

## Completed Build & Verification Commands (Observed)

- **Stage M2 (`d663cc8` / `f09a9be`):**
  - `python scripts/verify-ramboot-image.py artifacts/ramboot/alpine-ramboot.img` -> Verified ARM64 kernel + DTB + `0x83400000`/`0x83600000` load layout + zero eMMC mounts (`docs/RAMBOOT_INDEPENDENT_AUDIT.md`).
  - `SHA-256` (`artifacts/ramboot/alpine-ramboot.img`): `d4570b2bac495891de6fbf2eb0b427fdadd5641ba75beadd25fac6cfa65193e3`.
- **Stage M4 Phase A & B (Cloud/Local Read-Only Inspection Only):**
  - Inspected `msm89x7-mainline/linux` (`v7.1.3-r1`, commit `50f9719b10cef792432485b0139fbcb913316e07`), `nura/pmaports` (`linux-postmarketos-qcom-msm89x7/APKBUILD` & `.aarch64` config), `patchwork.linuxtv.org` (`#175723`, `#175732`, `#174868`), and extracted `crDroid 10.12` + mainline `7.1.3` DTBs.

---

## Recovery Instructions (Unchanged — Intact `crDroid` eMMC)

1. Phone currently remains untouched on `crDroid 10.12`.
2. During any future authorized Stage M4 Phase E RAM-only test:
   - Never flash `boot`, `system`, `vendor`, `userdata`, or `persist`.
   - Use only `fastboot boot lk2nd-msm8952.img` followed by `fastboot boot alpine-ramboot-m4.img`.
   - Rebooting the phone (`reboot` / holding Power) cleanly restores `crDroid 10.12` and the operational IP camera (`docs/RECOVERY_PLAN.md`).
