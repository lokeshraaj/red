# Backup & Recovery Plan — Xiaomi Redmi 5A (`riva`) IP Camera Project

**Last Verified:** 2026-12-16  
**Device:** Xiaomi Redmi 5A (`riva` / unified tree `rova`)  
**Bootloader:** `BOOT.BF.3.3-00221` (Unlocked, Legacy A-only)  
**Host OS:** crDroid 10.12 (`crDroidAndroid-14.0-20250123-rova-v10.12`, Android 14, Linux `4.19.325`) + Magisk `31.1`

---

## 1. Verified Partition Backups (Windows Host: `d:\redmi\redmi-alpine-lab\backups\`)

All 11 critical partition backups passed live `SHA-256` & byte-size verification against `backup-manifest.json`:

| File | Size (Bytes) | SHA-256 Prefix | Purpose |
| :--- | ---: | :--- | :--- |
| `aboot.img` / `abootbak.img` | `1,048,576` | `2131cea0570cec91...` | Unlocked Little Kernel bootloader |
| `boot-unpatched-crdroid-10.12.img` | `21,092,352` | `8abbbf67fcae5e48...` | Clean unpatched crDroid 10.12 boot image |
| `boot.img` | `67,108,864` | `c35859ee6d3251d8...` | Magisk-patched active boot partition |
| `recovery.img` | `67,108,864` | `82384cec07105464...` | Active recovery partition |
| `devinfo.img` | `1,048,576` | `ff842c720ed09b75...` | Device unlock/state info |
| `modem.img` | `88,080,384` | `b371398f9558099d...` | Baseband / WCNSS / ADSP firmware |
| `modemst1.img` / `modemst2.img` | `4,194,304` each | `421da830...` / `d7581432...` | EFS / IMEI / radio calibration |
| `fsg.img` | `4,194,304` | `68f1f46f8147e570...` | Radio calibration backup |
| `persist.img` | `33,554,432` | `7989bfac41127bb4...` | Wi-Fi MAC & sensor calibration |

- **Alpine Rootfs Backup Verified:** `d:\redmi\redmi-lab\nethunter\alpine-minirootfs-3.21.10-aarch64.tar.gz` (`SHA-256: fc957a820e80660eec7c1dde2b619385f153f1c04d0eb537449eb6b6c24ba107`).

---

## 2. Critical Safety Rules (Never Violate)

1. **Never flash or erase** `sbl1`, `sbl1bak`, `aboot`, `abootbak`, `rpm`, `tz`, `devcfg`, `modemst1`, `modemst2`, `fsg`, or `persist`.
2. **Never run `fastboot oem lock`**.
3. **Always unmount Alpine before modifying or deleting `/data/local/alpine`:** `/proc`, `/sys`, `/dev`, `/dev/pts`, and `/sdcard` (FUSE) are bind-mounted inside `/data/local/alpine`. Run `/data/local/bin/alpine-umount` and confirm `grep alpine /proc/mounts` is empty before any cleanup!

---

## 3. Restoration Procedures

### Level 1: Soft Rollback (Alpine / IP Camera Only — No Flashing)
```powershell
# Stop Alpine camera services & cleanly unmount bind mounts
& "d:\redmi\redmi-lab\scripts\enter-alpine.ps1" -Unmount
# Verify zero active mounts under /data/local/alpine
"grep alpine /proc/mounts || echo clean" | adb shell su
```
If any Android background package was disabled via `pm disable-user --user 0 <pkg>`, re-enable it via:
```powershell
adb shell pm enable <pkg>
```

### Level 2: Fastboot Boot/Recovery Restore (If Boot Fails)
Hold **`Power + Volume Down`** (~10 seconds) to enter Fastboot, then run in Windows PowerShell:
```powershell
fastboot devices
fastboot getvar product
fastboot flash boot d:\redmi\redmi-alpine-lab\backups\boot.img
fastboot flash recovery d:\redmi\redmi-alpine-lab\backups\recovery.img
fastboot reboot
```

### Level 3: Full OS Restore
Boot recovery (`Power + Volume Up`) or restore via Fastboot and flash `crDroidAndroid-14.0-20250123-rova-v10.12.zip` (`SHA-256: 9d9fc4a1b6f5168a4234c567656c1114eaa708fd06aa95d4a9ac24da280cc695`) or the official Xiaomi MIUI `riva` Fastboot ROM.
