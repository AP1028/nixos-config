#!/usr/bin/env python3
"""Universal model control service for nixos-gpu-host.

Two loopback-only HTTP listeners are started:

  * control listener (default 127.0.0.1:8501)
      web UI, management API, health, CA certificate
  * unified API proxy listener (default 127.0.0.1:8502)
      /v1/models lists all configured profile model names; other requests are
      routed to the currently active runtime, JSON request bodies must name
      the active profile's served name (otherwise HTTP 400), and backend
      credentials are injected per runtime.

The public TLS listeners (ports 8000 and 8001) are terminated by nginx in
default.nix.  nixos-webapp-vm proxies them as /private/model-control/ and
/api/v1/ respectively.
"""

from __future__ import annotations

import http.client
import http.server
import json
import logging
import os
import signal
import sys
import threading
import time
import traceback
import urllib.parse
from pathlib import Path

from manager import Manager
from runtimes import DEFAULT_PATH

APP_DIR = Path(__file__).resolve().parent
WEB_DIR = APP_DIR / "web"
HOP_BY_HOP = {
    "connection",
    "keep-alive",
    "proxy-authenticate",
    "proxy-authorization",
    "te",
    "trailer",
    "transfer-encoding",
    "upgrade",
}
STATIC_FILES = {
    "/": ("index.html", "text/html; charset=utf-8"),
    "/index.html": ("index.html", "text/html; charset=utf-8"),
    "/style.css": ("style.css", "text/css; charset=utf-8"),
    "/app.js": ("app.js", "application/javascript; charset=utf-8"),
    "/favicon.svg": ("favicon.svg", "image/svg+xml"),
}

logger = logging.getLogger("model_control")


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True


class ControlHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"
    server_version = "ModelControl/1.0"
    manager: Manager
    web_dir: Path
    ca_cert_path: str | None = None

    def log_message(self, fmt: str, *args) -> None:
        logger.info("control %s %s", self.address_string(), fmt % args)

    def _send_bytes(
        self,
        status: int,
        body: bytes,
        content_type: str,
        extra_headers: dict[str, str] | None = None,
    ) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        for key, value in (extra_headers or {}).items():
            self.send_header(key, value)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def _send_json(self, status: int, payload: dict) -> None:
        body = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        self._send_bytes(status, body, "application/json; charset=utf-8")

    def _send_error(self, status: int, message: str, error_type: str = "error") -> None:
        self._send_json(status, {"ok": False, "error": message, "type": error_type})

    def _read_json_body(self) -> dict:
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            length = 0
        if length <= 0:
            return {}
        raw = self.rfile.read(length)
        if not raw:
            return {}
        data = json.loads(raw.decode("utf-8"))
        if not isinstance(data, dict):
            raise ValueError("JSON body must be an object")
        return data

    def do_GET(self) -> None:  # noqa: N802
        split = urllib.parse.urlsplit(self.path)
        path = split.path
        try:
            if path == "/health":
                self._send_json(200, {"status": "ok", "service": "model-control", "time": int(time.time())})
                return
            if path == "/api/status":
                self._send_json(200, self.manager.get_status())
                return
            if path == "/api/models":
                self._send_json(200, self.manager.get_models())
                return
            if path == "/api/logs":
                query = urllib.parse.parse_qs(split.query)
                profile = query.get("profile", [None])[0]
                lines = query.get("lines", ["200"])[0]
                code, payload = self.manager.get_logs(profile, lines)
                self._send_json(code, payload)
                return
            if path == "/ca.crt" and self.ca_cert_path:
                try:
                    body = Path(self.ca_cert_path).read_bytes()
                    self._send_bytes(200, body, "application/x-x509-ca-cert")
                except OSError as error:
                    self._send_error(404, f"CA certificate unavailable: {error}")
                return
            entry = STATIC_FILES.get(path)
            if entry is not None:
                filename, content_type = entry
                try:
                    body = (self.web_dir / filename).read_bytes()
                except OSError:
                    self._send_error(404, "asset not found")
                    return
                self._send_bytes(200, body, content_type)
                return
            self._send_error(404, "not found")
        except Exception as error:  # noqa: BLE001
            logger.exception("control GET failed")
            self._send_error(500, f"internal error: {error}")

    do_HEAD = do_GET

    def do_POST(self) -> None:  # noqa: N802
        split = urllib.parse.urlsplit(self.path)
        path = split.path
        try:
            if path not in ("/api/start", "/api/switch", "/api/stop"):
                self._send_error(404, "not found")
                return
            try:
                data = self._read_json_body()
            except (ValueError, UnicodeDecodeError) as error:
                self._send_error(400, f"invalid JSON body: {error}")
                return
            action = path.rsplit("/", 1)[-1]
            profile_id = data.get("profile") or data.get("model") or data.get("id")
            code, payload = self.manager.request_operation(action, profile_id)
            self._send_json(code, payload)
        except Exception as error:  # noqa: BLE001
            logger.exception("control POST failed")
            self._send_error(500, f"internal error: {error}")

    def do_OPTIONS(self) -> None:  # noqa: N802
        self.send_response(204)
        self.send_header("Allow", "GET, POST, HEAD, OPTIONS")
        self.send_header("Content-Length", "0")
        self.end_headers()


class ProxyHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"
    server_version = "ModelControlProxy/1.0"
    manager: Manager
    proxy_timeout: float = 1800.0

    def log_message(self, fmt: str, *args) -> None:
        logger.info("proxy %s %s", self.address_string(), fmt % args)

    def _cors_headers(self) -> None:
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header(
            "Access-Control-Allow-Headers",
            "Authorization, Content-Type, X-API-Key, Accept, User-Agent",
        )
        self.send_header("Access-Control-Allow-Methods", "GET, POST, PUT, PATCH, DELETE, HEAD, OPTIONS")

    def _send_json(self, status: int, payload: dict) -> None:
        body = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self._cors_headers()
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def _send_proxy_error(self, status: int, payload: dict) -> None:
        self._send_json(status, payload)

    def do_OPTIONS(self) -> None:  # noqa: N802
        self.send_response(204)
        self._cors_headers()
        self.send_header("Content-Length", "0")
        self.end_headers()

    def _read_body(self) -> bytes | None:
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            length = 0
        if length > 0:
            return self.rfile.read(length)
        if self.command in ("POST", "PUT", "PATCH"):
            return b""
        return None

    def _validate_model(self, body: bytes | None, profile: dict) -> tuple[int, dict] | None:
        """Require the top-level model, when present, to name the active profile."""
        if body is None or self.command not in ("POST", "PUT", "PATCH"):
            return None
        content_type = (self.headers.get("Content-Type") or "").lower()
        path = urllib.parse.urlsplit(self.path).path
        if not body or ("json" not in content_type and not path.startswith("/v1/")):
            return None
        try:
            data = json.loads(body)
        except (ValueError, UnicodeDecodeError):
            return None
        if not isinstance(data, dict) or "model" not in data:
            return None
        requested = data.get("model")
        if not isinstance(requested, str) or not requested:
            return 400, {
                "error": {
                    "message": "The request's model field must be a non-empty string.",
                    "type": "invalid_request_error",
                    "param": "model",
                    "code": "invalid_model",
                }
            }
        active_name = profile["served_name"]
        if requested != active_name:
            return 400, {
                "error": {
                    "message": (
                        f"Model '{requested}' is not the currently served model. "
                        f"The active model is '{active_name}'."
                    ),
                    "type": "invalid_request_error",
                    "param": "model",
                    "code": "model_not_running",
                }
            }
        return None

    def _rewrite_backend_model(self, body: bytes | None, profile: dict) -> bytes | None:
        """Map the public served_name to the model name a backend expects."""
        backend_name = profile.get("backend_model")
        if not backend_name or body is None:
            return body
        content_type = (self.headers.get("Content-Type") or "").lower()
        path = urllib.parse.urlsplit(self.path).path
        if not body or ("json" not in content_type and not path.startswith("/v1/")):
            return body
        try:
            data = json.loads(body)
        except (ValueError, UnicodeDecodeError):
            return body
        if not isinstance(data, dict) or data.get("model") != profile.get("served_name"):
            return body
        data["model"] = str(backend_name)
        return json.dumps(data, ensure_ascii=False, separators=(",", ":")).encode("utf-8")

    def _proxy(self) -> None:
        split = urllib.parse.urlsplit(self.path)
        path = split.path
        if path == "/health" and self.command in ("GET", "HEAD"):
            code, payload = self.manager.api_health()
            self._send_json(code, payload)
            return
        if path in ("/v1/models", "/v1/models/") and self.command in ("GET", "HEAD"):
            self._send_json(200, self.manager.get_api_models())
            return

        target, status, error = self.manager.api_target()
        if target is None:
            self._send_proxy_error(status, error or {"error": {"message": "no model available"}})
            return

        profile = target["profile"]
        runtime = target["runtime"]
        api_base = urllib.parse.urlsplit(runtime.api_base)
        body = self._read_body()
        model_error = self._validate_model(body, profile)
        if model_error is not None:
            code, payload = model_error
            self._send_proxy_error(code, payload)
            return
        body = self._rewrite_backend_model(body, profile)

        forward_headers: dict[str, str] = {}
        for key, value in self.headers.items():
            lowered = key.lower()
            if lowered in HOP_BY_HOP:
                continue
            if lowered in ("authorization", "x-api-key", "host", "content-length", "expect"):
                continue
            forward_headers[key] = value
        forward_headers["Host"] = api_base.netloc
        for key, value in target["auth_headers"].items():
            forward_headers[key] = value
        if body is not None:
            forward_headers["Content-Length"] = str(len(body))

        connection = None
        try:
            if api_base.scheme == "https":
                connection = http.client.HTTPSConnection(
                    api_base.hostname, api_base.port or 443, timeout=self.proxy_timeout
                )
            else:
                connection = http.client.HTTPConnection(
                    api_base.hostname, api_base.port or 80, timeout=self.proxy_timeout
                )
            connection.request(self.command, self.path, body=body, headers=forward_headers)
            response = connection.getresponse()
        except Exception as error:  # noqa: BLE001
            logger.warning("proxy to %s failed: %s", runtime.kind, error)
            if connection is not None:
                try:
                    connection.close()
                except OSError:
                    pass
            self._send_proxy_error(
                503,
                {
                    "error": {
                        "message": "The active model backend is not responding.",
                        "type": "backend_down",
                        "code": "backend_down",
                        "detail": str(error),
                    }
                },
            )
            return

        try:
            self.send_response(response.status, response.reason)
            for key, value in response.getheaders():
                lowered = key.lower()
                if lowered in HOP_BY_HOP or lowered in ("content-length", "connection"):
                    continue
                self.send_header(key, value)
            self._cors_headers()
            self.send_header("Connection", "close")
            self.end_headers()
            self.close_connection = True
            if self.command != "HEAD":
                while True:
                    chunk = response.read(65536)
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass
        finally:
            try:
                connection.close()
            except OSError:
                pass
            try:
                self.wfile.flush()
            except OSError:
                pass

    do_GET = _proxy
    do_POST = _proxy
    do_PUT = _proxy
    do_PATCH = _proxy
    do_DELETE = _proxy
    do_HEAD = _proxy


def main() -> None:
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
    )
    os.environ["PATH"] = DEFAULT_PATH + ":" + os.environ.get("PATH", "")
    config_path = Path(sys.argv[1]) if len(sys.argv) > 1 else APP_DIR / "config.json"
    config = json.loads(config_path.read_text(encoding="utf-8"))
    state_dir = Path(os.environ.get("MODEL_CONTROL_STATE_DIR", config.get("state_dir", "/var/lib/model-control")))
    manager = Manager(config, state_dir)

    ControlHandler.manager = manager
    ControlHandler.web_dir = WEB_DIR
    ControlHandler.ca_cert_path = config.get("ca_cert_path")
    ProxyHandler.manager = manager
    ProxyHandler.proxy_timeout = float(config.get("proxy_timeout_s", 1800))

    control_server = Server(
        (str(config.get("control_host", "127.0.0.1")), int(config.get("control_port", 8501))),
        ControlHandler,
    )
    proxy_server = Server(
        (str(config.get("api_host", "127.0.0.1")), int(config.get("api_port", 8502))),
        ProxyHandler,
    )

    stop_event = threading.Event()

    def handle_signal(_signum, _frame) -> None:
        stop_event.set()

    signal.signal(signal.SIGTERM, handle_signal)
    signal.signal(signal.SIGINT, handle_signal)

    for server, name in ((control_server, "control"), (proxy_server, "api")):
        threading.Thread(target=server.serve_forever, name=f"http-{name}", daemon=True).start()

    manager.start_background()
    logger.info(
        "model-control listening: control=http://%s:%s api=http://%s:%s state=%s",
        config.get("control_host", "127.0.0.1"),
        config.get("control_port", 8501),
        config.get("api_host", "127.0.0.1"),
        config.get("api_port", 8502),
        state_dir,
    )
    try:
        while not stop_event.wait(3600):
            pass
    finally:
        logger.info("model-control stopping")
        for server in (control_server, proxy_server):
            try:
                server.shutdown()
                server.server_close()
            except OSError:
                pass


if __name__ == "__main__":
    try:
        main()
    except Exception:  # noqa: BLE001
        traceback.print_exc()
        sys.exit(1)
