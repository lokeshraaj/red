# Redmi 5A (`riva`) Cloud Linux Build Environment

Free cloud-based Ubuntu 24.04 Linux environment for ARM64 (`aarch64`) cross-compilation, Device Tree / kernel tooling, and Alpine Linux IP camera package preparation — with **zero local WSL2/VMs** and **zero credit card required**.

## Architecture Decision (From Phase 1)

- **Device Target:** Xiaomi Redmi 5A (`riva`, MSM8917 Snapdragon 425, 2 GB RAM, 16 GB storage)
- **OS Strategy:** Minimal **Android 14 (`crDroid 10.12`)** kernel + Qualcomm Camera HAL (`mm-qcamera-daemon`) paired with rooted **Alpine Linux 3.21 (`aarch64`)** chroot (`/data/local/alpine`) for the local Wi-Fi IP camera server (because pure mainline/postmarketOS has no working camera driver on `xiaomi-riva`).
- **Cloud Build Host:**
  - **Interactive:** GitHub Codespaces (`2-core / 8 GB RAM / 32 GB SSD`, Ubuntu 24.04; free tier: `120 core-hours/month` + `15 GB-months` storage).
  - **Batch Builds & Artifact Export:** GitHub Actions (`ubuntu-24.04`, `4 vCPUs / 16 GB RAM`; unlimited minutes on public repos, 2,000 min/month on private repos).

## Quick Verification Inside Cloud Terminal

```bash
bash scripts/verify-toolchain.sh
```

## Cost-Safety Rules

1. Keep your GitHub Personal billing spending limit at **`$0`** (or leave billing unconfigured).
2. **Delete** stopped Codespaces when finished for the day (commit/push changes to Git first) — stopped Codespaces still consume the `15 GB-months` free storage pool.
3. Never commit partition backups (`*.img`) or large binaries into this repository.
