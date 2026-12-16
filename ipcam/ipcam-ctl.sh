#!/system/bin/sh
# Redmi 5A (riva) IP Camera Server Controller + Watchdog Supervisor
set -u

ALPINE="/data/local/alpine"
CONF="$ALPINE/etc/ipcam/ipcam.conf"
RUN_DIR="/data/local/tmp/ipcam-run"
LOG_DIR="$ALPINE/var/log/ipcam"

load_conf() {
  CAMERA_ID=0
  RESOLUTION=1280x720
  FPS=24
  BITRATE=2000000
  IDR_INTERVAL=1
  HTTP_PORT=8081
  RTSP_PORT=8554
  WEBRTC_PORT=8889
  HLS_PORT=8888
  WATCHDOG_INTERVAL=5
  GOMEMLIMIT=64MiB
  if [ -f "$CONF" ]; then
    # shellcheck disable=SC1090
    . "$CONF"
  fi
}

ensure_alpine_mounts() {
  for mp in proc sys dev dev/pts sdcard; do
    mkdir -p "$ALPINE/$mp"
  done
  grep -q " $ALPINE/proc " /proc/mounts || mount -t proc proc "$ALPINE/proc"
  grep -q " $ALPINE/sys " /proc/mounts || mount -t sysfs sysfs "$ALPINE/sys"
  grep -q " $ALPINE/dev " /proc/mounts || mount --rbind /dev "$ALPINE/dev"
  grep -q " $ALPINE/dev/pts " /proc/mounts || mount -t devpts devpts "$ALPINE/dev/pts"
  if [ -d /sdcard ] && ! grep -q " $ALPINE/sdcard " /proc/mounts; then
    mount -o bind /sdcard "$ALPINE/sdcard" || true
  fi
}

run_in_alpine() {
  chroot "$ALPINE" /usr/bin/env -i \
    HOME=/root \
    PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    GOMEMLIMIT="$GOMEMLIMIT" \
    TERM=xterm-256color \
    /bin/sh -c "$1"
}

is_alive() {
  pid=$(cat "$RUN_DIR/$1.pid" 2>/dev/null || true)
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
}

kill_pidfile() {
  pid=$(cat "$RUN_DIR/$1.pid" 2>/dev/null || true)
  if [ -n "$pid" ]; then
    kill "$pid" 2>/dev/null || true
  fi
  rm -f "$RUN_DIR/$1.pid"
}

start_mediamtx() {
  setsid chroot "$ALPINE" /usr/bin/env -i \
    HOME=/root PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    GOMEMLIMIT="$GOMEMLIMIT" \
    /usr/local/bin/mediamtx /etc/ipcam/mediamtx.yml \
    </dev/null >>"$LOG_DIR/mediamtx.log" 2>&1 &
  echo $! >"$RUN_DIR/mediamtx.pid"
}

start_scrcpy() {
  CLASSPATH=/data/local/tmp/scrcpy-server \
  setsid app_process / com.genymobile.scrcpy.Server 5.1 \
    video_source=camera \
    camera_id="$CAMERA_ID" \
    camera_size="$RESOLUTION" \
    camera_fps="$FPS" \
    video_codec=h264 \
    video_encoder=OMX.qcom.video.encoder.avc \
    video_bit_rate="$BITRATE" \
    video_codec_options="i-frame-interval:int=$IDR_INTERVAL" \
    audio=false control=false tunnel_forward=true raw_stream=true cleanup=false log_level=info \
    </dev/null >>"$LOG_DIR/scrcpy-server.log" 2>&1 &
  echo $! >"$RUN_DIR/scrcpy.pid"
}

start_feeder() {
  setsid chroot "$ALPINE" /usr/bin/env -i \
    HOME=/root PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    /bin/sh -c "exec /usr/local/bin/scrcpy_h264_bridge --unix scrcpy --raw --retries 50 | /usr/bin/ffmpeg -hide_banner -loglevel warning -fflags +nobuffer+genpts -flags low_delay -use_wallclock_as_timestamps 1 -f h264 -r $FPS -i pipe:0 -c:v copy -f rtsp -rtsp_transport tcp rtsp://127.0.0.1:$RTSP_PORT/cam" \
    </dev/null >>"$LOG_DIR/feeder.log" 2>&1 &
  echo $! >"$RUN_DIR/feeder.pid"
}

start_http() {
  setsid chroot "$ALPINE" /usr/bin/env -i \
    HOME=/root PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    /usr/bin/python3 /usr/local/bin/ipcam_http_mjpeg.py \
    </dev/null >>"$LOG_DIR/http.log" 2>&1 &
  echo $! >"$RUN_DIR/http.pid"
}

tune_radio_and_power() {
  echo ipcam_wake > /sys/power/wake_lock 2>/dev/null || true
  run_in_alpine "iw dev wlan0 set power_save off 2>/dev/null || true"
}

release_power() {
  echo ipcam_wake > /sys/power/wake_unlock 2>/dev/null || true
}

trim_logs() {
  for lf in "$LOG_DIR"/*.log; do
    [ -f "$lf" ] || continue
    sz=$(wc -c < "$lf" 2>/dev/null || echo 0)
    if [ "$sz" -gt 1048576 ]; then
      tail -c 262144 "$lf" > "$lf.tmp" && mv "$lf.tmp" "$lf"
    fi
  done
}

stop_services() {
  mkdir -p "$RUN_DIR"
  for pf in watchdog http feeder scrcpy mediamtx; do
    kill_pidfile "$pf"
  done
  pkill -f "ipcam-ctl watchdog" 2>/dev/null || true
  pkill -f "ipcam_http_mjpeg.py" 2>/dev/null || true
  pkill -f "scrcpy_h264_bridge" 2>/dev/null || true
  pkill -f "rtsp://127.0.0.1:.*cam" 2>/dev/null || true
  pkill -f "mediamtx /etc/ipcam/mediamtx.yml" 2>/dev/null || true
  pkill -f "com.genymobile.scrcpy.Server" 2>/dev/null || true
  release_power
  sleep 1
}

watchdog_loop() {
  load_conf
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] Watchdog started (interval=${WATCHDOG_INTERVAL}s)" >>"$LOG_DIR/watchdog.log"
  while true; do
    sleep "$WATCHDOG_INTERVAL"
    load_conf
    trim_logs

    if ! is_alive mediamtx; then
      echo "[$(date '+%Y-%m-%d %H:%M:%S')] Recovering mediamtx..." >>"$LOG_DIR/watchdog.log"
      kill_pidfile feeder
      pkill -f "scrcpy_h264_bridge" 2>/dev/null || true
      start_mediamtx
      sleep 1
      start_feeder
    fi

    if ! is_alive scrcpy; then
      echo "[$(date '+%Y-%m-%d %H:%M:%S')] Recovering scrcpy-server + feeder..." >>"$LOG_DIR/watchdog.log"
      kill_pidfile feeder
      pkill -f "scrcpy_h264_bridge" 2>/dev/null || true
      start_scrcpy
      sleep 1
      start_feeder
    elif ! is_alive feeder; then
      echo "[$(date '+%Y-%m-%d %H:%M:%S')] Recovering feeder..." >>"$LOG_DIR/watchdog.log"
      pkill -f "scrcpy_h264_bridge" 2>/dev/null || true
      start_feeder
    fi

    if ! is_alive http; then
      echo "[$(date '+%Y-%m-%d %H:%M:%S')] Recovering http MJPEG server..." >>"$LOG_DIR/watchdog.log"
      start_http
    fi
  done
}

start_services() {
  load_conf
  ensure_alpine_mounts
  mkdir -p "$RUN_DIR" "$LOG_DIR"
  stop_services
  tune_radio_and_power

  start_mediamtx
  sleep 1
  start_scrcpy
  sleep 1
  start_feeder
  start_http

  setsid /system/bin/sh /data/local/bin/ipcam-ctl watchdog </dev/null >/dev/null 2>&1 &
  echo $! >"$RUN_DIR/watchdog.pid"

  sleep 2
  status_services
}

status_services() {
  load_conf
  echo "=== IP Camera Service Status ==="
  for name in mediamtx scrcpy feeder http watchdog; do
    if is_alive "$name"; then
      pid=$(cat "$RUN_DIR/$name.pid")
      echo "  [RUNNING] $name (pid=$pid)"
    else
      echo "  [STOPPED] $name"
    fi
  done
  IP=$(ip -4 addr show wlan0 2>/dev/null | awk '/inet /{print $2}' | cut -d/ -f1 | head -n1)
  if [ -n "$IP" ]; then
    echo "  Web/MJPEG : http://$IP:$HTTP_PORT/"
    echo "  RTSP      : rtsp://$IP:$RTSP_PORT/cam"
    echo "  WebRTC    : http://$IP:$WEBRTC_PORT/cam"
    echo "  HLS       : http://$IP:$HLS_PORT/cam"
  fi
}

case "${1:-status}" in
  start)    start_services ;;
  stop)     stop_services; echo "Stopped IP camera services." ;;
  restart)  start_services ;;
  status)   status_services ;;
  watchdog) watchdog_loop ;;
  *)        echo "Usage: $0 {start|stop|restart|status}" >&2; exit 2 ;;
esac
