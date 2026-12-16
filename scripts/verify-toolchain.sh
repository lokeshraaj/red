#!/usr/bin/env bash
set -euo pipefail

echo "=== Cloud Linux Environment Verification ==="
echo "OS:"
grep -E '^(PRETTY_NAME|VERSION_ID)=' /etc/os-release || uname -a

echo ""
echo "CPU & RAM:"
nproc
free -h

echo ""
echo "Disk Space:"
df -h .

echo ""
echo "Required Tools:"
for cmd in git gcc g++ make cmake python3 dtc aarch64-linux-gnu-gcc aarch64-linux-gnu-g++ aarch64-linux-gnu-ld; do
  if command -v "$cmd" >/dev/null 2>&1; then
    printf "  [OK] %-26s -> %s\n" "$cmd" "$("$cmd" --version | head -n 1)"
  else
    printf "  [MISSING] %s\n" "$cmd"
    exit 1
  fi
done

echo ""
echo "Cross-compile smoke test (aarch64 static/dynamic):"
TMP_C=$(mktemp /tmp/test_arm64_XXXXXX.c)
TMP_BIN=$(mktemp /tmp/test_arm64_XXXXXX.out)
cat << 'EOF' > "$TMP_C"
#include <stdio.h>
int main(void) { printf("aarch64 ok\n"); return 0; }
EOF
aarch64-linux-gnu-gcc "$TMP_C" -o "$TMP_BIN"
file "$TMP_BIN"
rm -f "$TMP_C" "$TMP_BIN"

echo ""
echo "=== All Cloud Environment Checks Passed ==="
