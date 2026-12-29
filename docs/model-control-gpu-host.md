# Model Control on nixos-gpu-host

`model-control` is the single control plane and the single OpenAI-compatible
API endpoint for models served on `nixos-gpu-host`. It replaces the old
vLLM-only manager: the same stable endpoint now fronts both the vLLM (Qwen4)
and Strata (Qwen3.8-Flash-Next NVFP4) runtimes, and additional runtimes and
profiles can be added without changing the proxy or the UI.

It is part of the served infrastructure:

| Role | Through `nixos-webapp-vm` (normal) | Direct on `nixos-gpu-host` (LAN) |
| --- | --- | --- |
| Control panel | `https://homeserver040322.ddns.net:18081/private/model-control/` (Authelia) | `https://192.168.3.200:8000/` (self-signed TLS) |
| Unified model API | `https://homeserver040322.ddns.net:18081/api/v1/` (API key) | `https://192.168.3.200:8001/v1` |
| Unified health | `https://…:18081/api/health` (API key) | `https://192.168.3.200:8001/health` |
| Management API | same host as the control panel, `api/...` under the panel path | `https://192.168.3.200:8000/api/...` |

The old `/private/vllm/control/` URL redirects to `/private/model-control/`.
The old API key file on `nixos-webapp-vm` keeps its historical path,
`/var/lib/vllm-api-key`, and continues to protect `/api/v1/` and `/api/health`.
The direct GPU-host TLS endpoints are trusted-LAN endpoints and do not have
their own auth layer, matching the previous manager.

## Architecture

```text
browser / API client
        │  HTTPS :18081  (/private/model-control/ with Authelia, /api/v1/ with API key)
        ▼
nixos-webapp-vm nginx
        │  HTTPS to GPU host
        ▼
nixos-gpu-host nginx (TLS :8000 control, :8001 unified API)
        │
        ▼
model-control (stdlib Python, tianyixia)
  ├─ control listener 127.0.0.1:8501  → web UI, /api/*, /health, /ca.crt
  └─ API listener     127.0.0.1:8502  → unified proxy to the active runtime
        │
        ├─ Strata runtime  → 127.0.0.1:8080  (container strata-qwen38)
        └─ vLLM runtime    → 127.0.0.1:9001  (run-vllm-qwen4 container)
```

Only one runtime serves at a time. The service owns the Docker/lifecycle
wrappers (`run-strata-qwen38` / `stop-strata-qwen38`,
`run-vllm-qwen4` / `stop-vllm-qwen4`); the wrappers remain available for
recovery and debugging.

vLLM moved from public port 8000 to internal port 9001 in this change. Port
8000 is now the control panel's nginx listener and port 8001 is the unified
API. The `run-vllm-qwen4` and `bench-vllm-qwen4` defaults follow the move.

## Profiles

Profiles live in `hosts/nixos-gpu-host/model-control/default.nix` under
`profiles`. The UI and API render whatever is registered there. All profiles
run under the default nvdriver 580.178.04 + `gpu_unlock` + 32 GiB BAR1
all-pair **PCIe** P2P stack; NVLink is inactive under nvdriver (only the
stock 595 boot entries use the physical NVLink pairs). The vLLM runtime is
the `weicj/vLLM-2080Ti-Definitive` fork/image (with the local Qwen4
DFlash2-PP patch), and Strata uses the fork/image
`ghcr.io/niko1221/strata:0.2.44-cuda13`; neither is stock vLLM/Strata. See
[nvdriver-gpu-host.md](nvdriver-gpu-host.md) for the driver and
boot-fallback configuration.

| Profile id | Display name | Runtime | Served model name | Context | Notes |
| --- | --- | --- | --- | --- | --- |
| `qwen3.8-flash-next-nvfp4-strata` | Qwen3.8-Flash-Next NVFP4 (Strata) | Strata | `qwen3.8-flash-next-nvfp4-strata` | 1M | Default. 128 GB NVFP4 pack, layer-split across all four RTX 2080 Ti cards (GPU 0-3), 1M YaRN, text only, one request at a time. Backend Strata model name remains `qwen3.8-flash-next-nvfp4-nvfp4` via `backend_model`. Startup about 100–200 s. |
| `qwen3.8-flash-next-nvfp4-vision-strata` | Qwen3.8-Flash-Next NVFP4 Vision (Strata) | Strata | `qwen3.8-flash-next-nvfp4-vision-strata` | 1M | Same model and 4-GPU layer split with Strata's 0.9 GB vision encoder on the host CPU; separate data dir, no extra VRAM. Images take seconds to encode. |
| `qwen3.8-flash-next-nvfp4-ninfer` | Qwen3.8-Flash-Next NVFP4 (NInfer) | NInfer | `qwen3.8-flash-next-nvfp4-ninfer` | 1M | NInfer text-only profile (123 GiB artifact, FP8 KV, MTP, 4-GPU device experts, 1M context). |
| `qwen3.8-flash-next-nvfp4-vision-ninfer` | Qwen3.8-Flash-Next NVFP4 Vision (NInfer) | NInfer | `qwen3.8-flash-next-nvfp4-vision-ninfer` | 1M | Same NInfer artifact with the converted BF16 vision tower enabled using `--vision --vision-residency overlay`. |
| `qwen3.8-flash-next-uncensored-nvfp4-strata` | Qwen3.8-Flash-Next Uncensored NVFP4 (Strata) | Strata | `qwen3.8-flash-next-uncensored-nvfp4-strata` | 1M | OrcaRouter Qwen3.8-Flash-Next Uncensored NVFP4 GPTQ Strata pack (Maximilian228), 4-GPU layer split, 1M context, MTP, k8v4 KV. |
| `qwen3.8-flash-next-uncensored-nvfp4-vision-strata` | Qwen3.8-Flash-Next Uncensored NVFP4 Vision (Strata) | Strata | `qwen3.8-flash-next-uncensored-nvfp4-vision-strata` | 1M | Same uncensored Strata pack with CPU vision, int8 KV, 1M context. |
| `qwen3.8-flash-next-uncensored-nvfp4-ninfer` | Qwen3.8-Flash-Next Uncensored NVFP4 (NInfer) | NInfer | `qwen3.8-flash-next-uncensored-nvfp4-ninfer` | 1M | Uncensored NInfer text-only profile converted from the OrcaRouter ModelOpt NVFP4 checkpoint, FP8 KV, MTP, 1M context. |
| `qwen3.8-flash-next-uncensored-nvfp4-vision-ninfer` | Qwen3.8-Flash-Next Uncensored NVFP4 Vision (NInfer) | NInfer | `qwen3.8-flash-next-uncensored-nvfp4-vision-ninfer` | 1M | Same uncensored NInfer artifact with overlay vision enabled. |
| `qwen4-35b-a3b-nvfp4-256k` | Qwen4-35B-A3B NVFP4 256K | vLLM | `qwen4-35b-a3b-nvfp4-256k` | 256K | Text + image, TP=4 × PP=1 with DCP2, DFlash2/7, FP8 KV, 8 concurrent sequences (~2.1M KV tokens). MoE scaling: 8 concurrent streams. Under nvdriver: PCIe P2P all pairs through the PEX880xx switch (32 GiB BAR1), NVLink off; under stock 595: NVLink pairs 0-1/2-3 on, cross-pair PCIe P2P off. |
| `qwen4-35b-a3b-nvfp4-500k` | Qwen4-35B-A3B NVFP4 500K | vLLM | `qwen4-35b-a3b-nvfp4-500k` | 500K | Same stack, 4 concurrent sequences at 524,288 tokens (~2.1M KV tokens). MoE scaling: 4 concurrent streams. |
| `qwen4-35b-a3b-nvfp4-1m` | Qwen4-35B-A3B NVFP4 1M | vLLM | `qwen4-35b-a3b-nvfp4-1m` | 1M | Same stack, 2 concurrent sequences at 1,048,576 tokens (~2.1M KV tokens). MoE scaling: 2 concurrent streams. |
| `qwen4-35b-a3b-fp8-1m` | Qwen4-35B-A3B FP8 1M | vLLM | `qwen4-35b-a3b-fp8-1m` | 1M | `Qwen/Qwen4-35B-A3B-FP8` official FP8 weights + FP8 KV, 4xT10 FP8 route with `MAX_MODEL_LEN=1048576`, TP=4 × PP=1 DCP2, DFlash2/7, single stream. MoE scaling: 1 stream. |
| `qwen4-35b-a3b-unbound-nvfp4-256k` | Qwen4-35B-A3B Unbound NVFP4 256K | vLLM | `qwen4-35b-a3b-unbound-nvfp4-256k` | 256K | `nokeepai/Qwen4-35B-A3B-Unbound-NVFP4` v1.4, same TP=4 × PP=1 + DCP2 DFlash2 setup, 8 concurrent sequences. MoE scaling: 8 concurrent streams. Sets `VLLM_SM75_PREFER_HUMMING=0` for the Marlin MoE path. |
| `qwen4-35b-a3b-unbound-nvfp4-500k` | Qwen4-35B-A3B Unbound NVFP4 500K | vLLM | `qwen4-35b-a3b-unbound-nvfp4-500k` | 500K | Same Unbound stack, 4 concurrent sequences at 524,288 tokens. MoE scaling: 4 concurrent streams. |
| `qwen4-35b-a3b-unbound-nvfp4-1m` | Qwen4-35B-A3B Unbound NVFP4 1M | vLLM | `qwen4-35b-a3b-unbound-nvfp4-1m` | 1M | Same Unbound stack, 2 concurrent sequences at 1,048,576 tokens. MoE scaling: 2 concurrent streams. |
| `qwen4-35b-a3b-unbound-fp8-1m` | Qwen4-35B-A3B Unbound FP8 1M | vLLM | `qwen4-35b-a3b-unbound-fp8-1m` | 1M | `nokeepai/Qwen4-35B-A3B-Unbound-FP8` FP8 weights + FP8 KV, 4xT10 FP8 route with `MAX_MODEL_LEN=1048576`, TP=4 × PP=1 DCP2, DFlash2/7, single stream. MoE scaling: 1 stream. Sets `VLLM_SM75_PREFER_HUMMING=0`. |
| `qwen4-35b-a3b-nsfw-nvfp4` | Qwen4-35B-A3B NSFW NVFP4 | vLLM | `qwen4-35b-a3b-nsfw-nvfp4` | 1M | Compressed-tensors NVFP4 checkpoint, TP=4 x PP=1, FP8 KV, one sequence; weights stay on GPU with no weight offload, PLE/ngram table offloaded to pinned host RAM, full 1M context (2.08M-token KV capacity). |
| `qwen3.8-flash-next-nsfw-iq3xxs` | Qwen3.8-Flash-Next NSFW IQ3_XXS | llama.cpp | `qwen3.8-flash-next-nsfw-iq3xxs` | 256K | GGUF IQ3_XXS, 4-GPU layer split, Q8_0 KV, full 262144-token context. |
| `gemma4-e4b-nsfw-q8` | Gemma4 E4B NSFW Q8_0 | llama.cpp | `gemma4-e4b-nsfw-q8` | 128K | GGUF Q8_0, 4-GPU layer split, full 131072-token context. |
| `qwen4-35b-a3b-mileone-iq4xs` | Qwen4-35B-A3B MileOne IQ4_XS | llama.cpp | `qwen4-35b-a3b-mileone-iq4xs` | 1M | GGUF IQ4_XS, 4-GPU layer split, Q8_0 KV, 1M context. |
| `qwen4-35b-a3b-styletune-q8` | Qwen4-35B-A3B StyleTune Q8_0 | llama.cpp | `qwen4-35b-a3b-styletune-q8` | 1M | GGUF Q8_0, 4-GPU layer split, Q8_0 KV, 1M context. |

Profiles are grouped in the UI and API by the `group` field into five sections: `Qwen4-35B`, `Qwen4-35B Unbound`, `Qwen3.8-Flash-Next`, `Qwen3.8-Flash-Next Uncensored`, and `Roleplay`. Qwen4 stock and Unbound 256K/500K/1M profiles carry `max_streams` = 8/4/2 (shown as "MoE scaling" in the UI), and the FP8 1M profiles advertise one stream. The old 2-GPU 8K research profiles (`qwen4-35b-a3b-moe-scaling` and `qwen4-35b-a3b-capture`) were removed.

Each profile lists `capabilities` which the UI displays as chips. Other
runtime-specific values can be passed through the optional `env` map; the
4-GPU vLLM profiles set `PORT=9001`, `GPU_DEVICES=0,1,2,3`, `TP_SIZE=4`,
`PP_SIZE=1`, the matching `4xT10/qwen4-35b-a3b/...` DCP2 profile and
`MAX_NUM_SEQS`/`MAX_MODEL_LEN` (8/4/2 at 256K/500K/1M); the FP8 profiles use
`PROFILE=4xT10/qwen4-35b-a3b/fp8/dflash2-fp8kv-1x850K-text-image.env`,
`MAX_MODEL_LEN=1048576`, `MODEL_DIR=/home/tianyixia/.model/hf/...-FP8`, and
`MAX_NUM_SEQS=1`. The Unbound profiles
match the stock 35B variant set and add `MODEL_DIR` plus
`VLLM_SM75_PREFER_HUMMING=0` for the Marlin MoE path. The vision Strata profile sets `STRATA_VISION=cpu` and
`STRATA_DATA_DIR`. A profile can also set `backend_model` to expose a public
`served_name` that differs from the backend's internal model name; the proxy
rewrites JSON `model` fields to it after validation. The vision profile uses
this to keep the same Strata backend model (`qwen3.8-flash-next-nvfp4-nvfp4`)
while advertising its own public id. The same mapping is used by the renamed
Strata profiles (`qwen3.8-flash-next-nvfp4-strata` etc.) and the
OrcaRouter uncensored Strata profiles, whose backend model name is
`qwen3.8-flash-next-uncensored-nvfp4`.

### Runtime adapters

The adapter contract is in
[`runtimes.py`](../hosts/nixos-gpu-host/model-control/runtimes.py):

- `probe()` — current state (`ready`, `starting`, `stopped`, `failed`), health,
  and a human detail;
- `start(profile, log_path, timeout)` — start the runtime and block until ready;
- `stop(profile, log_path, timeout)` — stop the runtime and block until gone;
- `logs(profile, lines)` — return the newest useful log tail;
- `auth_headers()` — backend credentials to inject into proxied requests.

`StrataRuntime` inspects the named Docker container and treats `/health` with
`loaded: true` as ready; it injects the bearer key from
`/home/tianyixia/.model/strata/api-key`. `VllmRuntime` checks the vLLM health
endpoint, can detect a still-starting launcher container from
`/var/lib/vllm/run-logs/start-manager.state`, and reads the newest
`/var/lib/vllm/run-logs/vllm-*.log` file.

To add a runtime:

1. Add a `RuntimeAdapter` subclass in `runtimes.py` and register it in
   `RUNTIME_TYPES` (or add a module and extend the registry).
2. Add an entry to `runtimeConfigs` in `default.nix` with `start_command`,
   `stop_command`, `health_url`, `api_base`, optional `backend_key_file` and
   `log_glob`.
3. Add one or more profiles referencing the new runtime kind. The UI, management
   API and unified proxy pick them up automatically.

## Unified API behavior

Clients use one stable base (`/api/v1` through the webapp, or `:8001/v1`
directly) regardless of which profile is active.

- **Model listing:** `GET /v1/models` lists every configured profile's
  `served_name`, whether or not it is currently active. Each entry has
  `"object": "model"`, `"owned_by": "model-control"`, and an `"active"` boolean
  marking the profile that is currently serving. This lets a client (for
  example DSH's "Fetch available models") discover every model name even while
  another profile is active.
- **Model selection:** on `POST`/`PUT`/`PATCH` JSON requests, the top-level
  `"model"` field, when present, must equal the active profile's
  `served_name`. If it names another model (including the other configured
  profile while that runtime is stopped), the proxy returns HTTP 400 with
  `"code": "model_not_running"` and does not forward the request. Selecting
  the currently running model works; others error. A request with no `"model"`
  field is forwarded unchanged and left to the backend to reject.
- **Backend credentials:** the caller's `Authorization` / `X-API-Key` are
  stripped and the adapter supplies the runtime's own credential (Strata gets
  its bearer key; vLLM needs none). Through the webapp, the outer nginx still
  enforces the API key before the request reaches the GPU host.
- **Streaming:** responses are relayed chunk by chunk with response buffering
  disabled in nginx, so SSE streaming works.
- **No active model / transition:** requests return HTTP 503 with a JSON error
  (`model_unavailable` or `model_switching`).
- **`/health` on the API port** returns unified state: 200 with the active
  profile/model when ready, 503 while stopped, switching, or starting.
- **CORS:** `Access-Control-Allow-Origin: *` is returned on API responses.

Example through the webapp (the key is on the VM at
`/var/lib/vllm-api-key`):

```bash
KEY=$(ssh nixos-webapp-vm sudo cat /var/lib/vllm-api-key)
curl -sS -H "Authorization: Bearer $KEY" \
  https://homeserver040322.ddns.net:18081/api/v1/models
curl -sS -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
  https://homeserver040322.ddns.net:18081/api/v1/chat/completions \
  -d '{"model":"qwen3.8-flash-next-nvfp4-strata","messages":[{"role":"user","content":"Say hello."}],"max_tokens":64}'
```

`/api/v1/models` returns all configured names (for example
`qwen3.8-flash-next-nvfp4-strata` and `qwen4-35b-a3b-nvfp4-256k`); send the id
marked active. After switching profiles in the control panel, use the newly
active id — requests for the other id return HTTP 400 `model_not_running`.

Direct on the LAN (self-signed certificate; `-k` until it is trusted):

```bash
curl -sk https://192.168.3.200:8001/health
curl -sk https://192.168.3.200:8001/v1/models
curl -sk -H 'Content-Type: application/json' \
  https://192.168.3.200:8001/v1/chat/completions \
  -d '{"model":"qwen3.8-flash-next-nvfp4-strata","messages":[{"role":"user","content":"Say hello."}],"max_tokens":64}'
```

The public CA certificate is downloadable at
`https://192.168.3.200:8000/ca.crt`.

## DSH (DeepSeek Harness) client

In DSH's **Settings → Models → Add model provider**, choose **Custom model
API** and use:

| Field | Value |
|---|---|
| Provider ID | `model-control` (lowercase, permanent) |
| Display name | `Model Control` |
| API protocol | OpenAI Chat Completions |
| Base URL | `https://homeserver040322.ddns.net:18081/api/v1` |
| API key | the key in `/var/lib/vllm-api-key` on `nixos-webapp-vm` |

“Fetch available models” calls `GET /api/v1/models` and shows all
configured ids with an `active` marker. Add the id that is currently active,
for example `qwen3.8-flash-next-nvfp4-strata`; when the control panel switches
profiles, switch the selected id in the client to the newly active id.
Requests naming the inactive id fail with HTTP 400 `model_not_running`.
Current limitations: the default Strata profile is text-only; the Strata
vision profile and all Qwen4 profiles accept text and images. All profiles
advertise a context window of `1048576` and max output `65536` (the endpoints
accept up to `1048568`). DSH runs
on Electron/Node, which does not consult the system CA store by default; on
`asusg16`, `modules/security/lan-vllm-certs.nix` exports
`NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt` system-wide for new
login sessions. A one-off launch can use
`NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt dsh-desktop`; restart
DSH to pick up the environment.

## Management API

The control listener serves the UI at `/`, assets with relative paths
(prefix-safe under `/private/model-control/`), and:

| Endpoint | Description |
| --- | --- |
| `GET /health` | Manager liveness. |
| `GET /api/status` | Active profile, operation, last result/error, profiles, runtime probes, GPU/VRAM/RAM, endpoints. |
| `GET /api/models` | Profile registry and active profile. |
| `GET /api/logs?profile=ID&lines=N` | Tail runtime logs for a profile (defaults to active/desired). |
| `POST /api/switch {"profile":"ID"}` | Ensure `ID` is serving (stops any other runtime first). Returns 202 and an operation; 200 if already serving. |
| `POST /api/start {"profile":"ID"}` | Same switch behaviour (kept for old scripts); `model` is accepted as an alias for `profile`. |
| `POST /api/stop` | Stop all runtimes and mark the service manually stopped. |
| `GET /ca.crt` | Public self-signed certificate for the direct GPU-host endpoints. |

Operations are serialized. While one is running, another POST returns 409 and
the status shows `operation.phase` (`queued`, `stopping`, `waiting`,
`starting`) with elapsed time. A failed operation returns the manager to idle
with `manager.last_error` set for the UI; the next request retries from the
stop phase. There is deliberately no in-flight cancellation.

## Lifecycle and state

- Service: `model-control.service` on `nixos-gpu-host`, runs as the configured
  primary user, with `StateDirectory=model-control` and
  `WorkingDirectory=/var/lib/model-control`.
- State: `/var/lib/model-control/state.json` stores `desired_profile` and
  `manual_stop`. The last successful start/switch updates `desired_profile`;
  `stop` sets `manual_stop`. A successful start/switch clears it.
- Auto-start: on service start, if a runtime already reports `ready` or
  `starting` (for example the Strata container is already running), the manager
  adopts it and does not restart it. Otherwise, when `auto_start` is true and
  `manual_stop` is false, it starts `desired_profile` (initially
  `default_profile`, currently `qwen3.8-flash-next-nvfp4-strata`). After a manual stop
  it stays idle across service restarts until a start/switch is requested.
- Switching: stop every registered runtime (idempotent wrapper commands), wait
  until every GPU is under `gpu_free_threshold_mib` (default 2048 MiB; timeout
  90 s), start the target runtime, wait for its health, verify `probe()` is
  `ready`, then save state. The management API and UI show the transition.
- Command logs: `/var/lib/model-control/logs/start-*.log` and `stop-*.log`
  (stdout/stderr of the wrappers). Runtime logs are read from the vLLM log
  glob or `docker logs strata-qwen38`.
- Service restart does not stop a running model; the new manager adopts it.
  The normal order is still `Stop serving` in the panel before rebuilding if
  you need a cold reset.
- vLLM and Strata wrappers stay installed. Using them directly while the
  manager is running is outside the normal path: the manager probes health and
  will adopt a running runtime, but a manual start can race a switch and the
  direct vLLM wrapper now expects port 9001.

Set `auto_start = false` in `default.nix` if the host should not launch a model
at boot; `default_profile` chooses the initial profile. The current defaults
are deliberately auto-start on and Strata as default.

## Deployment and checks

All changes are in `nixos-config`:

```bash
# from a checkout on a machine that can push
git add hosts/nixos-gpu-host/model-control hosts/nixos-gpu-host/default.nix \
  hosts/nixos-gpu-host/vllm/default.nix hosts/nixos-webapp-vm/services/private.nix \
  docs/model-control-gpu-host.md docs/qwen4-gpu-host.md docs/strata-gpu-host.md docs/README.md README.md
git commit -m "model-control: universal model control UI and unified API"
git push

# GPU host
ssh nixos-gpu-host
cd /home/tianyixia/nixos-config
git pull --ff-only
./rebuild.sh nixos-gpu-host

# webapp VM
ssh nixos-webapp-vm
cd /home/tianyixia/nixos-config
git pull --ff-only
./rebuild.sh nixos-webapp-vm
```

> On the GPU host, `rebuild.sh` needs the new module files committed/pushed so
> the flake sees them. If the checkout's `.git` or Nix cache has root-owned
> files, run the checks as the normal user with
> `XDG_CACHE_HOME=/tmp/nix-cache-$USER` or fix ownership first; don't commit
> `local.nix`.

Verification after deployment:

```bash
# on the GPU host
systemctl status model-control nginx --no-pager
curl -sS http://127.0.0.1:8501/health
curl -sSk https://127.0.0.1:8000/api/status | jq .active
curl -sSk https://127.0.0.1:8001/health | jq .
curl -sSk https://127.0.0.1:8001/v1/models

# through the webapp VM (uses the existing API key)
ssh nixos-webapp-vm 'KEY=$(sudo cat /var/lib/vllm-api-key); curl -sk -H "Authorization: Bearer $KEY" https://127.0.0.1:18081/api/v1/models'
# the control panel should redirect to Authelia unless logged in
curl -skI https://127.0.0.1:18081/private/model-control/
```

If the UI is only reachable directly, check `/private/` upstream with
`curl -sk https://127.0.0.1:18081/private/model-control/` from the webapp VM;
if the manager is reachable but the UI assets fail, confirm the manager was
started from the copied `appDir` (`web/` relative to `model_control.py`) and
that nginx has the `/private/model-control/` location.

## Files

- `hosts/nixos-gpu-host/model-control/default.nix` — NixOS service, profiles,
  runtime registry, nginx TLS listeners, certificate.
- `hosts/nixos-gpu-host/model-control/model_control.py` — HTTP servers, control
  API, UI assets, unified proxy.
- `hosts/nixos-gpu-host/model-control/manager.py` — profile state, probing,
  serialized start/stop/switch operations, status payload.
- `hosts/nixos-gpu-host/model-control/runtimes.py` — runtime adapter contract
  and vLLM/Strata adapters.
- `hosts/nixos-gpu-host/model-control/web/` — vanilla HTML/CSS/JS UI.
- `hosts/nixos-webapp-vm/services/private.nix` — `/private/model-control/`,
  `/api/v1/`, `/api/health` fronting and old-path redirect.
- `hosts/nixos-gpu-host/vllm/default.nix` — vLLM wrapper/benchmark defaults
  updated to internal port 9001.

## Known limitations / next extensions

- No request queue while switching: clients get 503 and should retry after the
  operation completes.
- No cancellation or timeout retry loop for a failed operation; the UI exposes
  the error and the next Serve/Stop retry is explicit.
- Authentication is the webapp's Authelia + API key; the direct GPU-host ports
  are trusted-LAN. Add local auth if those ports are ever exposed beyond the
  LAN.
- New runtime profiles can use the existing vLLM/Strata adapters by adding
  config, or add a new adapter as described above. A future adapter could add
  runtime-specific settings (parallelism, context, thinking) as profile `env`
  and capability metadata without changing the proxy or UI shell.
