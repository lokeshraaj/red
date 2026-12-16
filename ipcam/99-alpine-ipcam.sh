#!/system/bin/sh
# Magisk late_start service.d auto-starter for Redmi 5A Alpine IP Camera Server
(
  # Wait for Android boot completion
  while [ "$(getprop sys.boot_completed)" != "1" ]; do
    sleep 2
  done

  # Wait up to 60s for /data/local/alpine and ipcam-ctl to be ready
  i=0
  while [ "$i" -lt 30 ]; do
    if [ -x /data/local/bin/ipcam-ctl ] && [ -x /data/local/alpine/usr/local/bin/mediamtx ]; then
      break
    fi
    i=$((i + 1))
    sleep 2
  done

  # Ensure Wi-Fi is enabled and wait up to 90s for wlan0 IPv4 lease
  svc wifi enable >/dev/null 2>&1 || true
  j=0
  while [ "$j" -lt 45 ]; do
    IP=$(ip -4 addr show wlan0 2>/dev/null | awk '/inet /{print $2}' | head -n1)
    [ -n "$IP" ] && break
    j=$((j + 1))
    sleep 2
  done

  mkdir -p /data/local/alpine/var/log/ipcam
  /data/local/bin/ipcam-ctl start >> /data/local/alpine/var/log/ipcam/boot.log 2>&1
) &
