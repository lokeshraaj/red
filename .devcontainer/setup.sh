#!/usr/bin/env bash
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

echo "[1/3] Updating apt package index..."
sudo apt-get update

echo "[2/3] Installing ARM64 cross-compilation, DTC, and kernel build dependencies..."
sudo apt-get install -y --no-install-recommends \
  git \
  build-essential \
  gcc \
  g++ \
  make \
  cmake \
  python3 \
  python3-pip \
  python3-venv \
  device-tree-compiler \
  gcc-aarch64-linux-gnu \
  g++-aarch64-linux-gnu \
  libc6-dev-arm64-cross \
  binutils-aarch64-linux-gnu \
  bc \
  bison \
  flex \
  libssl-dev \
  libelf-dev \
  libncurses-dev \
  dwarves \
  file \
  cpio \
  xz-utils \
  zstd \
  lz4 \
  bzip2 \
  kmod \
  rsync \
  curl \
  wget \
  unzip \
  ca-certificates

echo "[3/3] Cleaning apt cache to preserve Codespaces 15 GB-month free storage..."
sudo apt-get clean
sudo rm -rf /var/lib/apt/lists/*

echo "Cloud Linux setup complete. Running toolchain verification..."
bash scripts/verify-toolchain.sh
