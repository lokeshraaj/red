#!/system/bin/sh
# Redmi 5A (riva) IP Camera Server Controller (Host Android + Alpine Chroot)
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
  HTTP_PORT=8080
  RTSP_PORT=8554
  WEBRTC_PORT=8889
  HLS_PORT=8888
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
    TERM=xterm-256color \
    /bin/sh -c "$1"
}

stop_services() {
  mkdir -p "$RUN_DIR"
  for pf in http.pid feeder.pid mediamtx.pid scrcpy.pid; do
    if [ -f "$RUN_DIR/$pf" ]; then
      pid=$(cat "$RUN_DIR/$pf" 2>/dev/null || true)
      if [ -n "$pid" ]; then
        kill "$pid" 2>/dev/null || true
      fi
      rm -f "$RUN_DIR/$pf"
    fi
  done
  pkill -f "ipcam_http_mjpeg.py" 2>/dev/null || true
  pkill -f "scrcpy_h264_bridge" 2>/dev/null || true
  pkill -f "mediamtx /etc/ipcam/mediamtx.yml" 2>/dev/null || true
  pkill -f "com.genymobile.scrcpy.Server" 2>/dev/null || true
  sleep 1
}

start_services() {
  load_conf
  ensure_alpine_mounts
  mkdir -p "$RUN_DIR" "$LOG_DIR"
  stop_services

  # 1. Start MediaMTX inside Alpine
  run_in_alpine "exec /usr/local/bin/mediamtx /etc/ipcam/mediamtx.yml" \
    </dev/null >"$LOG_DIR/mediamtx.log" 2>&1 &
  echo $! >"$RUN_DIR/mediamtx.pid"
  sleep 1

  # 2. Start headless scrcpy-server Camera2 H.264 producer on Android host
  CLASSPATH=/data/local/tmp/scrcpy-server app_process / com.genymobile.scrcpy.Server 5.1 \
    video_source=camera \
    camera_id="$CAMERA_ID" \
    camera_size="$RESOLUTION" \
    camera_fps="$FPS" \
    video_codec=h264 \
    video_encoder=OMX.qcom.video.encoder.avc \
    video_bit_rate="$BITRATE" \
    video_codec_options="i-frame-interval:int=$IDR_INTERVAL" \
    audio=false control=false tunnel_forward=true raw_stream=true cleanup=false log_level=info \
    </dev/null >"$LOG_DIR/scrcpy-server.log" 2>&1 &
  echo $! >"$RUN_DIR/scrcpy.pid"
  sleep 1

  # 3. Start zero-copy H.264 bridge -> FFmpeg RTSP publisher inside Alpine
  run_in_alpine "/usr/local/bin/scrcpy_h264_bridge --unix scrcpy --raw --retries 50 | /usr/bin/ffmpeg -hide_banner -loglevel warning -fflags +genpts -use_wallclock_as_timestamps 1 -f h264 -r $FPS -i pipe:0 -c:v copy -f rtsp -rtsp_transport tcp rtsp://127.0.0.1:$RTSP_PORT/cam" \
    </dev/null >"$LOG_DIR/feeder.log" 2>&1 &
  echo $! >"$RUN_DIR/feeder.pid"

  # 4. Start on-demand HTTP MJPEG & web viewer inside Alpine
  run_in_alpine "exec /usr/bin/python3 /usr/local/bin/ipcam_http_mjpeg.py" \
    </dev/null >"$LOG_DIR/http.log" 2>&1 &
  echo $! >"$RUN_DIR/http.pid"

  sleep 2
  status_services
}

status_services() {
  load_conf
  echo "=== IP Camera Service Status ==="
  for name in mediamtx scrcpy feeder http; do
    pid=$(cat "$RUN_DIR/$name.pid" 2>/dev/null || true)
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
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
  start)   start_services ;;
  stop)    stop_services; echo "Stopped IP camera services." ;;
  restart) start_services ;;
  status)  status_services ;;
  *)       echo "Usage: $0 {start|stop|restart|status}" >&2; exit 2 ;;
esac
