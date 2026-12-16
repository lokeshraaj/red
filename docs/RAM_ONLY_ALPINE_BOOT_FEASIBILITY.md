# Feasibility Report: 100% RAM-Only Native Alpine Linux Boot on Redmi 5A (`riva`) (No SD Card, Zero Flashing)

**Date:** 2026-12-16  
**Device:** Xiaomi Redmi 5A (`riva`, MSM8917 Snapdragon 425, `2 GB` RAM, Unlocked `aboot` `BOOT.BF.3.3-00221`)  
**Constraint:** No microSD card, zero eMMC writes/mounts, zero partition flashing, preserve existing crDroid + working IP camera.

---

## 1. Bootloader-Only Test vs. Actual Android-Free Alpine Linux Boot

| Aspect | Bootloader-Only Test (Already Done in Stage M2) | Actual Android-Free Alpine Linux Boot (Target) |
| :--- | :--- | :--- |
| **What Runs in RAM** | `lk2nd-msm8952 23.1` (Little Kernel secondary bootloader only) | Mainline Linux `7.1.3` ARM64 kernel + `msm8917-xiaomi-riva.dtb` + Alpine `initramfs`/rootfs |
| **What Happens** | Phone displays `lk2nd-msm8952 23.1 fastboot mode` and waits for Fastboot | Linux kernel boots, initializes SoC/USB-RNDIS/Wi-Fi, launches Alpine `/sbin/init` (OpenRC/BusyBox) + SSH completely in RAM |
| **Android Involvement** | None (stopped at bootloader) | None (100% Android-free Linux kernel + Alpine userland) |
| **eMMC Impact** | Zero | Zero (if rootfs is packed inside `initramfs` and eMMC is never mounted) |

---

## 2. Can `fastboot boot` Load Kernel, DTB & Rootfs Into RAM?

- **Stock `aboot` (`BOOT.BF.3.3-00221`) Capability:**
  - Confirmed via `fastboot getvar all`: **`max-download-size: 0x1ff00000` (`~511 MiB`)**, `unlocked: yes`.
  - Stock `aboot` supports `fastboot boot <boot.img>` directly into DRAM (`0x80000000` base) without touching flash.
- **How Kernel + DTB + Alpine Rootfs Are Packaged for RAM Boot:**
  1. **Kernel + DTB:** Concatenate `vmlinuz` (`Image.gz`) + `msm8917-xiaomi-riva.dtb` into `Image.gz-dtb` (standard Qualcomm legacy Android `boot.img` v0/v1 format via `mkbootimg --pagesize 2048 --base 0x80000000`).
  2. **Alpine RootFS inside Initramfs:** Pack Alpine `3.21` `aarch64` rootfs + kernel modules (`wcn36xx`, `qcom_camss`, `venus`, `g_ether`/RNDIS) into a single compressed `initramfs.cpio.xz` (`cpio` archive) that mounts `tmpfs`/runs directly in RAM without looking for `/dev/mmcblk0` or `/dev/mmcblk1`.
- **Two Bootloader Paths & Exact Observed Caveats:**
  - **Path A (Direct `aboot` → `fastboot boot alpine-ram.img`):** Single USB transfer directly from stock Fastboot (`aboot`). *Caveat:* Bypasses `lk2nd`'s display-panel and MAC DT fixups (`lk2nd,match-panel`); screen may remain black/uninitialized even if Linux boots cleanly and exposes USB RNDIS SSH (`172.16.42.1`).
  - **Path B (Two-Stage `aboot` → `lk2nd` in RAM → `fastboot boot alpine-ram.img`):** Loads `lk2nd` into RAM first, then sends `alpine-ram.img` to `lk2nd`'s Fastboot so `lk2nd` patches panel/MAC DTB properties before jumping to Linux. *Observed Blocker on This Phone:* During Stage M2, `lk2nd`'s USB endpoint timed out (`AdbWriteEndpointSync failed: semaphore timeout (121)`) on follow-up Fastboot commands. Needs verification of whether replugging USB inside `lk2nd` clears the endpoint stall; otherwise Path A is the reliable single-shot RAM-boot path.
  - **Why "combined `lk2nd + boot.img` at 512 KiB offset" doesn't apply to RAM boot:** `lk2nd`'s 512 KiB offset / `extlinux.conf` lookup reads from eMMC/SD block storage, not from trailing bytes in an `aboot` `fastboot boot` RAM buffer.

---

## 3. Exact RAM Requirements (`2 GB` Physical / `~1.8 GiB` Usable)

Observed usable DRAM on your Redmi 5A (`free -h`): **`~1,840 MiB` (`1.8 GiB`)** after TrustZone/modem/ADSP reservations.

| Component | Minimal Alpine RAM Boot (SSH + Wi-Fi + Kernel/V4L2 Audit) | Full Alpine IP-Cam Stack in RAM (Adding `FFmpeg` + `MediaMTX`) |
| :--- | ---: | ---: |
| **Fastboot `boot.img` Download Size** *(limit: `511 MiB`)* | `~25–35 MiB` | `~60–80 MiB` |
| **Linux Kernel (`vmlinuz` `11 MiB` → uncompressed + slabs/DMA)** | `~65–90 MiB` | `~65–90 MiB` |
| **`msm8917-xiaomi-riva.dtb`** | `< 1 MiB` | `< 1 MiB` |
| **Uncompressed Alpine `rootfs` in RAM (`initramfs` / `tmpfs`)** | `~60–90 MiB` | `~180–230 MiB` |
| **Active Services (`sshd`, `wpa_supplicant`, `udev`, buffers)** | `~50–80 MiB` | `~90–140 MiB` |
| **Total RAM Consumed** | **`~180–260 MiB`** | **`~340–460 MiB`** |
| **Remaining Free RAM (out of `1,840 MiB`)** | **`~1,580+ MiB` (~86% free)** | **`~1,380+ MiB` (~75% free)** |

---

## 4. Zero-eMMC Protection Rules

- Kernel command line & `init` must **not** run `pmos_root_uuid` eMMC scans, `fsck`, or `mount -o rw /dev/mmcblk0*`.
- Include the needed firmware blobs (`wcnss.*`, `WCNSS_qcom_wlan_nv.bin`, `venus.*` extracted from your existing local backups `modem.img`/`persist.img` in the cloud/host) directly inside `/lib/firmware/` of the RAM `initramfs` so internal eMMC is **never even read**.
- Powering off or holding Power (~12s) wipes RAM and boots straight back into unmodified crDroid + your working IP camera.

---

## 5. Feasibility Verdict

- **100% RAM-Only Native Alpine Linux Boot (No SD Card, Zero Flashing):** **FEASIBLE (GO)** — fits easily inside `511 MiB` Fastboot download limit and uses `< 300 MiB` of your `1,840 MiB` usable RAM.
- **Practical Risks to Expect:**
  1. Direct `aboot` `fastboot boot` (Path A) may boot headlessly (black screen, reachable only over USB RNDIS SSH) if `lk2nd`'s panel init is skipped, and `lk2nd` (Path B) showed a USB timeout after boot in Stage M2.
  2. As established in the kernel audit, mainline `qcom-camss` still lacks `s5k3l8` driver/DTS wiring for the internal camera — so a RAM-only Alpine boot will verify **pure Linux kernel + USB SSH + Wi-Fi (`wcn36xx`) + `qcom-venus`**, not camera streaming yet.
