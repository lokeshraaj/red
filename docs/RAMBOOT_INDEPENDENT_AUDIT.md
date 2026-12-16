# Stage M2 — Independent RAM-Only Alpine Boot Image Audit (Updated for `daa3fbf`)

**Target Device:** Xiaomi Redmi 5A (`riva`, MSM8917, ARM64, 2 GB RAM, 16 GB eMMC, stock `aboot` `BOOT.BF.3.3-00221`)  
**Repository:** `lokeshraaj/red` (commit `daa3fbf`, fixing defects from base commit `06b42e3`)  
**GitHub Actions Run:** `49873341194` (Run `#4`) — Artifact `riva-alpine-ramboot` (`48,818,214` bytes zip)  
**Local Artifact Path:** [alpine-ramboot.img](file:///d:/redmi/redmi-ipcam-cloud/artifacts/ramboot/alpine-ramboot.img) (`48,977,920` bytes / `46.71 MiB`)  
**Audit Scope:** Strictly cloud build + host-side static & mock-sysfs verification. Zero ADB/Fastboot commands executed on the connected Redmi 5A (`crDroid 10.12` + operational IP camera untouched).

---

## Executive Assessment

**Overall Verdict:** **CLOUD BUILD & STATIC / SANDBOX AUDIT PASS — READY FOR SUPERVISED `fastboot boot` TEST WHEN USER APPROVES** (Runtime stock `aboot` execution and live Windows 11 `UsbNcm` enumeration on physical hardware remain **UNKNOWN** until tested on the phone).

### Fixes Completed Since Base Commit `06b42e3`
1. **USB Gadget Switched to Single-Function CDC-NCM (`usb_f_ncm`) via `/usr/bin/ramboot-usb-net`:**
   - Replaced the broken RNDIS setup (missing Windows `os_desc`, broken relative symlink `ln -s functions/rndis.usb0 configs/c.1/`, non-existent `modprobe g_ether`, and conflicting Google ADB VID/PID `0x18d1:0x4ee7`).
   - Uses standard Linux Foundation VID/PID `0x1d6b:0x0104`, `bcdUSB = 0x0200`, `bcdDevice = 0x0100`, IAD composite class `0xEF / 0x02 / 0x01`, fixed unicast locally-administered MACs (`dev_addr = 02:5a:52:49:56:01`, `host_addr = 02:5a:52:49:56:02`), proper absolute ConfigFS symlink `$G/configs/c.1/ncm.usb0 -> $G/functions/ncm.usb0`, and ChipIdea MSM8917 UDC selection (`*ci_hdrc*` / `*78db000*`).
   - Configures `172.16.42.1/24` on the resolved NCM interface and starts `udhcpd -S` (`172.16.42.2`–`172.16.42.10`, lease file `/run/udhcpd.leases`).
   - **Important Boundary:** Host-side sandbox execution and USB descriptor validation **PASS**, but **live Windows 11 `UsbNcm` enumeration has NOT yet been tested on hardware**.
2. **SSH Startup Ordering & `/run/sshd` Fixed:**
   - `/init` mounts `tmpfs` on `/run` **before** creating `/run/sshd` (`0755`, `0:0`), executes `/usr/bin/ramboot-usb-net` synchronously, verifies `172.16.42.1/24` and `/run/sshd`, and only then starts `/usr/sbin/sshd -E /run/sshd.log`.
3. **Optional Non-Blocking Hardware Probes:**
   - `qcom_wcnss_pil`, `wcn36xx`, `venus_*`, and `qcom_camss` load strictly **after** `sshd`, log non-fatally to `/run/ramboot-init.log`, never block USB networking/SSH if WCNSS firmware is unavailable, and never mount eMMC.
4. **Full 183-Binary ARM64 Audit Fix (`qemu-aarch64-static` Removed):**
   - Exhaustive ELF scanning (`scripts/verify-ramboot-image.py`) detected an x86_64 `usr/bin/qemu-aarch64-static` binary copied from the build chroot in `06b42e3`. Stripping `qemu-*` reduced the image by `2.06 MiB` (giving `5.40 MiB` headroom before `qseecom@84a00000`) and yielded `183 / 183` pure `aarch64` (`0xb7`) ELFs with zero missing shared libraries.

---

## Independent SHA-256 Verification (`daa3fbf`)

| File | Size (Bytes) | Expected SHA-256 (CI / GitHub) | Independently Computed SHA-256 | Match |
| --- | ---: | --- | --- | :---: |
| [riva-alpine-ramboot.zip](file:///d:/redmi/redmi-ipcam-cloud/artifacts/ramboot/riva-alpine-ramboot.zip) | `48,818,214` | `b23f98f19f523c6e260f0f2bd52ae517698f83fdaed1ac6a337bcdf6b4f362c5` | `b23f98f19f523c6e260f0f2bd52ae517698f83fdaed1ac6a337bcdf6b4f362c5` | **PASS** |
| [alpine-ramboot.img](file:///d:/redmi/redmi-ipcam-cloud/artifacts/ramboot/alpine-ramboot.img) | `48,977,920` | `4c63ea79e4022a563450f4c4a43e3152316245c30f948985e623e4a9cb995abf` | `4c63ea79e4022a563450f4c4a43e3152316245c30f948985e623e4a9cb995abf` | **PASS** |
| [ramboot-verification-report.txt](file:///d:/redmi/redmi-ipcam-cloud/artifacts/ramboot/ramboot-verification-report.txt) | `2,051` | `06beecd05340e897b02d08252ecce1bffb11a65343ef342103e44524b3822c99` | `06beecd05340e897b02d08252ecce1bffb11a65343ef342103e44524b3822c99` | **PASS** |

---

## Summary Checklist (Checks 1–12 & Automated Verification)

| # | Check | Verdict | Evidence (`daa3fbf`) |
| :-: | --- | :---: | --- |
| 1 | Image SHA-256 verification | **PASS** | Exact match (`4c63ea79e4022a563450f4c4a43e3152316245c30f948985e623e4a9cb995abf`). |
| 2 | Android boot header parsing | **PASS** | Legacy `ANDROID!` v0, page `2048`, valid SHA-1 `id`, `0x80008000` / `0x82000000` / `0x80000100`. |
| 3 | Kernel, ramdisk, ARM64 ELFs & `IKCONFIG` | **PASS** | Kernel `7.1.3-msm89x7` ARM64 (`25.69 MiB` raw); **`183 / 183` ELFs verified `aarch64` (`0xb7`)**, 0 missing `.so` deps (`qemu-*` stripped). |
| 4 | Appended DTB model & integrity | **PASS** | `48,666`-byte FDT v17 (`xiaomi,riva`, `qcom,msm8917`), USB peripheral `okay`; `camss`/`cci`/`simplefb`/`serial` `disabled` (expected headless baseline). |
| 5 | `/init` & scripts non-destructive to eMMC | **PASS** | Zero `mount`/`fsck`/`mkfs`/`dd` on `mmcblk*`; mounts only `proc`, `sysfs`, `devtmpfs`, `devpts`, `tmpfs`, `configfs`. |
| 6 | `/dev` nodes, `devtmpfs` & `/run/sshd` ordering | **PASS** | `/run` mounted as `tmpfs` strictly BEFORE `mkdir -p /run/sshd` (`0755`); `/dev/{console,null,tty,zero,pts}` + `devtmpfs`. |
| 7a | USB ConfigFS CDC-NCM descriptors & host sandbox test | **PASS** | `verify-ramboot-image.py` validated `0x1d6b:0x0104`, `0xEF/0x02/0x01`, unicast local MACs, valid `ncm.usb0` symlink, `172.16.42.1/24`, `udhcpd.conf`, and CI POSIX sandbox execution binding `ci_hdrc.0`. |
| 7b | Live Windows 11 USB enumeration & DHCP test | **UNKNOWN** | Untested on physical Redmi 5A (device commands prohibited in this stage). |
| 8 | SSH configuration, keys & ordering | **PASS** | `sshd -t` passed in chroot; 4 `0600` keys; starts strictly AFTER `ramboot-usb-net` + `172.16.42.1` + `/run/sshd` checks. |
| 9 | Non-overlapping RAM ranges | **PASS** | Kernel ends `0x819b8000` (`6.28 MiB` gap to ramdisk `0x82000000`); compressed ramdisk (`36.60 MiB`) ends **`0x84499911`** (`5.40 MiB` gap before `qseecom@84a00000`). |
| 10 | Stock `aboot` (`BOOT.BF.3.3-00221`) runtime compatibility | **UNKNOWN** | Header v0 geometry matches stock, but `0x82000000` acceptance, `25.69 MiB` kernel decompression, `/memory` ATAG/FDT injection, and `board-id` match without `<0x2000b 2>` cannot be proven offline. |
| 11 | Headless boot & optional non-blocking Wi-Fi | **PASS** | Starts SSH cleanly without display/Android services or `wcnss` firmware (WCNSS blobs remain optional/missing for later Wi-Fi phase). |
| 12 | Pure RAM execution without `userdata`/`system` | **PASS** | `89.79 MiB` uncompressed rootfs + tmpfs live strictly in DRAM; crDroid partitions remain untouched. |

---

## Host-Side Automated Verification Details ([verify-ramboot-image.py](file:///d:/redmi/redmi-ipcam-cloud/scripts/verify-ramboot-image.py))

Ran both inside GitHub Actions (`ubuntu-24.04` during Run `#4`) and locally on Windows after artifact download:

- **GitHub Actions CI (`ubuntu-24.04`):**
  - `HEADER_ASSERTIONS : PASS`
  - `VERIFY_RAMBOOT_IMG : PASS`
  - `ALL_ELF_AARCH64_CHECKED : 183 binaries (0 missing shared libs)`
  - `USB_GADGET_CONFIG : CDC-NCM (VID=0x1d6b, PID=0x0104, cls=0xEF/0x02/0x01, IP=172.16.42.1/24)`
  - `INIT_ORDERING_GUARD : PASS (tmpfs /run -> /run/sshd -> usb-net -> sshd -> optional modules)`
  - `USB_SANDBOX_SIMULATION : PASS (sandbox bound ci_hdrc.0, symlink ok, 172.16.42.1/24 + udhcpd verified)`
- **Local Windows Post-Download Run (`D:\redmi\redmi-ipcam-cloud\artifacts\ramboot\alpine-ramboot.img`):**
  - `VERIFY_RAMBOOT_IMG : PASS` (exact SHA-256 match, 183 ARM64 ELFs, descriptor byte layout & MAC checks, `/init` ordering guard).
  - `USB_SANDBOX_SIMULATION : SKIPPED` on Windows host (executed on POSIX runner in CI).

---

## Windows Host Static IP Fallback (If Needed After `fastboot boot`)

`udhcpd` serves `172.16.42.2`–`172.16.42.10` (`255.255.255.0`) over USB CDC-NCM automatically. If Windows assigns an APIPA address (`169.254.x.x`) instead of accepting DHCP, set static IPv4 on the **USB NCM / Remote Network** adapter on Windows:
- **IP Address:** `172.16.42.2`
- **Subnet Mask:** `255.255.255.0`
- **Gateway / DNS:** *(leave blank)*
- **SSH Target:** `ssh root@172.16.42.1` (password `alpine`, `PermitRootLogin yes`)

---

## Assessment: Should `fastboot boot` Be Executed Next?

- **Data Safety:** Verified non-destructive (RAM-only `initramfs` + `tmpfs`, zero eMMC writes/mounts).
- **Readiness Verdict:** **GO FOR SUPERVISED ON-DEVICE BOOT TEST (once explicitly approved by user)** — all offline-fixable image defects from `06b42e3` are resolved and verified. Physical `stock aboot` handoff (`Check 10`) and live Windows 11 `UsbNcm` enumeration (`Check 7b`) can only be verified on the device itself.
