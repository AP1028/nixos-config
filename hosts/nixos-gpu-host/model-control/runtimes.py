"""Runtime adapters for model-control.

A runtime adapter knows how to start, stop, probe and read logs for one
serving runtime.  The manager only talks to this small interface, so adding a
new runtime is a matter of implementing a subclass here and registering it in
RUNTIME_TYPES, then adding a matching entry to the `runtimes` config.
"""

from __future__ import annotations

import glob
import json
import os
import shlex
import signal
import subprocess
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

DEFAULT_PATH = "/run/wrappers/bin:/run/current-system/sw/bin:/usr/bin:/bin"


class RuntimeFailure(Exception):
    """A runtime operation failed; the message is shown to the operator."""


class CommandTimeout(RuntimeFailure):
    pass


class BackendAuthError(RuntimeFailure):
    pass


def _tail_file(path: str | Path, lines: int) -> str:
    path = Path(path)
    try:
        with path.open("rb") as handle:
            handle.seek(0, os.SEEK_END)
            size = handle.tell()
            chunk = min(size, max(65536, lines * 2048))
            handle.seek(size - chunk)
            data = handle.read().decode("utf-8", "replace")
    except OSError:
        return ""
    return "\n".join(data.splitlines()[-lines:])


def _tail_logs(pattern: str, lines: int) -> tuple[str, str]:
    paths = [Path(path) for path in glob.glob(pattern) if Path(path).is_file()]
    if not paths:
        return "", ""
    newest = max(paths, key=lambda path: path.stat().st_mtime)
    return str(newest), _tail_file(newest, lines)


def _http_health(url: str, timeout: float = 1.5) -> tuple[int | None, str]:
    request = urllib.request.Request(
        url,
        headers={"Accept": "application/json"},
        method="GET",
    )
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            return response.status, response.read(65536).decode("utf-8", "replace")
    except urllib.error.HTTPError as error:
        try:
            body = error.read(65536).decode("utf-8", "replace")
        except OSError:
            body = ""
        return error.code, body
    except Exception as error:  # noqa: BLE001 - any connection failure means "not healthy"
        return None, str(error)


def docker_container_status(container: str, timeout: float = 3.0) -> tuple[str | None, str]:
    """Return (docker state, error detail).  A missing container returns (None, '')."""
    try:
        result = subprocess.run(
            ["docker", "container", "inspect", "--format", "{{.State.Status}}", container],
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        return None, str(error)
    if result.returncode != 0:
        detail = (result.stderr or "").strip()
        if "no such object" in detail.lower() or "no such container" in detail.lower():
            return None, ""
        return None, detail or "docker inspect failed"
    return result.stdout.strip(), ""


def docker_container_info(container: str, timeout: float = 3.0) -> dict | None:
    """Return identity fields for a Docker container, or None on failure.

    Fields:
      state    .State.Status ("running", "created", "exited", ...)
      argv     Config.Entrypoint + Config.Cmd
      tokens   inner shell command tokens when Cmd is ["-c", "..."], else argv
      mounts   [{"source": ..., "destination": ...}, ...]
    """
    if not container:
        return None
    try:
        result = subprocess.run(
            ["docker", "container", "inspect", container],
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if result.returncode != 0:
        return None
    try:
        items = json.loads(result.stdout)
    except ValueError:
        return None
    if not isinstance(items, list) or not items or not isinstance(items[0], dict):
        return None
    item = items[0]
    cfg = item.get("Config") or {}
    state_obj = item.get("State") or {}
    entrypoint = [str(part) for part in (cfg.get("Entrypoint") or [])]
    cmd = [str(part) for part in (cfg.get("Cmd") or [])]
    argv = entrypoint + cmd
    tokens = list(argv)
    if cmd and cmd[0] == "-c" and len(cmd) > 1:
        try:
            tokens = shlex.split(cmd[1])
        except ValueError:
            tokens = list(argv)
    mounts = []
    for mount in item.get("Mounts") or []:
        if isinstance(mount, dict):
            mounts.append(
                {
                    "source": str(mount.get("Source") or ""),
                    "destination": str(mount.get("Destination") or ""),
                }
            )
    return {
        "state": str(state_obj.get("Status") or ""),
        "argv": argv,
        "tokens": tokens,
        "mounts": mounts,
    }


def run_logged(
    command: list[str],
    log_path: str | Path,
    timeout: float,
    env: dict[str, str] | None = None,
) -> None:
    """Run a lifecycle command, capturing output to a per-operation log file."""
    if not command:
        raise RuntimeFailure("runtime has no lifecycle command configured")
    log_path = Path(log_path)
    log_path.parent.mkdir(parents=True, exist_ok=True)
    full_env = os.environ.copy()
    full_env["PATH"] = DEFAULT_PATH
    if env:
        full_env.update({str(key): str(value) for key, value in env.items()})
    header = f"\n[{time.strftime('%Y-%m-%d %H:%M:%S')}] $ {shlex.join(command)}\n"
    try:
        with log_path.open("ab") as logfile:
            logfile.write(header.encode("utf-8"))
            logfile.flush()
            try:
                process = subprocess.Popen(
                    command,
                    stdin=subprocess.DEVNULL,
                    stdout=logfile,
                    stderr=subprocess.STDOUT,
                    env=full_env,
                    start_new_session=True,
                )
            except OSError as error:
                raise RuntimeFailure(f"could not start {command[0]}: {error}") from error
            try:
                returncode = process.wait(timeout=timeout)
            except subprocess.TimeoutExpired as error:
                try:
                    os.killpg(process.pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    try:
                        os.killpg(process.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    process.wait()
                raise CommandTimeout(
                    f"{command[0]} timed out after {timeout:g}s; log tail:\n"
                    f"{_tail_file(log_path, 40)}"
                ) from error
            if returncode != 0:
                raise RuntimeFailure(
                    f"{command[0]} exited with status {returncode}; log tail:\n"
                    f"{_tail_file(log_path, 40)}"
                )
    except RuntimeFailure:
        raise
    except OSError as error:
        raise RuntimeFailure(f"could not write log {log_path}: {error}") from error


class RuntimeAdapter:
    """Base class for serving runtimes.

    The contract is intentionally narrow:
      probe()                 -> dict(state, healthy, detail, ...)
      start(profile, ...)     -> block until the runtime reports ready
      stop(profile, ...)      -> block until the runtime is gone
      logs(profile, lines)    -> {source, log}
      auth_headers()          -> headers injected into proxied requests
    """

    kind = "generic"

    def __init__(self, kind: str, config: dict, full_config: dict, state_dir: Path):
        self.kind = kind
        self.config = config
        self.full_config = full_config
        self.state_dir = Path(state_dir)
        self.log_dir = self.state_dir / "logs"
        self.label = str(config.get("label") or kind)
        self.description = str(config.get("description") or "")
        self.start_command = [str(part) for part in config.get("start_command") or []]
        self.stop_command = [str(part) for part in config.get("stop_command") or []]
        self.health_url = str(config.get("health_url") or "")
        self.api_base = str(config.get("api_base") or "").rstrip("/")
        self.backend_key_file = config.get("backend_key_file")
        self.start_timeout = int(config.get("start_timeout_s", 3600))
        self.stop_timeout = int(config.get("stop_timeout_s", 240))

    def _profile_env(self, profile: dict | None) -> dict[str, str]:
        if not profile:
            return {}
        env = profile.get("env") or {}
        return {str(key): str(value) for key, value in env.items()}

    def _start_logs(self, lines: int) -> tuple[str, str]:
        return _tail_logs(str(self.log_dir / f"start-{self.kind}-*.log"), lines)

    def auth_headers(self) -> dict[str, str]:
        if not self.backend_key_file:
            return {}
        try:
            key = Path(str(self.backend_key_file)).read_text(encoding="utf-8").strip()
        except OSError as error:
            raise BackendAuthError(f"cannot read backend API key {self.backend_key_file}: {error}") from error
        if not key:
            raise BackendAuthError(f"backend API key file {self.backend_key_file} is empty")
        return {"Authorization": f"Bearer {key}"}

    def probe(self) -> dict:
        raise NotImplementedError

    @staticmethod
    def _container_identity(container_state: str | None, info: dict | None) -> dict:
        identity: dict = {"container_state": container_state}
        if info:
            identity["argv"] = info.get("argv") or []
            identity["tokens"] = info.get("tokens") or []
            identity["mounts"] = info.get("mounts") or []
        return identity

    def start(self, profile: dict, log_path: str | Path, timeout: int) -> None:
        raise NotImplementedError

    def stop(self, profile: dict | None, log_path: str | Path, timeout: int) -> None:
        raise NotImplementedError

    def logs(self, profile: dict | None, lines: int) -> dict:
        source, text = self._start_logs(lines)
        return {"source": source or "manager start log", "log": text}

    def _wait_ready(self, profile: dict | None, timeout: int, log_path: str | Path) -> None:
        deadline = time.monotonic() + max(1, timeout)
        while time.monotonic() < deadline:
            state = self.probe()
            if state.get("state") == "ready":
                return
            if state.get("state") == "failed":
                raise RuntimeFailure(
                    f"{self.label} failed to start: {state.get('detail', 'unknown error')}; "
                    f"log tail:\n{_tail_file(log_path, 40)}"
                )
            time.sleep(1.0)
        raise RuntimeFailure(
            f"timed out waiting {timeout}s for {self.label} to become ready; "
            f"log tail:\n{_tail_file(log_path, 40)}"
        )


class VllmRuntime(RuntimeAdapter):
    """vLLM launcher wrapper (run-vllm-qwen4 / stop-vllm-qwen4)."""

    kind = "vllm"

    def _container_state(self) -> tuple[str | None, str | None, dict | None]:
        state_file = Path(str(self.config.get("state_file") or "/var/lib/vllm/run-logs/start-manager.state"))
        try:
            text = state_file.read_text(encoding="utf-8", errors="replace")
        except OSError:
            return None, None, None
        pid_file = None
        for line in text.splitlines():
            if line.startswith("LAST_PID_FILE="):
                pid_file = line.split("=", 1)[1].strip().strip("'\"")
                break
        if not pid_file:
            return None, None, None
        try:
            container = Path(pid_file + ".container").read_text(encoding="utf-8").strip()
        except OSError:
            return None, None, None
        if not container:
            return None, None, None
        status, _detail = docker_container_status(container)
        info = docker_container_info(container) if status is not None else None
        return status, container, info

    def _identity(
        self,
        container_state: str | None,
        container: str | None,
        info: dict | None,
    ) -> dict:
        identity = self._container_identity(container_state, info)
        if container:
            identity["container"] = container
        state_file = Path(
            str(self.config.get("state_file") or "/var/lib/vllm/run-logs/start-manager.state")
        )
        launch_state: dict[str, str] = {}
        try:
            for line in state_file.read_text(encoding="utf-8", errors="replace").splitlines():
                if "=" in line:
                    key, value = line.split("=", 1)
                    launch_state[key.strip()] = value.strip().strip("'\"")
        except OSError:
            pass
        pid_file = launch_state.get("LAST_PID_FILE") or ""
        if pid_file and launch_state.get("SERVED_NAME"):
            identity["launch_state"] = {
                "SERVED_NAME": launch_state.get("SERVED_NAME", ""),
                "MODEL_DIR": launch_state.get("MODEL_DIR", ""),
            }
            try:
                launcher_pid = int(Path(pid_file).read_text(encoding="utf-8").strip())
                os.kill(launcher_pid, 0)
                identity["launcher_alive"] = True
            except (OSError, ValueError):
                identity["launcher_alive"] = False
        return identity

    def _model_ids(self) -> list[str]:
        parsed = urllib.parse.urlsplit(self.health_url)
        models_url = f"{parsed.scheme}://{parsed.netloc}/v1/models"
        status, body = _http_health(models_url, timeout=1.2)
        if status is None or not (200 <= status < 300):
            return []
        try:
            payload = json.loads(body)
        except ValueError:
            return []
        if not isinstance(payload, dict) or not isinstance(payload.get("data"), list):
            return []
        return [
            str(entry["id"])
            for entry in payload["data"]
            if isinstance(entry, dict) and entry.get("id")
        ]

    def probe(self) -> dict:
        status, _body = _http_health(self.health_url, timeout=1.2)
        container_state, container, info = self._container_state()
        identity = self._identity(container_state, container, info)
        if status is not None and 200 <= status < 300:
            model_ids = self._model_ids()
            if model_ids:
                identity["model_ids"] = model_ids
            return {
                "state": "ready",
                "healthy": True,
                "http_status": status,
                "detail": "health check passed",
                "identity": identity,
            }
        if container_state == "running":
            return {
                "state": "starting",
                "healthy": False,
                "container": container,
                "detail": "container is running; waiting for the health check",
                "identity": identity,
            }
        if container_state in ("exited", "dead"):
            return {
                "state": "failed",
                "healthy": False,
                "container": container,
                "detail": f"container state is {container_state}",
                "identity": identity,
            }
        return {
            "state": "stopped",
            "healthy": False,
            "detail": "not running",
            "identity": identity,
        }

    def start(self, profile: dict, log_path: str | Path, timeout: int) -> None:
        started = time.monotonic()
        run_logged(self.start_command, log_path, timeout=timeout, env=self._profile_env(profile))
        remaining = max(30, timeout - int(time.monotonic() - started))
        self._wait_ready(profile, min(remaining, 180), log_path)

    def stop(self, profile: dict | None, log_path: str | Path, timeout: int) -> None:
        run_logged(self.stop_command, log_path, timeout=timeout)
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            state = self.probe()
            if state.get("state") not in ("ready", "starting"):
                return
            time.sleep(0.5)
        raise RuntimeFailure(f"{self.label} is still running after the stop command")

    def logs(self, profile: dict | None, lines: int) -> dict:
        source, text = _tail_logs(str(self.config.get("log_glob") or "/var/lib/vllm/run-logs/vllm-*.log"), lines)
        if source:
            return {"source": source, "log": text}
        return super().logs(profile, lines)


class StrataRuntime(RuntimeAdapter):
    """Strata Docker runtime (run-strata-qwen38 / stop-strata-qwen38)."""

    kind = "strata"

    def _container_status(self) -> tuple[str | None, str]:
        container = self.config.get("container")
        if not container:
            return None, "no container configured"
        return docker_container_status(str(container))

    def probe(self) -> dict:
        container_state, detail = self._container_status()
        container = str(self.config.get("container") or "")
        info = docker_container_info(container) if container_state is not None else None
        identity = self._container_identity(container_state, info)
        if container_state is None:
            return {
                "state": "stopped",
                "healthy": False,
                "detail": detail or "no container",
                "identity": identity,
            }
        if container_state != "running":
            return {
                "state": "failed" if container_state in ("exited", "dead") else "starting",
                "healthy": False,
                "detail": f"container state is {container_state}",
                "identity": identity,
            }
        status, body = _http_health(self.health_url, timeout=1.5)
        if status is not None and 200 <= status < 300:
            try:
                payload = json.loads(body)
            except ValueError:
                payload = {}
            if payload.get("loaded") is True and payload.get("status") == "ok":
                return {
                    "state": "ready",
                    "healthy": True,
                    "detail": "health check passed",
                    "identity": identity,
                }
            return {
                "state": "starting",
                "healthy": False,
                "detail": "container is running; model is loading",
                "identity": identity,
            }
        if status is None:
            return {
                "state": "starting",
                "healthy": False,
                "detail": "container is running; waiting for the health endpoint",
                "identity": identity,
            }
        return {
            "state": "starting",
            "healthy": False,
            "detail": f"health endpoint returned HTTP {status}",
            "identity": identity,
        }

    def start(self, profile: dict, log_path: str | Path, timeout: int) -> None:
        started = time.monotonic()
        run_logged(self.start_command, log_path, timeout=min(max(timeout, 10), 120), env=self._profile_env(profile))
        remaining = max(10, timeout - int(time.monotonic() - started))
        self._wait_ready(profile, remaining, log_path)

    def stop(self, profile: dict | None, log_path: str | Path, timeout: int) -> None:
        run_logged(self.stop_command, log_path, timeout=timeout)
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            state, _detail = self._container_status()
            if state is None:
                return
            time.sleep(0.5)
        raise RuntimeFailure(f"container {self.config.get('container')} still exists after the stop command")

    def logs(self, profile: dict | None, lines: int) -> dict:
        container = self.config.get("container")
        if container:
            state, _detail = docker_container_status(str(container))
            if state is not None:
                try:
                    result = subprocess.run(
                        ["docker", "logs", "--tail", str(lines), str(container)],
                        capture_output=True,
                        text=True,
                        timeout=10,
                        check=False,
                    )
                    if result.returncode == 0:
                        return {
                            "source": f"docker logs {container}",
                            "log": result.stdout + result.stderr,
                        }
                except (OSError, subprocess.TimeoutExpired):
                    pass
        return super().logs(profile, lines)


class NinferRuntime(StrataRuntime):
    """NInfer Docker runtime (run-ninfer-qwen38 / stop-ninfer-qwen38).

    NInfer has no Strata-style /health JSON; /v1/models returning any 2xx means
    the model is loaded and the server is ready.  Container lifecycle and log
    handling match the Strata runtime.
    """

    kind = "ninfer"

    def probe(self) -> dict:
        container_state, detail = self._container_status()
        container = str(self.config.get("container") or "")
        info = docker_container_info(container) if container_state is not None else None
        identity = self._container_identity(container_state, info)
        if container_state is None:
            return {
                "state": "stopped",
                "healthy": False,
                "detail": detail or "no container",
                "identity": identity,
            }
        if container_state != "running":
            return {
                "state": "failed" if container_state in ("exited", "dead") else "starting",
                "healthy": False,
                "detail": f"container state is {container_state}",
                "identity": identity,
            }
        status, body = _http_health(self.health_url, timeout=1.5)
        if status is not None and 200 <= status < 300:
            # NInfer answers /v1/models with HTTP 200 + {"error": {"code":
            # "model_loading", ...}} while the artifact is still loading, so
            # a 2xx status alone is not enough; require a non-empty model list.
            try:
                payload = json.loads(body)
            except ValueError:
                payload = None
            if (
                isinstance(payload, dict)
                and "error" not in payload
                and isinstance(payload.get("data"), list)
                and len(payload["data"]) > 0
            ):
                model_ids = [
                    str(entry["id"])
                    for entry in payload["data"]
                    if isinstance(entry, dict) and entry.get("id")
                ]
                if model_ids:
                    identity["model_ids"] = model_ids
                return {
                    "state": "ready",
                    "healthy": True,
                    "http_status": status,
                    "detail": "health check passed",
                    "identity": identity,
                }
            return {
                "state": "starting",
                "healthy": False,
                "detail": "container is running; model is loading",
                "identity": identity,
            }
        if status is None:
            return {
                "state": "starting",
                "healthy": False,
                "detail": "container is running; waiting for the model API",
                "identity": identity,
            }
        return {
            "state": "starting",
            "healthy": False,
            "detail": f"health endpoint returned HTTP {status}",
            "identity": identity,
        }


class LlamaRuntime(RuntimeAdapter):
    """llama.cpp server runtime (run-llama-server / stop-llama-server)."""

    kind = "llama"

    def __init__(self, kind: str, config: dict, full_config: dict, state_dir: Path):
        super().__init__(kind, config, full_config, state_dir)
        self.pid_file = Path(str(config.get("pid_file") or "/var/lib/llama-cpp/llama-server.pid"))

    def _pid(self) -> int | None:
        try:
            pid = int(self.pid_file.read_text(encoding="utf-8").strip())
        except (OSError, ValueError):
            return None
        if pid <= 0:
            return None
        try:
            os.kill(pid, 0)
        except OSError:
            return None
        try:
            cmdline = Path(f"/proc/{pid}/cmdline").read_bytes().decode("utf-8", "replace")
        except OSError:
            return None
        if "llama-server" not in cmdline:
            return None
        return pid

    def probe(self) -> dict:
        pid = self._pid()
        if pid is None:
            return {
                "state": "stopped",
                "healthy": False,
                "detail": "no llama-server process",
                "identity": {"pid": None, "argv": [], "tokens": []},
            }
        try:
            raw = Path(f"/proc/{pid}/cmdline").read_bytes().decode("utf-8", "replace")
            argv = [part for part in raw.split("\0") if part]
        except OSError:
            argv = []
        identity = {"pid": pid, "argv": argv, "tokens": argv}
        status, body = _http_health(self.health_url, timeout=1.5)
        if status is not None and 200 <= status < 300:
            return {
                "state": "ready",
                "healthy": True,
                "http_status": status,
                "detail": f"llama-server pid {pid} health check passed",
                "identity": identity,
            }
        if status is None:
            return {
                "state": "starting",
                "healthy": False,
                "detail": f"llama-server pid {pid} is running; waiting for the health endpoint",
                "identity": identity,
            }
        return {
            "state": "starting",
            "healthy": False,
            "detail": f"llama-server pid {pid} health endpoint returned HTTP {status}",
            "identity": identity,
        }

    def start(self, profile: dict, log_path: str | Path, timeout: int) -> None:
        started = time.monotonic()
        run_logged(self.start_command, log_path, timeout=min(max(timeout, 10), 120), env=self._profile_env(profile))
        remaining = max(30, timeout - int(time.monotonic() - started))
        self._wait_ready(profile, remaining, log_path)

    def stop(self, profile: dict | None, log_path: str | Path, timeout: int) -> None:
        run_logged(self.stop_command, log_path, timeout=timeout)
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            if self._pid() is None:
                return
            time.sleep(0.5)
        raise RuntimeFailure(f"{self.label} is still running after the stop command")

    def logs(self, profile: dict | None, lines: int) -> dict:
        source = str(self.config.get("log_path") or "")
        if source:
            text = _tail_file(source, lines)
            if text:
                return {"source": source, "log": text}
        return super().logs(profile, lines)


RUNTIME_TYPES: dict[str, type[RuntimeAdapter]] = {
    "vllm": VllmRuntime,
    "strata": StrataRuntime,
    "ninfer": NinferRuntime,
    "llama": LlamaRuntime,
}


def build_runtime(kind: str, config: dict, full_config: dict, state_dir: Path) -> RuntimeAdapter:
    runtime_class = RUNTIME_TYPES.get(str(config.get("kind") or kind))
    if runtime_class is None:
        raise ValueError(f"unknown runtime kind {config.get('kind')!r} for runtime {kind!r}")
    return runtime_class(kind, config, full_config, state_dir)
