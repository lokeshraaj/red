#!/usr/bin/env python3
"""
Lightweight HTTP MJPEG + Snapshot + Web Dashboard for Redmi 5A IP Camera.
Zero transcoding when idle: spawns ffmpeg only while an HTTP /mjpeg or
/snapshot.jpg request is active.
"""
import html
import http.server
import json
import os
import signal
import socket
import socketserver
import subprocess
import sys

CONF_PATH = os.environ.get("IPCAM_CONF", "/etc/ipcam/ipcam.conf")


def load_conf(path):
    cfg = {
        "CAMERA_ID": "0",
        "RESOLUTION": "1280x720",
        "FPS": "24",
        "BITRATE": "2000000",
        "MJPEG_FPS": "12",
        "MJPEG_WIDTH": "854",
        "HTTP_PORT": "8080",
        "RTSP_PORT": "8554",
        "WEBRTC_PORT": "8889",
        "HLS_PORT": "8888",
    }
    if os.path.exists(path):
        with open(path, "r", encoding="utf-8") as f:
            for line in f:
                line = line.split("#", 1)[0].strip()
                if "=" in line:
                    k, v = line.split("=", 1)
                    cfg[k.strip()] = v.strip()
    return cfg


CFG = load_conf(CONF_PATH)
RTSP_LOCAL = f"rtsp://127.0.0.1:{CFG['RTSP_PORT']}/cam"


class ThreadingHTTPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


class CameraHTTPHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        sys.stderr.write(f"[http] {self.address_string()} - {fmt % args}\n")

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        if path == "/" or path == "/index.html":
            self._serve_index()
        elif path in ("/mjpeg", "/stream.mjpg", "/video"):
            self._serve_mjpeg()
        elif path == "/snapshot.jpg":
            self._serve_snapshot()
        elif path == "/health":
            self._serve_health()
        else:
            self.send_error(404, "Not Found")

    def _serve_index(self):
        host_hdr = self.headers.get("Host", f"127.0.0.1:{CFG['HTTP_PORT']}")
        host_only = host_hdr.split(":")[0]
        cam_label = "Rear 13MP" if CFG["CAMERA_ID"] == "0" else "Front 5MP"
        body = f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Redmi 5A Alpine IP Camera</title>
<style>
  body {{ font-family: system-ui, sans-serif; background: #111; color: #eee; margin: 0; padding: 16px; }}
  .wrap {{ max-width: 960px; margin: 0 auto; }}
  h1 {{ font-size: 1.25rem; margin: 0 0 8px; }}
  .meta {{ color: #aaa; font-size: 0.9rem; margin-bottom: 12px; }}
  img {{ width: 100%; max-height: 75vh; object-fit: contain; background: #000; border-radius: 8px; }}
  .links {{ margin-top: 12px; display: flex; flex-wrap: wrap; gap: 10px; font-size: 0.9rem; }}
  code, a {{ background: #222; color: #8be9fd; padding: 6px 10px; border-radius: 6px; text-decoration: none; }}
</style>
</head>
<body>
<div class="wrap">
  <h1>Redmi 5A ({html.escape(cam_label)}) — Alpine Linux IP Camera</h1>
  <div class="meta">H.264 HW Source: {html.escape(CFG['RESOLUTION'])} @ {html.escape(CFG['FPS'])} fps | MJPEG View: {html.escape(CFG['MJPEG_WIDTH'])}w @ {html.escape(CFG['MJPEG_FPS'])} fps</div>
  <img src="/mjpeg" alt="Live MJPEG Stream">
  <div class="links">
    <a href="/mjpeg">MJPEG Stream</a>
    <a href="/snapshot.jpg">Snapshot JPEG</a>
    <a href="http://{html.escape(host_only)}:{html.escape(CFG['WEBRTC_PORT'])}/cam" target="_blank">WebRTC Low-Latency</a>
    <a href="http://{html.escape(host_only)}:{html.escape(CFG['HLS_PORT'])}/cam" target="_blank">HLS Player</a>
    <code>rtsp://{html.escape(host_only)}:{html.escape(CFG['RTSP_PORT'])}/cam</code>
  </div>
</div>
</body>
</html>""".encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _serve_health(self):
        payload = json.dumps({
            "status": "ok",
            "camera_id": CFG["CAMERA_ID"],
            "resolution": CFG["RESOLUTION"],
            "fps": int(CFG["FPS"]),
            "rtsp_port": int(CFG["RTSP_PORT"]),
            "http_port": int(CFG["HTTP_PORT"]),
            "webrtc_port": int(CFG["WEBRTC_PORT"]),
            "hls_port": int(CFG["HLS_PORT"]),
        }).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def _serve_snapshot(self):
        cmd = [
            "ffmpeg", "-hide_banner", "-loglevel", "error",
            "-rtsp_transport", "tcp", "-i", RTSP_LOCAL,
            "-frames:v", "1", "-q:v", "4", "-f", "image2pipe", "-vcodec", "mjpeg", "pipe:1",
        ]
        res = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=10)
        if res.returncode != 0 or not res.stdout:
            self.send_error(503, f"Snapshot unavailable: {res.stderr.decode('utf-8', 'ignore')}")
            return
        self.send_response(200)
        self.send_header("Content-Type", "image/jpeg")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(res.stdout)))
        self.end_headers()
        self.wfile.write(res.stdout)

    def _serve_mjpeg(self):
        boundary = "ipcam"
        cmd = [
            "ffmpeg", "-hide_banner", "-loglevel", "error",
            "-fflags", "nobuffer", "-flags", "low_delay",
            "-rtsp_transport", "tcp", "-i", RTSP_LOCAL,
            "-vf", f"fps={CFG['MJPEG_FPS']},scale={CFG['MJPEG_WIDTH']}:-2",
            "-q:v", "6",
            "-f", "mpjpeg", "-boundary_tag", boundary, "pipe:1",
        ]
        proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.send_response(200)
        self.send_header("Cache-Control", "no-store, no-cache, must-revalidate, max-age=0")
        self.send_header("Pragma", "no-cache")
        self.send_header("Content-Type", f"multipart/x-mixed-replace; boundary={boundary}")
        self.end_headers()
        try:
            while True:
                chunk = proc.stdout.read(8192)
                if not chunk:
                    break
                self.wfile.write(chunk)
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    proc.kill()


def main():
    port = int(CFG["HTTP_PORT"])
    srv = ThreadingHTTPServer(("0.0.0.0", port), CameraHTTPHandler)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    sys.stderr.write(f"HTTP MJPEG/Web server listening on 0.0.0.0:{port}\n")
    srv.serve_forever()


if __name__ == "__main__":
    main()
