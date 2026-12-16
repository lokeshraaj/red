# Native Alpine Linux (Android-Free) Migration Feasibility Report & Plan — Redmi 5A (`riva`)

**Date:** 2026-12-16  
**Device:** Xiaomi Redmi 5A (`riva` / `rova`, Qualcomm MSM8917 Snapdragon 425, 2 GB RAM, 16 GB eMMC)  
**Current State:** Operational crDroid 10.12 (Android 14) + Alpine 3.21.10 chroot IP camera server (**unmodified during this investigation**).

---

## 1. Native Linux Kernel Support (`xiaomi-riva` / MSM8917)

- **Mainline DTS:** Upstream Linux includes `arch/arm64/boot/dts/qcom/msm8917-xiaomi-riva.dts` (using `msm8917.dtsi` and `pm8937.dtsi`).
- **Distribution Kernel:** **postmarketOS** (native Alpine Linux userland) maintains the `xiaomi-riva` port under the **`testing`** tier, built on **`linux-postmarketos-qcom-msm89x7`** / `msm89x7-mainline`.
- **Supported Natively:** CPU (`4× Cortex-A53`), PMIC (`PM8937`), internal eMMC (`mmcblk0`), microSD (`mmcblk1`), display panel (`ili9881c`), touchscreen (`edt,edt-ft5306`), Adreno 308 GPU (`freedreno`), audio, battery/charging, USB RNDIS/CDC gadget SSH, and Wi-Fi (`wcn36xx`).
- **Broken / Incomplete in Mainline:** **Camera** (`Broken` on `xiaomi-riva`; `Partial`/WIP on `qcom-msm89x7`) and **USB OTG Host** (`Broken` on `xiaomi-riva`).

---

## 2. Bootloader & Device-Tree Compatibility

- **Primary Bootloader:** Qualcomm `aboot` (`BOOT.BF.3.3-00221`), already **Unlocked**, legacy **A-only** layout (`boot` = `64 MiB`, `system` = `3,072 MiB`, `userdata` = `10,110 MiB`).
- **Secondary Bootloader Required:** **`lk2nd-msm8952.img`** (already staged locally in `d:\redmi\redmi-alpine-lab\builds\lk2nd-23.1\lk2nd-msm8952.img`). Its DTS (`msm8917-xiaomi-riva.dts`) explicitly matches your phone's exact panel (`ili9881c_HD720p_video_Ebbg_c3b`) and touchscreen (`fts_ts-mi8937`).
- **Boot Mechanism:** `lk2nd` (v17+) boots mainline kernels via standard `extlinux/extlinux.conf` + `msm8917-xiaomi-riva.dtb` from either internal eMMC or an external microSD card (`mmcblk1`).

---

## 3. Wi-Fi & Camera Driver Availability Without Android

### Wi-Fi (`wcn36xx`) — **Available (Mainline)**
- Mainline driver `drivers/net/wireless/ath/wcn36xx` + `qcom-wcnss-pil` supports the Redmi 5A's WCN3620 Pronto radio (2.4 GHz `802.11n`).
- Note: `wcn36xx` can experience BMPS power-save latency unless `iw dev wlan0 set power_save off` is applied at boot.

### Camera Sensors & ISP — **CRITICAL BLOCKER (Requires Kernel/DTS Bring-Up)**
Read-only sysfs inspection on **this physical Redmi 5A** identified the exact camera hardware:
- **Rear 13 MP Sensor (`/sys/class/video4linux/v4l-subdev15/name`):** **`s5k3l8_ofilm_riva`** (Samsung `S5K3L8`, Ofilm module)
- **Front 5 MP Sensor (`/sys/class/video4linux/v4l-subdev16/name`):** **`s5k5e8_ofilm_riva`** (Samsung `S5K5E8`, Ofilm module)

Why they do **not** work out of the box without Android:
1. Upstream `drivers/media/platform/qcom/camss/camss.c` supports `qcom,msm8916-camss` and `qcom,msm8953-camss`, **not** plug-and-play `msm8917` on `xiaomi-riva`. Although `s5k3l8` and `s5k5e8` V4L2 subdev drivers exist in mainline/patch series (targeted at `mido`/`tissot` MSM8953), `msm8917-xiaomi-riva.dts` currently lacks `camss` (CSIPHY/CSID/ISPIF/VFE), CCI I2C, PM8937 regulator sequencing, MCLK, and VCM autofocus bindings.
2. Downstream `/dev/video0..2` nodes belong to Qualcomm's proprietary `msm_camera` driver (`mm-qcamera-daemon`), which requires Android Binder/ION/HAL blobs and cannot operate in pure Alpine Linux.
3. Even after kernel bring-up, `qcom-camss` outputs raw Bayer frames requiring `libcamera` SoftISP/IPA (CPU-heavy on 4× Cortex-A53) for exposure, white balance, and debayering.

---

## 4. Required Firmware & Proprietary Dependencies (Observed in `/firmware/image/`)

All required non-camera firmware blobs already exist on your device (and in `d:\redmi\redmi-alpine-lab\backups\modem.img` and `persist.img`):
- **Wi-Fi / BT (`wcn36xx`):** `wcnss.mdt`, `wcnss.b00`, `b01`, `b02`, `b04`, `b06`, `b09`, `b10`, `b11`, `b12`, plus `WCNSS_qcom_wlan_nv.bin` and `WCNSS_cfg.dat`.
- **Hardware Video Codec (`qcom-venus` / `venus-1.8`):** `venus.mdt`, `venus.b00`–`venus.b04` (enables mainline `h264_v4l2m2m` hardware H.264 encoding without Android `MediaCodec`!).
- **Modem / ADSP (optional for headless IP camera):** `modem.mdt`, `modem.b*`, `mba.mbn`, `adsp.mdt`, `adsp.b*`.

---

## 5. Impact on Existing IP Camera Streaming Software

| Component | Operates Without Android? | Replacement Needed Under Native Alpine |
| :--- | :--- | :--- |
| **`MediaMTX v1.22.1` (`linux_arm64`)** | **Yes** (100% native Linux) | None — works identically (`RTSP`, `WebRTC`, `HLS`). |
| **`FFmpeg 6.1.2`** | **Yes** (100% native Linux) | Switch input from `scrcpy_h264_bridge` pipe to `libcamera` / `v4l2` + `h264_v4l2m2m` (`qcom-venus`). |
| **`ipcam_http_mjpeg.py` (`:8081`)** | **Yes** (100% native Linux) | None — reads `rtsp://127.0.0.1:8554/cam` identically. |
| **`scrcpy-server` + `app_process` + `MediaCodec`** | **No** (Android-only Java/HAL) | Replaced by mainline `qcom-camss` + `s5k3l8` V4L2 driver + `libcamera` + `qcom-venus` (`h264_v4l2m2m`). |

---

## 6. Reversible Boot-Testing & Migration Strategy (Zero Risk to Working Setup)

### Safety Precondition
- Verified backups of all 11 critical partitions already exist in `d:\redmi\redmi-alpine-lab\backups\`. Never touch `sbl1`, `aboot`, `rpm`, `tz`, `modemst1`, `modemst2`, `fsg`, or `persist`.

### Reversible Migration Plan

1. **Stage M1 — Cloud Image Build (GitHub Actions / Codespaces, Zero Phone Writes):**
   - Build a headless **`console`** postmarketOS (native Alpine) image for `xiaomi-riva` (`qcom-msm89x7`) with `openssh`, `iw`, `v4l-utils`, `libcamera`, `ffmpeg`, `mediamtx`, and extracted `firmware-xiaomi-riva` (`wcnss` + `venus-1.8`).
   - Note: `pmbootstrap` inside Codespaces/Actions requires `--privileged` + `/dev/loop*` + `binfmt_misc` (`docker/setup-qemu-action`).
2. **Stage M2 — Non-Destructive RAM Boot Test:**
   - Reboot to Fastboot (`Power + Vol Down`) and run `fastboot boot d:\redmi\redmi-alpine-lab\builds\lk2nd-23.1\lk2nd-msm8952.img` (loads `lk2nd` into RAM only; power-cycle returns straight to crDroid).
3. **Stage M3 — Reversible microSD Card (`mmcblk1`) Native Alpine Test:**
   - Flash the cloud-built postmarketOS image onto a **microSD card** (leaving `system` and `userdata` on internal eMMC 100% untouched!).
   - If `fastboot boot` cannot chainload SD directly, flash `lk2nd-msm8952.img` only to `boot` (`mmcblk0p21`) — crDroid (`system`) and your working IP camera (`userdata`) remain intact, and `fastboot flash boot backups\boot.img` restores Android in `<10s`.
   - Verify native Alpine boot, `wcn36xx` Wi-Fi, and `qcom-venus` (`h264_v4l2m2m`) on the SD card.
4. **Stage M4 — Kernel Camera Bring-Up (`qcom-camss` + `s5k3l8`):**
   - Port/backport `qcom,msm8917-camss` + CCI + `s5k3l8` DTS nodes (extracted from your working `4.19` downstream DTS) into `linux-postmarketos-qcom-msm89x7` in the cloud, test on the microSD card with `media-ctl` / `v4l2-ctl` / `libcamera` until real frames capture.
5. **Stage M5 — Final Android Replacement (Only After Camera Works on SD Card):**
   - With explicit user approval, flash native Alpine rootfs to internal eMMC (`system` `3.0 GiB` or `userdata` `9.87 GiB`), permanently replacing Android/crDroid, and start `MediaMTX` + `ipcam_http_mjpeg.py` via OpenRC.

---

## 7. Honest Feasibility Verdict

- **Native Alpine Linux Boot + Wi-Fi + SSH + `qcom-venus` Hardware Encode:** **HIGH FEASIBILITY (GO)** — testable reversibly on a microSD card without disturbing your working IP camera.
- **Full Android Replacement *With Working Internal Camera* (`s5k3l8`):** **LOW / HARD ENGINEERING EFFORT (CONDITIONAL GO ONLY IF YOU WANT KERNEL C/DTS DEVELOPMENT)** — requires custom mainline kernel `qcom-camss` + `msm8917-xiaomi-riva.dts` + `libcamera` bring-up (weeks to months of kernel work) before wiping Android.
