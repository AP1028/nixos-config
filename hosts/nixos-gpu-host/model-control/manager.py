"""Orchestration and status for model-control.

The manager keeps a registry of profiles, probes registered runtime adapters,
serialises start/stop/switch operations, and exposes the data the web UI and
management API need.
"""

from __future__ import annotations

import csv
import json
import logging
import os
import subprocess
import threading
import time
import uuid
from pathlib import Path

from runtimes import DEFAULT_PATH, RuntimeFailure, build_runtime

logger = logging.getLogger("model_control.manager")


def _now() -> int:
    return int(time.time())


# Defaults from the launcher wrappers in nixos-config. Used only when a
# profile's `env` leaves the variable unset (or `default_env` overrides it).
STRATA_DEFAULTS = {
    "STRATA_DATA_DIR": "/home/tianyixia/.model/strata/data",
    "STRATA_CONFIG_REL": "install/strata-nvfp4-nvfp4.json",
}
NINFER_DEFAULTS = {
    "NINFER_ARTIFACT": "qwen38-flash-next-nvfp4.ninfer",
    "NINFER_MODEL_ID": "qwen3.8-flash-next-nvfp4",
    "NINFER_VISION": "",
}
LLAMA_DEFAULTS = {
    "PORT": "9002",
}


def _arg_value(tokens: list[str], flag: str) -> str | None:
    for index, token in enumerate(tokens):
        if token == flag and index + 1 < len(tokens):
            return tokens[index + 1]
        if token.startswith(flag + "="):
            return token.split("=", 1)[1]
    return None


def _combine_checks(checks: list[bool | None]) -> bool | None:
    present = [value for value in checks if value is not None]
    if not present:
        return None
    if any(value is False for value in present):
        return False
    return True


def _read_host_memory() -> dict:
    values: dict[str, int] = {}
    try:
        with open("/proc/meminfo", encoding="utf-8") as handle:
            for line in handle:
                parts = line.split()
                if len(parts) >= 2 and parts[0].endswith(":"):
                    try:
                        values[parts[0][:-1]] = int(parts[1]) * 1024
                    except ValueError:
                        pass
    except OSError:
        pass
    total = values.get("MemTotal", 0)
    available = values.get("MemAvailable", values.get("MemFree", 0))
    return {
        "total": total,
        "available": available,
        "used": max(0, total - available),
        "buffers": values.get("Buffers", 0),
        "cached": values.get("Cached", 0),
        "swap_total": values.get("SwapTotal", 0),
        "swap_free": values.get("SwapFree", 0),
    }


def get_gpu_status() -> tuple[list[dict], str | None]:
    env = os.environ.copy()
    env["PATH"] = DEFAULT_PATH + ":" + env.get("PATH", "")
    try:
        result = subprocess.run(
            [
                "nvidia-smi",
                "--query-gpu=index,name,memory.used,memory.total,utilization.gpu",
                "--format=csv,noheader,nounits",
            ],
            capture_output=True,
            text=True,
            timeout=5,
            env=env,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        return [], str(error)
    if result.returncode != 0:
        return [], (result.stderr or result.stdout or "nvidia-smi failed").strip()
    gpus = []
    for row in csv.reader(result.stdout.splitlines(), skipinitialspace=True):
        if len(row) < 5:
            continue
        try:
            gpus.append(
                {
                    "index": int(row[0].strip()),
                    "name": row[1].strip(),
                    "used_mib": int(float(row[2].strip())),
                    "total_mib": int(float(row[3].strip())),
                    "util_pct": int(float(row[4].strip())),
                }
            )
        except ValueError:
            continue
    return gpus, None


class Manager:
    def __init__(self, config: dict, state_dir: Path):
        self.config = config
        self.state_dir = Path(state_dir)
        self.state_dir.mkdir(parents=True, exist_ok=True)
        self.log_dir = self.state_dir / "logs"
        self.log_dir.mkdir(parents=True, exist_ok=True)
        self.state_path = self.state_dir / "state.json"

        raw_profiles = config.get("profiles") or []
        if not raw_profiles:
            raise ValueError("config has no profiles")
        self.profiles: dict[str, dict] = {}
        self.profile_order: list[str] = []
        for profile in raw_profiles:
            profile_id = str(profile.get("id") or "")
            if not profile_id:
                raise ValueError("profile without an id")
            if profile_id in self.profiles:
                raise ValueError(f"duplicate profile id {profile_id!r}")
            if not profile.get("runtime"):
                raise ValueError(f"profile {profile_id!r} has no runtime")
            if not profile.get("served_name"):
                raise ValueError(f"profile {profile_id!r} has no served_name")
            self.profiles[profile_id] = dict(profile)
            self.profile_order.append(profile_id)

        self.runtimes = {}
        for runtime_kind, runtime_config in (config.get("runtimes") or {}).items():
            self.runtimes[str(runtime_kind)] = build_runtime(
                str(runtime_kind), runtime_config, config, self.state_dir
            )
        for profile_id in self.profile_order:
            runtime_kind = self.profiles[profile_id]["runtime"]
            if runtime_kind not in self.runtimes:
                raise ValueError(
                    f"profile {profile_id!r} refers to unknown runtime {runtime_kind!r}"
                )
        for runtime_kind in self.runtimes:
            if not any(p["runtime"] == runtime_kind for p in self.profiles.values()):
                logger.warning("runtime %s has no profile using it", runtime_kind)

        self.default_profile = str(config.get("default_profile") or self.profile_order[0])
        if self.default_profile not in self.profiles:
            logger.warning("default_profile %s not found; using %s", self.default_profile, self.profile_order[0])
            self.default_profile = self.profile_order[0]

        self.lock = threading.RLock()
        self.operation: dict | None = None
        self.operation_seq = 0
        self.log_seq = 0
        self.last_result: dict | None = None
        self.last_error: dict | None = None
        self.probes: dict[str, dict] = {}
        self.ready_since: dict[str, float] = {}
        self.probes_at = 0.0
        self.started_at = time.time()

        saved = self._load_state()
        desired = saved.get("desired_profile")
        self.desired_profile = desired if desired in self.profiles else self.default_profile
        self.manual_stop = bool(saved.get("manual_stop", False))
        last_profile = saved.get("last_profile")
        self.last_profile = last_profile if last_profile in self.profiles else None

        self.monitor_thread: threading.Thread | None = None
        self.bootstrap_thread: threading.Thread | None = None

    # ------------------------------------------------------------- state

    def _load_state(self) -> dict:
        try:
            data = json.loads(self.state_path.read_text(encoding="utf-8"))
            return data if isinstance(data, dict) else {}
        except (OSError, ValueError):
            return {}

    def _save_state_locked(self) -> None:
        data = {
            "desired_profile": self.desired_profile,
            "last_profile": self.last_profile,
            "manual_stop": bool(self.manual_stop),
            "updated_at": _now(),
        }
        tmp = self.state_path.with_suffix(".tmp")
        try:
            tmp.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
            os.replace(tmp, self.state_path)
        except OSError as error:
            logger.error("could not save state %s: %s", self.state_path, error)

    # ------------------------------------------------------------ probes

    def _refresh_probes_locked(self) -> None:
        probes: dict[str, dict] = {}
        for runtime_kind, runtime in self.runtimes.items():
            try:
                state = runtime.probe()
            except Exception as error:  # noqa: BLE001 - a broken probe must not kill the loop
                logger.exception("probe for %s failed", runtime_kind)
                state = {"state": "unknown", "healthy": False, "detail": str(error)}
            state = dict(state)
            state["kind"] = runtime_kind
            state["label"] = runtime.label
            probes[runtime_kind] = state
            if state.get("state") == "ready":
                self.ready_since.setdefault(runtime_kind, time.time())
            else:
                self.ready_since.pop(runtime_kind, None)
        self.probes = probes
        self.probes_at = time.monotonic()

    def _ensure_probes_locked(self, max_age: float = 0.75) -> None:
        if not self.probes or time.monotonic() - self.probes_at > max_age:
            self._refresh_probes_locked()

    def _profile_for_runtime_locked(self, runtime_kind: str) -> dict | None:
        profile_id, _source = self._running_profile_for_kind_locked(runtime_kind)
        return self.profiles[profile_id] if profile_id is not None else None

    def _runtime_defaults_locked(self, runtime_kind: str, defaults: dict) -> dict:
        merged = dict(defaults)
        runtime = self.runtimes.get(runtime_kind)
        configured = (runtime.config.get("default_env") or {}) if runtime else {}
        merged.update({str(key): str(value) for key, value in configured.items()})
        return merged

    def _profile_matches_instance_locked(self, profile: dict, probe: dict) -> bool | None:
        """Compare a profile's launch parameters with the live process/container.

        Returns True when they match, False when they contradict, and None when
        there is not enough live evidence to decide.
        """
        kind = profile["runtime"]
        identity = probe.get("identity") or {}
        env = {
            str(key): str(value)
            for key, value in (profile.get("env") or {}).items()
        }

        if kind == "strata":
            tokens = identity.get("tokens") or []
            defaults = self._runtime_defaults_locked("strata", STRATA_DEFAULTS)
            cfg_rel = (env.get("STRATA_CONFIG_REL") or defaults["STRATA_CONFIG_REL"]).lstrip("/")
            expected_config = "/data/" + cfg_rel
            data_dir = env.get("STRATA_DATA_DIR") or defaults["STRATA_DATA_DIR"]
            cfg_arg = _arg_value(tokens, "--config") if tokens else None
            checks: list[bool | None] = []
            if tokens:
                checks.append(None if cfg_arg is None else cfg_arg == expected_config)
                data_mount = next(
                    (
                        mount.get("source")
                        for mount in (identity.get("mounts") or [])
                        if mount.get("destination") == "/data" and mount.get("source")
                    ),
                    None,
                )
                if data_mount:
                    checks.append(
                        os.path.realpath(data_mount) == os.path.realpath(data_dir)
                    )
            result = _combine_checks(checks)
            if result is True and cfg_arg is None:
                return None
            return result

        if kind == "ninfer":
            tokens = identity.get("argv") or identity.get("tokens") or []
            if not tokens:
                return None
            defaults = self._runtime_defaults_locked("ninfer", NINFER_DEFAULTS)
            artifact = os.path.basename(env.get("NINFER_ARTIFACT") or defaults["NINFER_ARTIFACT"])
            model_id = env.get("NINFER_MODEL_ID") or defaults["NINFER_MODEL_ID"]
            vision_value = env.get("NINFER_VISION", defaults["NINFER_VISION"])
            wants_vision = bool(vision_value) and vision_value != "0"
            model_id_arg = _arg_value(tokens, "--model-id")
            checks = [
                ("/models/" + artifact) in tokens,
                None if model_id_arg is None else model_id_arg == model_id,
                ("--vision" in tokens) == wants_vision,
            ]
            model_ids = identity.get("model_ids") or []
            if model_ids:
                checks.append(model_id in model_ids)
            result = _combine_checks(checks)
            if result is True and model_id_arg is None:
                return None
            return result

        if kind == "llama":
            tokens = identity.get("argv") or []
            if not tokens:
                return None
            defaults = self._runtime_defaults_locked("llama", LLAMA_DEFAULTS)
            model_arg = _arg_value(tokens, "-m") or _arg_value(tokens, "--model")
            checks = []
            expected_model = env.get("LLAMA_MODEL")
            if expected_model:
                checks.append(None if model_arg is None else model_arg == expected_model)
            alias = env.get("LLAMA_ALIAS")
            if alias:
                alias_arg = _arg_value(tokens, "--alias")
                checks.append(None if alias_arg is None else alias_arg == alias)
            port = env.get("PORT") or defaults["PORT"]
            port_arg = _arg_value(tokens, "--port")
            checks.append(None if port_arg is None else port_arg == str(port))
            result = _combine_checks(checks)
            if result is True and model_arg is None:
                return None
            return result

        if kind == "vllm":
            served_name = env.get("SERVED_NAME") or profile.get("served_name")
            model_ids = identity.get("model_ids") or []
            if model_ids:
                return served_name in model_ids
            tokens = identity.get("tokens") or identity.get("argv") or []
            tokens_served = _arg_value(tokens, "--served-model-name") if tokens else None
            if tokens_served is not None:
                return tokens_served == served_name
            launch_state = identity.get("launch_state") or {}
            if identity.get("launcher_alive") and launch_state.get("SERVED_NAME"):
                return launch_state["SERVED_NAME"] == served_name
            return None

        return None

    def _running_profile_for_kind_locked(self, runtime_kind: str) -> tuple[str | None, str]:
        """Return (profile_id, source) for the instance on one runtime.

        source is one of:
          not-running          runtime is stopped or unknown
          instance             live process/container identity matched a profile
          unrecognized-instance live identity matched none of the profiles
          ambiguous-instance   live identity matched multiple profiles without a tie-break
          fallback             live identity was insufficient; used last/desired profile
          unresolved           live identity missing and no fallback available
        """
        probe = self.probes.get(runtime_kind, {})
        if probe.get("state", "unknown") in ("stopped", "unknown"):
            return None, "not-running"
        candidates = [
            profile_id
            for profile_id in self.profile_order
            if self.profiles[profile_id]["runtime"] == runtime_kind
        ]
        verdicts = {
            profile_id: self._profile_matches_instance_locked(
                self.profiles[profile_id], probe
            )
            for profile_id in candidates
        }
        matched = [profile_id for profile_id in candidates if verdicts[profile_id] is True]
        if matched:
            if len(matched) == 1:
                return matched[0], "instance"
            if self.last_profile in matched:
                return self.last_profile, "instance"
            if self.desired_profile in matched:
                return self.desired_profile, "instance"
            return None, "ambiguous-instance"
        if any(verdict is False for verdict in verdicts.values()):
            return None, "unrecognized-instance"
        if self.last_profile in candidates:
            return self.last_profile, "fallback"
        if self.desired_profile in candidates:
            return self.desired_profile, "fallback"
        if len(candidates) == 1:
            return candidates[0], "fallback"
        return None, "unresolved"

    def _active_kind_locked(self) -> str | None:
        info = self._active_info_locked()
        return info["runtime"] if info else None

    def _active_info_locked(self) -> dict | None:
        ready_matches: list[tuple[str, str]] = []
        for profile_id in self.profile_order:
            kind = self.profiles[profile_id]["runtime"]
            if kind not in self.probes or self.probes[kind].get("state") != "ready":
                continue
            running_id, _source = self._running_profile_for_kind_locked(kind)
            if running_id == profile_id and not any(k == kind for k, _p in ready_matches):
                ready_matches.append((kind, profile_id))
        if not ready_matches:
            return None
        chosen_kind, chosen_profile_id = ready_matches[0]
        if self.desired_profile:
            desired_kind = self.profiles[self.desired_profile]["runtime"]
            for kind, profile_id in ready_matches:
                if kind == desired_kind:
                    chosen_kind, chosen_profile_id = kind, profile_id
                    break
        profile = self.profiles[chosen_profile_id]
        kind = chosen_kind
        since = self.ready_since.get(kind)
        return {
            "profile": self._public_profile_locked(profile, profile["id"]),
            "runtime": kind,
            "healthy": True,
            "detail": self.probes.get(kind, {}).get("detail", "health check passed"),
            "since": int(since) if since else None,
            "uptime_s": int(time.time() - since) if since else None,
        }

    def _public_profile_locked(self, profile: dict, active_id: str | None = None) -> dict:
        runtime = self.runtimes.get(profile["runtime"])
        return {
            "id": profile["id"],
            "display_name": profile.get("display_name") or profile["id"],
            "runtime": profile["runtime"],
            "runtime_label": runtime.label if runtime else profile["runtime"],
            "group": profile.get("group") or "Other",
            "served_name": profile["served_name"],
            "context": profile.get("context") or "",
            "max_streams": profile.get("max_streams"),
            "capabilities": list(profile.get("capabilities") or []),
            "description": profile.get("description") or "",
            "note": profile.get("note") or "",
            "active": active_id == profile["id"],
        }

    def _public_operation_locked(self) -> dict | None:
        if self.operation is None:
            return None
        op = dict(self.operation)
        op["elapsed_s"] = max(0, int(time.time() - op.get("started_at", time.time())))
        profile_id = op.get("profile")
        if profile_id in self.profiles:
            op["profile_display"] = self.profiles[profile_id].get("display_name") or profile_id
        return op

    def _new_log_path(self, prefix: str) -> Path:
        self.log_seq += 1
        stamp = time.strftime("%Y%m%d-%H%M%S")
        return self.log_dir / f"{prefix}-{stamp}-{self.log_seq}.log"

    def _runtimes_payload_locked(self, active_kind: str | None) -> dict:
        payload = {}
        for runtime_kind, runtime in self.runtimes.items():
            probe = self.probes.get(runtime_kind, {})
            payload[runtime_kind] = {
                "kind": runtime_kind,
                "label": runtime.label,
                "description": runtime.description,
                "state": probe.get("state", "unknown"),
                "healthy": bool(probe.get("healthy", False)),
                "detail": probe.get("detail", ""),
                "active": runtime_kind == active_kind,
                "profiles": [
                    profile_id
                    for profile_id in self.profile_order
                    if self.profiles[profile_id]["runtime"] == runtime_kind
                ],
            }
        return payload

    def _endpoints_payload(self) -> dict:
        return {
            "hostname": self.config.get("hostname") or "nixos-gpu-host",
            "webapp_control_path": self.config.get("webapp_control_path") or "/private/model-control/",
            "webapp_api_path": self.config.get("webapp_api_path") or "/api/v1",
            "direct_control_port": int(self.config.get("public_control_port", 8000)),
            "direct_api_port": int(self.config.get("public_api_port", 8001)),
            "model_alias": "current",
        }

    # ------------------------------------------------------------ status

    def get_status(self) -> dict:
        with self.lock:
            self._ensure_probes_locked()
            active = self._active_info_locked()
            active_id = active["profile"]["id"] if active else None
            active_kind = active["runtime"] if active else None
            running_by_kind = {
                kind: self._running_profile_for_kind_locked(kind)[0]
                for kind in self.runtimes
            }
            profiles = []
            for profile_id in self.profile_order:
                profile = self.profiles[profile_id]
                kind = profile["runtime"]
                probe = self.probes.get(kind, {})
                runtime_state = probe.get("state", "unknown")
                running_id = running_by_kind.get(kind)
                item = self._public_profile_locked(profile, active_id)
                if runtime_state == "stopped" or running_id is None:
                    item["state"] = "stopped"
                    item["detail"] = (
                        ""
                        if runtime_state == "stopped"
                        else "runtime is occupied by an unrecognized process"
                    )
                elif running_id == profile_id:
                    item["state"] = (
                        "ready" if item["active"] else "starting"
                    ) if runtime_state == "ready" else runtime_state
                    item["detail"] = probe.get("detail", "")
                else:
                    item["state"] = "stopped"
                    other = self.profiles.get(running_id, {})
                    item["detail"] = (
                        f"runtime is running {other.get('display_name') or running_id}"
                    )
                profiles.append(item)
            operation = self._public_operation_locked()
            payload = {
                "service": "model-control",
                "version": "1.0.0",
                "host": self.config.get("hostname") or "nixos-gpu-host",
                "time": _now(),
                "uptime_s": int(time.time() - self.started_at),
                "manager": {
                    "healthy": True,
                    "operation": operation,
                    "last_result": self.last_result,
                    "last_error": self.last_error,
                    "desired_profile": self.desired_profile,
                    "manual_stop": self.manual_stop,
                },
                "active": active,
                "profiles": profiles,
                "runtimes": self._runtimes_payload_locked(active_kind),
                "gpus": [],
                "gpus_error": None,
                "host_memory": _read_host_memory(),
                "endpoints": self._endpoints_payload(),
                "default_profile": self.default_profile,
            }
        gpus, gpus_error = get_gpu_status()
        payload["gpus"] = gpus
        payload["gpus_error"] = gpus_error
        return payload

    def get_models(self) -> dict:
        with self.lock:
            self._ensure_probes_locked()
            active = self._active_info_locked()
            active_id = active["profile"]["id"] if active else None
            return {
                "profiles": [
                    self._public_profile_locked(self.profiles[profile_id], active_id)
                    for profile_id in self.profile_order
                ],
                "default_profile": self.default_profile,
                "active_profile": active_id,
                "runtimes": self._runtimes_payload_locked(active["runtime"] if active else None),
            }

    def get_api_models(self) -> dict:
        """OpenAI-compatible /v1/models payload for every configured profile."""
        with self.lock:
            self._ensure_probes_locked()
            active = self._active_info_locked()
            active_id = active["profile"]["id"] if active else None
            models = []
            for profile_id in self.profile_order:
                profile = self.profiles[profile_id]
                models.append(
                    {
                        "id": profile["served_name"],
                        "object": "model",
                        "created": 0,
                        "owned_by": "model-control",
                        "active": active_id == profile_id,
                    }
                )
            return {"object": "list", "data": models}

    def get_logs(self, profile_id: str | None, lines: int) -> tuple[int, dict]:
        try:
            lines = max(10, min(int(lines), 3000))
        except (TypeError, ValueError):
            lines = 200
        with self.lock:
            self._ensure_probes_locked()
            if not profile_id:
                active = self._active_info_locked()
                if active:
                    profile_id = active["profile"]["id"]
                elif self.desired_profile in self.profiles:
                    profile_id = self.desired_profile
                elif self.profile_order:
                    profile_id = self.profile_order[0]
            if not profile_id or profile_id not in self.profiles:
                return 404, {"ok": False, "error": f"unknown profile: {profile_id}"}
            profile = dict(self.profiles[profile_id])
            runtime = self.runtimes[profile["runtime"]]
        try:
            data = runtime.logs(profile, lines)
        except Exception as error:  # noqa: BLE001
            logger.exception("log read failed for %s", profile_id)
            return 500, {"ok": False, "error": f"could not read logs: {error}"}
        return 200, {
            "ok": True,
            "profile": profile_id,
            "runtime": profile["runtime"],
            "source": data.get("source") or "",
            "log": data.get("log") or "",
            "lines": lines,
        }

    # --------------------------------------------------------- operations

    def request_operation(self, action: str, profile_id: str | None) -> tuple[int, dict]:
        action = str(action).strip().lower()
        with self.lock:
            if self.operation is not None:
                return 409, {
                    "ok": False,
                    "error": "an operation is already in progress",
                    "operation": self._public_operation_locked(),
                }
            if action in ("start", "switch"):
                if not profile_id:
                    profile_id = self.desired_profile or self.default_profile
                profile_id = str(profile_id)
                if profile_id not in self.profiles:
                    return 404, {"ok": False, "error": f"unknown profile: {profile_id}"}
                self._ensure_probes_locked()
                active = self._active_info_locked()
                ready_kinds = [
                    kind for kind, probe in self.probes.items() if probe.get("state") == "ready"
                ]
                any_starting = any(
                    probe.get("state") == "starting" for probe in self.probes.values()
                )
                if (
                    active
                    and active["profile"]["id"] == profile_id
                    and len(ready_kinds) == 1
                    and not any_starting
                ):
                    return 200, {
                        "ok": True,
                        "already_serving": True,
                        "profile": profile_id,
                        "message": f"{self.profiles[profile_id].get('display_name') or profile_id} is already serving.",
                    }
                operation = self._new_operation_locked("switch" if action == "switch" else action, profile_id)
                self.operation = operation
                self.last_error = None
                thread = threading.Thread(
                    target=self._operation_worker,
                    args=(operation["id"], action, profile_id),
                    name="model-control-operation",
                    daemon=True,
                )
                thread.start()
                return 202, {"ok": True, "operation": self._public_operation_locked()}
            if action == "stop":
                operation = self._new_operation_locked("stop", None)
                self.operation = operation
                self.last_error = None
                thread = threading.Thread(
                    target=self._operation_worker,
                    args=(operation["id"], "stop", None),
                    name="model-control-operation",
                    daemon=True,
                )
                thread.start()
                return 202, {"ok": True, "operation": self._public_operation_locked()}
            return 400, {"ok": False, "error": f"unknown action: {action}"}

    def _new_operation_locked(self, kind: str, profile_id: str | None) -> dict:
        self.operation_seq += 1
        return {
            "id": uuid.uuid4().hex[:10],
            "seq": self.operation_seq,
            "kind": kind,
            "profile": profile_id,
            "phase": "queued",
            "started_at": time.time(),
        }

    def _set_phase(self, op_id: str, phase: str) -> None:
        with self.lock:
            if self.operation and self.operation.get("id") == op_id:
                self.operation["phase"] = phase
                self.operation["phase_at"] = time.time()

    def _wait_gpus_free(self) -> None:
        threshold = int(self.config.get("gpu_free_threshold_mib", 2048))
        timeout = int(self.config.get("gpu_free_timeout_s", 90))
        deadline = time.monotonic() + timeout
        last: list[dict] = []
        while True:
            gpus, error = get_gpu_status()
            if error:
                raise RuntimeFailure(f"cannot query GPU memory: {error}")
            if not gpus:
                raise RuntimeFailure("nvidia-smi reported no GPUs")
            last = gpus
            if all(gpu["used_mib"] <= threshold for gpu in gpus):
                return
            if time.monotonic() >= deadline:
                used = ", ".join(f"GPU {gpu['index']}: {gpu['used_mib']} MiB" for gpu in last)
                raise RuntimeFailure(f"GPUs still busy after {timeout}s ({used})")
            time.sleep(2.0)

    def _stop_all_runtimes(self) -> list[str]:
        errors: list[str] = []
        for runtime_kind, runtime in self.runtimes.items():
            log_path = self._new_log_path(f"stop-{runtime_kind}")
            try:
                runtime.stop(None, log_path, runtime.stop_timeout)
            except Exception as error:  # noqa: BLE001
                logger.exception("stopping %s failed", runtime_kind)
                errors.append(f"{runtime_kind}: {error}")
        return errors

    def _operation_worker(self, op_id: str, action: str, profile_id: str | None) -> None:
        logger.info("operation %s started: action=%s profile=%s", op_id, action, profile_id)
        try:
            if action in ("start", "switch"):
                if not profile_id or profile_id not in self.profiles:
                    raise RuntimeFailure(f"unknown profile: {profile_id}")
                profile = dict(self.profiles[profile_id])
                runtime = self.runtimes[profile["runtime"]]
                with self.lock:
                    self.last_profile = profile_id
                    self._save_state_locked()
                self._set_phase(op_id, "stopping")
                errors = self._stop_all_runtimes()
                if errors:
                    raise RuntimeFailure("failed to stop existing runtimes: " + "; ".join(errors))
                self._set_phase(op_id, "waiting")
                self._wait_gpus_free()
                self._set_phase(op_id, "starting")
                start_log = self._new_log_path(f"start-{profile['runtime']}")
                timeout = int(profile.get("start_timeout_s") or runtime.start_timeout)
                runtime.start(profile, start_log, timeout)
                state = runtime.probe()
                if state.get("state") != "ready":
                    raise RuntimeFailure(
                        f"{runtime.label} did not report ready after start: {state.get('detail', 'unknown')}"
                    )
                with self.lock:
                    if self.operation and self.operation.get("id") == op_id:
                        self.desired_profile = profile_id
                        self.last_profile = profile_id
                        self.manual_stop = False
                        self._save_state_locked()
                        self.last_result = {
                            "ok": True,
                            "action": action,
                            "profile": profile_id,
                            "finished_at": time.time(),
                            "message": f"Now serving {profile.get('display_name') or profile_id}.",
                        }
                        self.last_error = None
                        self.operation = None
                        self._refresh_probes_locked()
                logger.info("operation %s completed: serving %s", op_id, profile_id)
            elif action == "stop":
                self._set_phase(op_id, "stopping")
                errors = self._stop_all_runtimes()
                if errors:
                    raise RuntimeFailure("failed to stop runtimes: " + "; ".join(errors))
                self._set_phase(op_id, "waiting")
                self._wait_gpus_free()
                with self.lock:
                    if self.operation and self.operation.get("id") == op_id:
                        self.manual_stop = True
                        self.last_profile = None
                        self._save_state_locked()
                        self.last_result = {
                            "ok": True,
                            "action": "stop",
                            "profile": None,
                            "finished_at": time.time(),
                            "message": "Stopped serving; the unified API now returns 503.",
                        }
                        self.last_error = None
                        self.operation = None
                        self._refresh_probes_locked()
                logger.info("operation %s completed: stopped", op_id)
            else:
                raise RuntimeFailure(f"unknown action: {action}")
        except Exception as error:  # noqa: BLE001
            logger.exception("operation %s failed", op_id)
            message = str(error) or error.__class__.__name__
            with self.lock:
                self.operation = None
                self.last_error = {
                    "message": message,
                    "action": action,
                    "profile": profile_id,
                    "at": time.time(),
                }
                self.last_result = {
                    "ok": False,
                    "action": action,
                    "profile": profile_id,
                    "finished_at": time.time(),
                    "message": message,
                }
                self._refresh_probes_locked()

    # ------------------------------------------------------ API proxy data

    def api_target(self) -> tuple[dict | None, int, dict | None]:
        with self.lock:
            self._ensure_probes_locked()
            if self.operation is not None:
                operation = self._public_operation_locked()
                message = (
                    f"Model transition in progress ({operation.get('phase')}). "
                    "Try again once the model is ready."
                )
                return None, 503, {
                    "error": {
                        "message": message,
                        "type": "model_switching",
                        "code": "model_switching",
                        "operation": operation,
                    }
                }
            active = self._active_info_locked()
            if active is None:
                starting = any(
                    probe.get("state") == "starting" for probe in self.probes.values()
                )
                return None, 503, {
                    "error": {
                        "message": (
                            "The active model is still starting. Try again shortly."
                            if starting
                            else "No model is being served. Select one in the control panel."
                        ),
                        "type": "model_unavailable",
                        "code": "model_unavailable",
                    }
                }
            profile = dict(self.profiles[active["profile"]["id"]])
            runtime = self.runtimes[profile["runtime"]]
            try:
                auth_headers = runtime.auth_headers()
            except RuntimeFailure as error:
                return None, 502, {
                    "error": {
                        "message": str(error),
                        "type": "backend_auth_error",
                        "code": "backend_auth_error",
                    }
                }
            return {
                "profile": profile,
                "runtime": runtime,
                "auth_headers": auth_headers,
            }, 200, None

    def api_health(self) -> tuple[int, dict]:
        with self.lock:
            if self.operation is not None:
                operation = self._public_operation_locked()
                return 503, {
                    "status": "unavailable",
                    "service": "model-control",
                    "state": operation.get("phase"),
                    "operation": operation,
                }
            active = self._active_info_locked()
            if active is not None:
                return 200, {
                    "status": "ok",
                    "service": "model-control",
                    "model": active["profile"]["served_name"],
                    "profile": active["profile"]["id"],
                    "runtime": active["profile"]["runtime"],
                    "healthy": True,
                }
            starting = any(probe.get("state") == "starting" for probe in self.probes.values())
            return 503, {
                "status": "unavailable",
                "service": "model-control",
                "state": "starting" if starting else "stopped",
                "message": (
                    "The active model is starting."
                    if starting
                    else "No model is being served."
                ),
            }

    # --------------------------------------------------------- lifecycle

    def start_background(self) -> None:
        self.monitor_thread = threading.Thread(
            target=self._monitor_loop, name="model-control-monitor", daemon=True
        )
        self.monitor_thread.start()
        self.bootstrap_thread = threading.Thread(
            target=self.bootstrap, name="model-control-bootstrap", daemon=True
        )
        self.bootstrap_thread.start()

    def _monitor_loop(self) -> None:
        try:
            self._refresh_probes_locked()
        except Exception:  # noqa: BLE001
            logger.exception("initial probe failed")
        while True:
            time.sleep(1.0)
            try:
                with self.lock:
                    self._refresh_probes_locked()
            except Exception:  # noqa: BLE001
                logger.exception("probe loop failed")

    def _wait_for_docker(self, timeout: int = 30) -> bool:
        env = os.environ.copy()
        env["PATH"] = DEFAULT_PATH + ":" + env.get("PATH", "")
        deadline = time.monotonic() + timeout
        while True:
            try:
                result = subprocess.run(
                    ["docker", "info"],
                    capture_output=True,
                    timeout=3,
                    env=env,
                    check=False,
                )
                if result.returncode == 0:
                    return True
            except (OSError, subprocess.TimeoutExpired):
                pass
            if time.monotonic() >= deadline:
                logger.warning("Docker did not become ready within %ss", timeout)
                return False
            time.sleep(1.0)

    def bootstrap(self) -> None:
        self._wait_for_docker()
        adopted = False
        with self.lock:
            self._refresh_probes_locked()
            present = [
                kind
                for kind, probe in self.probes.items()
                if probe.get("state") in ("ready", "starting")
            ]
            if present:
                matched_present: list[tuple[str, str]] = []
                for profile_id in self.profile_order:
                    kind = self.profiles[profile_id]["runtime"]
                    if kind not in present:
                        continue
                    running_id, _source = self._running_profile_for_kind_locked(kind)
                    if running_id == profile_id:
                        matched_present.append((kind, profile_id))
                chosen_kind = None
                chosen_profile = None
                if matched_present:
                    chosen_kind, chosen_pid = matched_present[0]
                    if self.desired_profile:
                        desired_kind = self.profiles[self.desired_profile]["runtime"]
                        for kind, pid in matched_present:
                            if kind == desired_kind:
                                chosen_kind, chosen_pid = kind, pid
                                break
                    chosen_profile = self.profiles[chosen_pid]
                else:
                    chosen_kind = present[0]
                    chosen_profile = self._profile_for_runtime_locked(chosen_kind)
                if chosen_profile:
                    changed = False
                    if self.desired_profile != chosen_profile["id"]:
                        self.desired_profile = chosen_profile["id"]
                        changed = True
                    if self.last_profile != chosen_profile["id"]:
                        self.last_profile = chosen_profile["id"]
                        changed = True
                    if self.manual_stop:
                        self.manual_stop = False
                        changed = True
                    if changed:
                        self._save_state_locked()
                    logger.info(
                        "adopted existing runtime %s as profile %s (state=%s)",
                        chosen_kind,
                        chosen_profile["id"],
                        self.probes.get(chosen_kind, {}).get("state"),
                    )
                    adopted = True
            if not adopted and present:
                logger.warning(
                    "runtimes %s running but not matching any configured profile; leaving them untouched",
                    ", ".join(present),
                )
            if not adopted and not present:
                auto_start = bool(self.config.get("auto_start", True))
                if auto_start and not self.manual_stop:
                    target = self.desired_profile or self.default_profile
                    logger.info("no runtime active; auto-starting profile %s", target)
                    code, payload = self.request_operation("start", target)
                    logger.info("auto-start request returned %s: %s", code, payload)
                else:
                    logger.info(
                        "no runtime active; auto_start=%s manual_stop=%s (not starting)",
                        auto_start,
                        self.manual_stop,
                    )
