# Native Alpine Linux Migration: Stage M3 Live Verification & Stage M4/M5 Technical Gate

**Device:** Xiaomi Redmi 5A (`riva`, MSM8917, ARM64, 2 GB RAM, 16 GB eMMC)  
**Test Image:** Local RAM-only build `alpine-ramboot-m3.img` (`25,597,952` bytes / `24.41 MiB`, `SHA-256: 0f9bcc07ca0e8e74aae4b727efa734bfabf5dfb8c87fa504880246ab46409a6c`) built atop Run `#7` (`d663cc8`) + locally extracted signed firmware from `modem.img` & `/persist` (proprietary blobs kept local, never committed to GitHub).

---

## Stage Completion Status

| Stage | Scope | Status | Verified Result |
| --- | --- | :---: | --- |
| **M1** | Cloud postmarketOS/Alpine build & kernel audit | **COMPLETE** | `linux-postmarketos-qcom-msm89x7` `7.1.3` + `msm8917-xiaomi-riva.dtb` audited (`Run #8`). |
| **M2** | Non-destructive RAM boot, Windows USB CDC-NCM & SSH | **COMPLETE** | Two-stage `lk2nd` RAM boot (`Run #7` `d663cc8`), `UsbNcm` `426.0 Mbps` (`172.16.42.10` ↔ `172.16.42.1`), `OpenSSH_10.6`, zero eMMC mounts. |
| **M3** | Wi-Fi (`wcn36xx`) & Hardware Video Codec (`qcom-venus`) in RAM | **COMPLETE** | **Live verified on phone:** `wlan0` 2.4 GHz scan PASS + `qcom-venus` `/dev/video0` (`NV12 → H264`) & `/dev/video1` PASS. |
| **M4** | Internal camera sensor + `qcom-camss` bring-up | **BLOCKED** | Missing mainline `s5k3l8.c`/`s5k5e8.c` sensor C drivers & disabled `camss`/`cci` DT bindings on `7.1.3-msm89x7`. |
| **M5** | Replace `crDroid` on internal eMMC | **HALTED (SAFETY GATE)** | Blocked per project safety policy until Stage M4 internal camera capture works (or explicit override). `crDroid` + working IP camera remain 100% intact. |

---

## Stage M3 Live Hardware Proof (Executed Purely in RAM)

Booted via two-stage RAM-only `lk2nd-msm8952.img` → `alpine-ramboot-m3.img` (`14.30 MiB` compressed ramdisk ending at `0x8444de4d < 0x84A00000`, `Booting OKAY [0.601s]`):

1. **Wi-Fi (`qcom_wcnss_pil` + `wcn36xx`) — WORKING:**
   - Firmware loaded from `/lib/firmware/wcnss.mdt` (`7,324` B) + `wcnss.b00`–`b12` + `/lib/firmware/wlan/prima/WCNSS_qcom_wlan_nv.bin` (`31,723` B).
   - Kernel log: `remoteproc0: remote processor a204000.remoteproc is now up`, `WCNSS Version 1.5 1.2`, `wcn36xx: firmware WLAN version 'WCN v2.0 ...' firmware API 1.5.1.2`, MAC `02:00:e4:64:d4:da`.
   - `ip link set wlan0 up && iw dev wlan0 set power_save off && iw dev wlan0 scan` detected local 2.4 GHz SSIDs cleanly (`-26.00 dBm` / `-32.00 dBm` at `2412.0 MHz`).
   - *(Note: `wpa_supplicant` was omitted in `d663cc8` to stay under `lk2nd`'s `20 MiB` ramdisk ceiling; open/OWE or static minimal `wpa_supplicant` without `dbus`/`systemd` can fit within the `5.5 MiB` remaining headroom for an AP association test when needed.)*

2. **Hardware Video Encoder/Decoder (`qcom-venus`) — WORKING:**
   - Firmware loaded from `/lib/firmware/venus.mdt` (`6,812` B) + `venus.b00`–`b04`.
   - `v4l2-ctl --list-devices` exposed:
     - **`/dev/video0`**: `Qualcomm Venus video encoder (plat:1d00000.venus:enc)` — `VIDIOC_ENUM_FMT` confirmed `NV12` → `H264` hardware M2M encoding!
     - **`/dev/video1`**: `Qualcomm Venus video decoder (plat:1d00000.venus:dec)`.

---

## Stage M4 Technical Blocker Audit (`s5k3l8` / `s5k5e8` / `camss`)

Inspected both `msm89x7-mainline/linux` (`v7.1.3-r1`) upstream kernel sources and the Redmi 5A's working `crDroid` (`4.19`) DTB ([boot-unpatched-crdroid-10.12.img](file:///d:/redmi/redmi-alpine-lab/backups/boot-unpatched-crdroid-10.12.img)):

1. **Missing Mainline Sensor C Drivers:**
   - Redmi 5A sensors identified in sysfs & downstream DTB:
     - Rear 13 MP: `s5k3l8_ofilm_riva` (plus variant `ov13855_qtech`) with actuator (`qcom,actuator` VCM, `2.85V`) & flash LED.
     - Front 5 MP: `s5k5e8_ofilm_riva` / `s5k5e8_qtech_riva` (CCI slave `0x5a`).
   - Upstream `msm89x7-mainline` `v7.1.3-r1` `drivers/media/i2c/` contains `s5k2xx.c`, `s5k3m5.c`, `s5k5baf.c`, `s5k6a3.c`, `s5kjn1.c` — **neither `s5k3l8.c` nor `s5k5e8.c` exists**.
2. **Disabled ISP & Unwired Power/Clock/CCI Graph in `msm8917-xiaomi-riva.dtb`:**
   - `/soc@0/camss@1b34000` (`qcom,msm8917-camss`) and `/soc@0/cci@1b0c000` (`qcom,msm8974-cci`) are both `status = "disabled"`.
   - Mainline DTS lacks the downstream PM8937 regulator supplies (`cam_vdig` `1.2V`, `cam_vio` `1.8V`, `cam_vana` `2.8V`, `cam_vaf` `2.85V`), `24 MHz` MCLK clocks (`0x16e3600`), reset/standby GPIO power-up sequencing, and MIPI CSI-2 lane endpoint wiring, plus `libcamera` SoftISP/IPA tuning for raw Bayer capture.
3. **Why Flashing `crDroid` Away Now (Stage M5) Would Break Your Camera:**
   - Replacing `crDroid` with native Alpine right now would yield a headless Linux device with USB NCM, `wcn36xx` Wi-Fi, and `qcom-venus` H.264 M2M — **but zero `/dev/video*` camera capture**, destroying the working `crDroid` + `/data/local/alpine` RTSP/WebRTC/MJPEG IP camera without an alternative capture pipeline.

---

## Recovery Status
- Phone was cleanly rebooted back to `crDroid 10.12` on internal eMMC. Zero partitions were flashed, erased, or modified.
