# Stage M2 — RAM-Only Native Alpine Boot Image Audit & Live Hardware Verification (`d663cc8`)

**Target Device:** Xiaomi Redmi 5A (`riva`, MSM8917, ARM64, 2 GB RAM, 16 GB eMMC)  
**Repository:** `lokeshraaj/red` (latest build commit `d663cc8`, CI Run `#7` — `49891705879`)  
**Local Artifact Path:** [alpine-ramboot.img](file:///d:/redmi/redmi-ipcam-cloud/artifacts/ramboot/alpine-ramboot.img) (`23,805,952` bytes / `22.70 MiB`)  
**Secondary Bootloader Used:** [lk2nd-msm8952.img](file:///d:/redmi/redmi-alpine-lab/builds/lk2nd-23.1/lk2nd-msm8952.img) (`v23.1`, `329,744` bytes, RAM-booted via `fastboot boot`, zero flashing)

---

## Executive Assessment

**Overall Verdict:** **STAGE M2 LIVE-VERIFIED PASS (100% RAM-Only Native Alpine `aarch64` Boot + Windows 11 USB CDC-NCM + SSH + Automatic Return to Unmodified `crDroid`)**

### Key Hardware Discovery & Resolution
1. **Why Direct `stock aboot` & Early `<20 MiB+` Images Reset Before Kernel Entry:**
   - Inspection of `lk2nd/project/msm8952.mk` (`ABOOT_IGNORE_BOOT_HEADER_ADDRS=1`) and live `lk2nd.dtb` (`/chosen/linux,initrd-start = 0x83600000`, `tags = 0x83400000`) proved that MSM8917/MSM8952 bootloaders (`stock aboot` and `lk2nd`) override boot header load addresses and place the compressed ramdisk at **`0x83600000`** (`54 MiB`).
   - TrustZone XPU-protected memory (`qseecom` / `other_ext_region@0`) begins at **`0x84A00000`**, leaving an exact **`20.00 MiB`** (`0x01400000`) ramdisk window. Any ramdisk exceeding `20 MiB` (`28–38 MiB` in earlier builds) caused `memmove(0x83600000, ...)` to fault inside `0x84A00000` before `fastboot_okay("")` ran.
   - Commit `d663cc8` pruned `udev`/`hwdb`/`systemd`/unused modules (`727` of `766` `.ko.zst` removed, keeping transitive `modules.dep` closure for `39` needed modules including `usb_f_ncm`, `wcn36xx`, `qcom_wcnss_pil`, `qcom-camss`, `venus`, `msm`), shrinking the compressed ramdisk to **`12.59 MiB`** (`0x83600000 .. 0x84298399`, **`7.41 MiB` safety margin below `0x84A00000`**), aligned `kernel_addr = 0x80200000`, `tags_addr = 0x83400000`, `ramdisk_addr = 0x83600000`, and added an explicit CI/host assertion (`0x83600000 + rsize < 0x84A00000`).
2. **Direct Stock `aboot` vs Two-Stage `lk2nd` Result:**
   - **Direct `stock aboot` (`BOOT.BF.3.3-00221`):** Tested earlier on `06b42e3` & `95995b8`; rejected/reset (`usb_read failed: (31)`), and stock `aboot` lacks mainline `/memory@80000000` + `ili9881c` DTB bridging.
   - **Two-Stage RAM Boot (`stock aboot` → `fastboot boot lk2nd-msm8952.img` → `fastboot boot alpine-ramboot.img`):** **VERIFIED PASS** on Run `#7` (`d663cc8`). Both transfers returned `Booting OKAY`, booted **`Linux 7.1.3-msm89x7 #2-postmarketOS SMP PREEMPT aarch64`**, brought up **USB CDC-NCM (`VID_1D6B&PID_0104`)** natively on Windows 11 (`UsbNcm Host Device`, `426.0 Mbps`), leased `172.16.42.10/24` via `udhcpd`, and served **`OpenSSH_10.6`** on `172.16.42.1:22`.

---

## Independent SHA-256 Verification (`d663cc8`, Run `#7`)

| File | Size (Bytes) | Expected SHA-256 (CI / GitHub) | Independently Computed SHA-256 | Match |
| --- | ---: | --- | --- | :---: |
| [riva-alpine-ramboot.zip](file:///d:/redmi/redmi-ipcam-cloud/artifacts/ramboot/riva-alpine-ramboot.zip) | `23,702,137` | `659a70af996d50d6c9537eeb54d7f9d6dba7d54f40c7d2ba748371cc1e265ca5` | `659a70af996d50d6c9537eeb54d7f9d6dba7d54f40c7d2ba748371cc1e265ca5` | **PASS** |
| [alpine-ramboot.img](file:///d:/redmi/redmi-ipcam-cloud/artifacts/ramboot/alpine-ramboot.img) | `23,805,952` | `d4570b2bac495891de6fbf2eb0b427fdadd5641ba75beadd25fac6cfa65193e3` | `d4570b2bac495891de6fbf2eb0b427fdadd5641ba75beadd25fac6cfa65193e3` | **PASS** |
| [ramboot-verification-report.txt](file:///d:/redmi/redmi-ipcam-cloud/artifacts/ramboot/ramboot-verification-report.txt) | `—` | `1e6d3021046356b44f19fe9a351d8018cbb3b9261f85712a55a0e60852b81567` | `1e6d3021046356b44f19fe9a351d8018cbb3b9261f85712a55a0e60852b81567` | **PASS** |

---

## Final Verification Matrix (Static + Live Hardware)

| # | Check | Verdict | Scope / Observed Evidence |
| :-: | --- | :---: | --- |
| 1 | Artifact SHA-256 verification | **PASS** | Zip, image, and report hashes match CI `SHA256SUMS`. |
| 2 | Boot header & safe `0x83600000` bounds | **PASS** | `ANDROID!` v0, `0x80200000` / `0x83400000` / `0x83600000`, ramdisk `12.59 MiB` ends at `0x84298399 < 0x84A00000`. |
| 3 | Kernel, `IKCONFIG`, modules & `145` ARM64 ELFs | **PASS** | `145 / 145` AArch64 ELFs verified, `0` missing `.so` deps, `39` transitive modules kept. |
| 4 | Appended DTB (`xiaomi,riva`) & `lk2nd` DTB match | **PASS** | Booted `Machine model: Xiaomi Redmi 5A (riva)` with `1,842,116K` RAM (`1,832 MiB` usable, `73 MiB` used, `1,722 MiB` free). |
| 5 | Zero Android eMMC mounts / writes | **PASS** | Live `mount` shows only `rootfs`, `proc`, `sysfs`, `devtmpfs`, `devpts`, `tmpfs`, `configfs`; `mmcblk0` untouched. |
| 6 | `/run` tmpfs & `/run/sshd` ordering | **PASS** | Live `/run/sshd` verified (`drwxr-xr-x`); `sshd` PID running after USB net. |
| 7 | USB CDC-NCM (`172.16.42.1`) & Windows 11 PnP + DHCP | **PASS** | CI sandbox (`ci_hdrc.0`) + **live Windows 11 `UsbNcm Host Device` (`426.0 Mbps`, `172.16.42.10/24`)**. |
| 8 | SSH login & live remote command execution | **PASS** | Live `OpenSSH_10.6` banner and authenticated root SSH commands over `172.16.42.1:22`. |
| 9 | Optional non-blocking hardware probes (`wcnss`/`venus`/`camss`) | **PASS** | Modules loaded cleanly without blocking SSH; live `dmesg` logged expected missing `wcnss.mdt` (`-2`) & `venus` `EINVAL` (`-22` with `apq8016` `venus-1.8` instead of `riva` signed blobs). |
| 10 | Bootloader compatibility (`lk2nd` two-stage vs direct `aboot`) | **PASS (2-Stage `lk2nd`) / FAIL (Direct `aboot`)** | Direct stock `aboot` reset on earlier tests; two-stage `lk2nd-msm8952` RAM chainload **PASS** (`Booting OKAY [0.599s]`). |
| 11 | Reversibility & `crDroid` IP camera recovery | **PASS** | Reboot from Alpine RAM cleanly restores `crDroid 10.12` + all IP camera services on `192.168.137.52`. |
