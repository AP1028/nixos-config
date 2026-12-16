# Strata and Qwen3.8-Flash-Next on nixos-gpu-host

`nixos-gpu-host` runs upstream [Strata](https://github.com/Niko1221/Strata)
v0.2.32 with Qwen3.8-Flash-Next on its two RTX 2080 Ti 22 GB cards. The host
module is `hosts/nixos-gpu-host/strata/`; it installs the `run-strata-qwen38`
and `stop-strata-qwen38` wrappers. The runtime is Docker-based, like the vLLM
module next to it, and is not a systemd service. Start it after every boot.

## Why upstream, not a fork

Turing support is in upstream Strata: it was added in v0.1.27 by
[PR #87](https://github.com/Niko1221/Strata/pull/87), and the v0.2.32
`cuda13` engine package advertises `sm_75` among its architectures
(`strata components engine --output json`). `docs/OLDER_GPUS.md` lists RTX 20
as supported with the ready-made engine, with optional `STRATA_BF16_TC=1` and
`STRATA_SELECT_SIMT=1` tuning. The upstream Docker image is therefore enough
for Turing.

The Turing-specific fork [`sergqwer/strata-nvfp4`](https://github.com/sergqwer/strata-nvfp4)
was also evaluated. It is based on upstream 0.2.15, requires a Linux source
build (no prebuilt Linux image), and its Qwen3.8-Flash-Next NVFP4 packs are on
Hugging Face only, not on ModelScope. The upstream image plus the ModelScope
GGUF mirror gave a reproducible, much faster deployment; the fork remains an
option if NVFP4 experts are specifically wanted later.

## Pinned things

| Piece | Pin |
| --- | --- |
| Strata image | `ghcr.io/niko1221/strata:0.2.32-cuda13` |
| Image digest | `sha256:fd373ddaab5b4714d2b2b7788bd1f1286a8147ffba366c911df8d128f1dfdc20` |
| Strata engine | `0.1.81` (CUDA 13; archs `sm_75`, `sm_86`, `sm_89`, `sm_120`) |
| Model | `ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF`, `IQ3_XXS` |
| Model revision (HF) | `ed59f92082b1e93c0e96d60a8b11aab089b52f09` |
| Host GPU | 2× RTX 2080 Ti 22 GB (Turing, `sm_75`) |
| Model context | 128K (Strata's default for this fit) |
| Runtime options | text only, `VISION=off`, `DRAFTING=off` |

## Model weights

Strata reads the two GSQ-RCO GGUF shards from:

```text
/home/tianyixia/models/qwen38-iq3_xxs/Qwen3.8-Flash-Next-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf
/home/tianyixia/models/qwen38-iq3_xxs/Qwen3.8-Flash-Next-GSQ-RCO-IQ3_XXS-00002-of-00002.gguf
```

The files are 47,039,860,096 and 28,800,138,432 bytes. Their SHA-256 checksums:

```text
219ea929900dfa9ef091f3aa473fdba6874b65fcb36526d7d851ac9e95856d15  ...-00001-of-00002.gguf
316b46f3a2dbd68c900f43136ab9449f9dcc3725dfd8c794847c204bc161e113  ...-00002-of-00002.gguf
```

They were fetched from the ModelScope mirror of the ISTA-DASLab repository
because Hugging Face downloads were throttled to a few MB/s from this host.
ModelScope's CDN served at ~60–100 MB/s; switch the host gateway to `.2` for it:

```bash
sudo ./route-gateway.sh 192.168.3.2
mkdir -p /home/tianyixia/models/qwen38-iq3_xxs
cd /home/tianyixia/models/qwen38-iq3_xxs
for f in \
  Qwen3.8-Flash-Next-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf \
  Qwen3.8-Flash-Next-GSQ-RCO-IQ3_XXS-00002-of-00002.gguf; do
  curl -L -C - --retry 5 --retry-delay 5 -o "$f" \
    "https://www.modelscope.cn/models/ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF/resolve/master/IQ3_XXS/$f"
done
sha256sum *.gguf
```

If ModelScope is unavailable, the same files are at Hugging Face under
`ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF` revision
`ed59f92082b1e93c0e96d60a8b11aab089b52f09` (use
`HF_ENDPOINT=https://hf-mirror.com` on gateway `.1`). Set
`HF_HUB_DISABLE_XET=1` if the downloader stalls on a Xet-backed file.

## Docker image and runtime

Pull the image while the host gateway is `.2`:

```bash
docker pull ghcr.io/niko1221/strata:0.2.32-cuda13
```

The image is 6.05 GB on disk. Docker gets both GPUs through the NixOS NVIDIA
CDI spec (`--device nvidia.com/gpu=all`). Manage the container with:

```bash
run-strata-qwen38          # starts the container; refuses if it already exists
stop-strata-qwen38         # stops and removes it (120 s graceful stop)
docker logs -f strata-qwen38
```

The wrapper mounts:

| Host path | Container path | Mode |
| --- | --- | --- |
| `/home/tianyixia/models/qwen38-iq3_xxs` | `/models` | read-only |
| `/home/tianyixia/models/strata-data` | `/data` | read-write (pack, state, logs) |
| `/home/tianyixia/models/strata-api-key` | `/run/secrets/strata-api-key` | read-only |

The API key file is created with a random 48-hex-character key if missing.
Do not commit it. The pre-existing Qwen4 vLLM container uses the same GPUs;
stop it first with `stop-vllm-qwen4`. After a reboot start only the runtime
you want, then restart it with `run-strata-qwen38` or `run-vllm-qwen4`.

The first start took about 96 seconds to prepare the pack and load the model.
On this host Strata splits layers 0–24 on GPU 0 and 25–47 on GPU 1, keeps 85%
of the experts resident, and reported roughly 21 GiB VRAM per card and 81 GiB
of host memory in use while serving.

## API

The container publishes port 8080 on all host interfaces:

```text
Local:  http://127.0.0.1:8080/v1
LAN:    http://192.168.3.200:8080/v1
Model:  qwen3.8-flash-next-iq3_xxs
```

Every request needs the bearer key from
`/home/tianyixia/models/strata-api-key`:

```bash
KEY=$(cat /home/tianyixia/models/strata-api-key)
curl -sS http://127.0.0.1:8080/health
curl -sS -H "Authorization: Bearer $KEY" http://127.0.0.1:8080/v1/models
curl -sS -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
  http://127.0.0.1:8080/v1/chat/completions \
  -d '{"model":"qwen3.8-flash-next-iq3_xxs","messages":[{"role":"user","content":"Say hello."}],"max_tokens":64}'
```

The same key works with the Anthropic-compatible endpoint at
`http://192.168.3.200:8080` (base URL without `/v1`). The key can also be
printed from inside the container:

```bash
docker exec strata-qwen38 strata launch --show-key --preset docker
```

## Benchmark

Measured on 2026-12-16 against the running container with
`temperature: 0`, non-streaming `/v1/chat/completions`, and values reported by
the server's `timings` object. Three independent ~4.5K-token prompts were used
(`cache_n: 0` on each):

| Test | Prompt tokens | Prefill | Decode |
| --- | ---: | ---: | ---: |
| 4K/128, run 1 | 4,488 | 1,238.6 tok/s | 65.2 tok/s |
| 4K/128, run 2 | 4,488 | 1,256.2 tok/s | 66.1 tok/s |
| 4K/128, run 3 | 4,488 | 1,250.9 tok/s | 67.0 tok/s |
| short chat | 60 | 88.6 tok/s | 54.8 tok/s |
| 3-message conversation | 95 | 149.7 tok/s (warm) | 70.2 tok/s |

The test returned `hello from strata` for the short prompt and `42` for the
multi-turn check. The 4K runs generated 128 tokens each and finished with
`finish_reason: length`.

## Notes

- `VISION=off` and `DRAFTING=off` keep the deployment text-only and avoid a
  separate picture-reader or MTP draft download from Hugging Face. The engine
  still uses its built-in suffix drafting; `draft_n` appeared in the timings.
- Upstream's `docs/OLDER_GPUS.md` lists opt-in Turing tuning switches
  `STRATA_BF16_TC=1` (FP16 tensor-core BF16 projections; changes rounding) and
  `STRATA_SELECT_SIMT=1`. They can be passed through the container's
  `STRATA_SET` environment variable after benchmarking; the results above use
  the defaults.
- Known upstream Turing reports (issue #6478 and PR #7710) concern MTP and
  dual-card performance specifically. The multi-turn test here passed with
  MTP disabled.
- The scripts are installed by `./rebuild.sh nixos-gpu-host` from a checkout
  containing `hosts/nixos-gpu-host/strata/`.
