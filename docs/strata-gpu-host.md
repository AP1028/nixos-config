# Strata and Qwen3.8-Flash-Next on nixos-gpu-host

`nixos-gpu-host` runs the Strata fork/image used for this deployment
(`ghcr.io/niko1221/strata:0.2.44-cuda13`, repository
[Niko1221/Strata](https://github.com/Niko1221/Strata), not stock/unmodified
Strata) with Qwen3.8-Flash-Next **NVFP4** across all four RTX 2080 Ti 22 GB
cards (layer-split; main GPU3, helpers GPU0-2) at a 1M-token context. The host module is `hosts/nixos-gpu-host/strata/`; it
installs the `run-strata-qwen38` and `stop-strata-qwen38` wrappers. The runtime
is Docker-based, like the vLLM module next to it, and is managed by
`model-control` (`hosts/nixos-gpu-host/model-control/`). The control service
auto-starts the desired profile at boot and fronts it behind the unified API
on port 8001; the wrappers remain available for recovery and standalone use.
The current default driver is nvdriver 580.178.04 + `gpu_unlock` + a 32 GiB
BAR1 layout (see [nvdriver-gpu-host.md](nvdriver-gpu-host.md)).

## Runtime provenance: Strata fork, not stock Strata

The deployment uses the Strata fork/image (`ghcr.io/niko1221/strata:0.2.44-cuda13`,
repository `Niko1221/Strata`) — not stock/unmodified Strata. The paired Qwen4
vLLM runtime is likewise the `weicj/vLLM-2080Ti-Definitive` fork/image (with
our local Qwen4 DFlash2-PP patch), not stock vLLM.

Turing support is present in this Strata v0.2.44 `cuda13` build: the engine
package advertises `sm_75` among its architectures
(`strata components engine --output json`). `docs/OLDER_GPUS.md` lists RTX 20
as supported with the ready-made engine, with optional `STRATA_BF16_TC=1` and
`STRATA_SELECT_SIMT=1` tuning. The separate
[`sergqwer/strata-nvfp4`](https://github.com/sergqwer/strata-nvfp4) fork was
evaluated but is not used; this deployment uses the `niko1221` Strata image
pinned above with no source build.

## Pinned things

| Piece | Pin |
| --- | --- |
| Strata image | `ghcr.io/niko1221/strata:0.2.44-cuda13` |
| Image digest | `sha256:c6a2b2c6eb7f17d853a7995134919591e33f4783f224986b9dd2ad866462cc47` |
| Strata engine | `0.1.94` (CUDA 13; archs `sm_75`, `sm_86`, `sm_89`, `sm_120`) |
| Model | `Maximilian228/Qwen3.8-Flash-Next-NVFP4-GPTQ-Strata` (NVFP4 GPTQ) |
| Model revision (HF) | `640a1db97446ddd5e89d2b70ecd0297987192c93` |
| Host GPU | 4× RTX 2080 Ti 22 GB (Turing, `sm_75`), two NVLink pairs + PCIe switch |
| Model context | 1M tokens (YaRN factor 4; trained at 256K; Strata flags 1M as experimental) |
| Runtime options | text profile `VISION=off`; vision profile `VISION=cpu`; `DRAFTING=off`, `PARALLEL=1`, MTP off; `GPU_ROLES=0=helper,1=helper,2=helper,3=main` |
| Serving memory | ~85 GiB Docker memory at idle; ~20 GiB VRAM per GPU |

The model is the ready-made NVFP4 pack that Strata installs for family
`nvfp4`, model `NVFP4`. It is 128 GB and consists of 12 required files.

## Model weights and preparation

The model files live in Strata's own data folder:

```text
/home/tianyixia/.model/strata/data/Strata-data/models/Maximilian228--Qwen3.8-Flash-Next-NVFP4-GPTQ-Strata/
```

They are hardlinks (same filesystem) from the host clone:

```text
/home/tianyixia/Qwen3.8-Flash-Next-NVFP4-GPTQ-Strata/
```

The clone came from
`https://atomgit.com/hf_mirrors/Maximilian228/Qwen3.8-Flash-Next-NVFP4-GPTQ-Strata.git`;
its HEAD (`9b70ad3...`) is newer than the pinned Strata revision
`640a1db97446ddd5e89d2b70ecd0297987192c93`, but the required files are
identical between those revisions. All 12 required files matched their pinned
sizes and SHA-256 values. The full checksum list is saved at
`/home/tianyixia/model-workspace/misc/nvfp4-sha256.txt`; the required files and their
checksums are:

```text
974df6dcefcae85e3fd2c19fcc12eeaacaadde8261ab732d5af5af6ce2e25a7a  pack/dense.bin
325e5e0d85c262a8d8278daf73b20696ec877d9a3ff584e57391fa69ad10bc64  pack/experts.bin
f62dc71e1c74a72794db54d3917bc71131cc6eae6f3dcdc3fdada48ff70f93ab  pack/index.txt
615f655fb28bf60b243664860b135710bf4177b111c6be89073e780a35de1018  pack/native_experts.txt
c3cf9e34abf4f9e36c2d72165aa9c132d3e2a725b6c2586aaa3a8af9d7a81041  pack/tokenizer/chat_template.jinja
080cf95432173729d160346b7882bd2a644b07f7a3813a3eb73f4e66787bfde9  pack/tokenizer/merges.txt
5088c8c298fc06af8382ddb3b76c888703ac2634e82263b97eedcc2ad202738b  pack/tokenizer/token_type.json
87be2ac47d8bc7393b7435df6ccd276740019a393941a2585d5edce59f450c54  pack/tokenizer/tokenizer.json
4ba64f0332abcfb0b600b7df1537d1e836e68009d5fb7cdb77339738dc6365c4  pack/tokenizer/vocab.json
abdf74336b53d8f7ca3d99947f1eac8f19b8a544966750127cb61e561b127e3b  qwen-nvfp4-gptq-dense.gguf
37f89b8ce5a3425932763257c40229ec02723ad2ab14b4bbfc26a486f4725c9c  ple-fp8.gguf
386203af9070c7b43acb24ded8922876721d97bbad1a709b25cb49d694a7f51d  token-embd-bf16.gguf
```

The large files are `pack/experts.bin` (67.95 GB), `ple-fp8.gguf` (51.2 GB),
`qwen-nvfp4-gptq-dense.gguf` (5.99 GB), `pack/dense.bin` (1.54 GB), and
`token-embd-bf16.gguf` (1.27 GB). The repository's `mtp/` directory and its
metadata files are not used.

### Hardlink and mark the files

To place the pack in Strata's folder without copying 128 GB:

```bash
SRC=/home/tianyixia/Qwen3.8-Flash-Next-NVFP4-GPTQ-Strata
DST=/home/tianyixia/.model/strata/data/Strata-data/models/Maximilian228--Qwen3.8-Flash-Next-NVFP4-GPTQ-Strata
mkdir -p "$DST/pack/tokenizer"
for rel in \
  pack/dense.bin pack/experts.bin pack/index.txt pack/native_experts.txt \
  pack/tokenizer/chat_template.jinja pack/tokenizer/merges.txt \
  pack/tokenizer/token_type.json pack/tokenizer/tokenizer.json \
  pack/tokenizer/vocab.json qwen-nvfp4-gptq-dense.gguf \
  ple-fp8.gguf token-embd-bf16.gguf; do
  ln "$SRC/$rel" "$DST/$rel" 2>/dev/null || cp -p "$SRC/$rel" "$DST/$rel"
done
```

Strata's setup also expects a finish marker next to each file (this is what
`ready_verified()` checks). Each marker is the line `sha256 <hash>` from the
table above, for example:

```bash
printf 'sha256 %s\n' 37f89b8ce5a3425932763257c40229ec02723ad2ab14b4bbfc26a486f4725c9c \
  > "$DST/ple-fp8.gguf.done"
```

### First-time setup (workaround for upstream MTP fetch)

The initial installation was written directly by `setup.py`, not by the normal
container entrypoint. Upstream v0.2.44's launcher was verified with this
`family nvfp4` setup; the wrapper still refuses to start until
`install/strata-nvfp4-nvfp4.json` exists, and the configs are regenerated with
`--gpu-roles 0=helper,1=helper,2=helper,3=main` for the four-GPU host.

`setup.py` must be run with the installer environment (`STRATA_CONTROL_INSTALL=1`
and `STRATA_INSTALL_DIR=/data/install`), otherwise it tries to install Python
packages and fails because the bundled interpreter has no `pip`:

```bash
docker run --rm --device nvidia.com/gpu=all --ulimit memlock=-1:-1 --shm-size 2g \
  -e STRATA_CONTROL_INSTALL=1 -e STRATA_INSTALL_DIR=/data/install \
  -e PYTHONNOUSERSITE=1 \
  -v /home/tianyixia/.model/strata/data:/data \
  --entrypoint /opt/strata/terminal/python/bin/python3 \
  ghcr.io/niko1221/strata:0.2.44-cuda13 \
  /opt/strata/terminal/setup.py --yes --no-start --family nvfp4 --model NVFP4 \
  --context 1048576 --vision no --mtp off --drafter off --parallel 1 \
  --gpu-roles 0=helper,1=helper,2=helper,3=main \
  --data-dir /data/Strata-data
```

Note that `setup.py` takes `--vision no`, not `off` (the container entrypoint
maps `VISION=off` itself). This creates:

```text
/home/tianyixia/.model/strata/data/install/strata-nvfp4-nvfp4.json
/home/tianyixia/.model/strata/data/install/run-nvfp4-nvfp4.sh
```

and records `mtp: false`, `parallel: 1`, all four GPUs with automatic layer
splitting, `--max-context 1048576`, `--rope-scaling yarn --rope-scale 4`, 8-bit
KV cache, KV streaming, and no `--ple-io ram`. No MTP draft layer is fetched.

## Docker image and runtime

Pull the image while the host gateway is `.2`:

```bash
docker pull ghcr.io/niko1221/strata:0.2.44-cuda13
```

The image is 6.05 GB on disk. Docker gets all four GPUs through the NixOS NVIDIA
CDI spec (`--device nvidia.com/gpu=all`). Manage the container with:

```bash
run-strata-qwen38          # starts the container; refuses if it already exists
stop-strata-qwen38         # stops and removes it (120 s graceful stop)
docker logs -f strata-qwen38
```

The wrapper mounts:

| Host path | Container path | Mode |
| --- | --- | --- |
| `/home/tianyixia/.model/strata/data` | `/data` | read-write (model, pack, state, logs) |
| `/home/tianyixia/.model/strata/api-key` | `/run/secrets/strata-api-key` | read-only |

The model files are inside the data directory, so there is no separate
`/models` mount for this deployment. The API key file is created with a random
48-hex-character key if missing. Do not commit it. The pre-existing Qwen4 vLLM
container uses the same GPUs; stop it first with `stop-vllm-qwen4`. After a
reboot start only the runtime you want, then restart it with
`run-strata-qwen38` or `run-vllm-qwen4`.

The wrapper launches with `FAMILY=nvfp4`, `MODEL=NVFP4`,
`VISION=${STRATA_VISION:-off}`, `DRAFTING=${STRATA_DRAFTING:-mtp}`, `CONTEXT=1m`, `PARALLEL=1`,
`GPU_ROLES=0=helper,1=helper,2=helper,3=main`, and `STRATA_PLE_AUTO_RAM=0`.
The last variable makes the engine read the 51.2 GB
PLE table directly instead of letting the residency policy lock it in RAM and
later release it when the expert arena needs the memory. Before starting the
container the wrapper syncs and drops the Linux page cache when it has root or
passwordless sudo; a previous run leaves model pages cached, and with only
about 50 GiB available then, the 63 GiB expert arena stalled for minutes during
allocation. With clean caches the wrapper load took about 90 seconds (the
first successful load without the cache drop took about 150 seconds). On this
host Strata splits the layers automatically across GPUs 0–3, with GPU3 as the
main GPU and GPUs 0–2 as helpers, and streams the KV cache with
`--kv-resident 32768`. While serving, Docker uses about 85 GiB of
host memory and each GPU uses about 20 GiB of VRAM; after a 30K-token request
the container's memory figure rose to about 99 GiB while the host still had
about 36 GiB available.

### Vision profile (CPU encoder)

The control panel exposes a second Strata profile,
`qwen3.8-flash-next-nvfp4-vision-strata`, with the same 128 GB NVFP4 model and 1M
context but Strata's vision encoder enabled on the CPU. It uses a separate
data directory, `/home/tianyixia/.model/strata/vision-data`, so the text-only
and vision run configs do not overwrite each other. The model files in that
directory are hardlinks to the same files (no extra disk space); the only new
payload is the 0.9 GB `mmproj-Qwen3.8-Flash-Next-BF16.gguf` encoder.

The vision config was regenerated for the four-GPU configuration:

```bash
docker run --rm --device nvidia.com/gpu=all --ulimit memlock=-1:-1 --shm-size 2g \
  -e STRATA_CONTROL_INSTALL=1 -e STRATA_INSTALL_DIR=/data/install \
  -e PYTHONNOUSERSITE=1 \
  -v /home/tianyixia/.model/strata/vision-data:/data \
  --entrypoint /opt/strata/terminal/python/bin/python3 \
  ghcr.io/niko1221/strata:0.2.44-cuda13 \
  /opt/strata/terminal/setup.py --yes --no-start --family nvfp4 --model NVFP4 \
  --context 1048576 --vision cpu --mtp off --drafter off --parallel 1 \
  --gpu-roles 0=helper,1=helper,2=helper,3=main \
  --data-dir /data/Strata-data
```

This writes `install/strata-nvfp4-nvfp4.json` with the four-GPU layer split
(`gpu: [0,1,2,3]`, `gpu_roles: {0: helper, 1: helper, 2: helper, 3: main}`)
and a `vision` section
(`gpu: false`, `max_tokens: 300`, `threads: 16`) and appends `--vision` to the
engine arguments. The wrapper selects it through profile env:
`STRATA_VISION=cpu` and `STRATA_DATA_DIR=/home/tianyixia/.model/strata/vision-data`.
The control profile advertises `qwen3.8-flash-next-nvfp4-vision-strata` and maps that
public id to the backend's `qwen3.8-flash-next-nvfp4-nvfp4` through
`backend_model` in model-control.

### Uncensored Qwen3.8-Flash-Next group

The `Qwen3.8-Flash-Next Uncensored` group mirrors the stock Strata profiles with
the OrcaRouter uncensored/tuned NVFP4 GPTQ Strata pack from
`Maximilian228/OrcaRouter-Qwen3.8-Flash-Next-Uncensored-NVFP4-GPTQ-Strata`,
stored under
`/home/tianyixia/.model/strata/data/Strata-data/models/Maximilian228/OrcaRouter-Qwen3.8-Flash-Next-Uncensored-NVFP4-GPTQ-Strata`
(dense file `orca-nvfp4-dense.gguf`). The text profile uses
`install/strata-nvfp4-uncensored.json` (MTP, k8v4 KV, 1M context, four-GPU
layer split) and advertises `qwen3.8-flash-next-uncensored-nvfp4-strata`; the
vision profile uses `install/strata-nvfp4-uncensored-vision.json` (CPU vision,
int8 KV, 1M context) and advertises
`qwen3.8-flash-next-uncensored-nvfp4-vision-strata`. The wrapper selects these
paths through the `STRATA_CONFIG_REL`, `STRATA_MODEL_DIR`, and
`STRATA_DENSE_FILE` environment overrides. The stock model's
`mmproj-Qwen3.8-Flash-Next-BF16.gguf` is hardlinked into the shared data
directory for the uncensored vision config.

The host has 48 threads (AMD EPYC 7F72), 125 GiB RAM and only ~1.3 GiB free VRAM
per GPU while serving, so CPU vision is the appropriate reader here. A test
image with the text `VISION TEST 42` and a red circle was encoded and read
correctly through `/v1/chat/completions` on the vision profile; the request
completed in about 4 seconds including generation. Keep the profile at
`PARALLEL=1`; there is no swap and the 1M context already uses most of the
host's RAM headroom.

## API

The container publishes port 8080 on all host interfaces:

```text
Local:  http://127.0.0.1:8080/v1
LAN:    http://192.168.3.200:8080/v1
Model:  qwen3.8-flash-next-nvfp4-nvfp4
```

Every request needs the bearer key from
`/home/tianyixia/.model/strata/api-key`:

```bash
KEY=$(cat /home/tianyixia/.model/strata/api-key)
curl -sS http://127.0.0.1:8080/health
curl -sS -H "Authorization: Bearer $KEY" http://127.0.0.1:8080/v1/models
curl -sS -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
  http://127.0.0.1:8080/v1/chat/completions \
  -d '{"model":"qwen3.8-flash-next-nvfp4-nvfp4","messages":[{"role":"user","content":"Say hello."}],"max_tokens":64}'
```

The same key works with the Anthropic-compatible endpoint at
`http://192.168.3.200:8080` (base URL without `/v1`). The key can also be
printed from inside the container:

```bash
docker exec strata-qwen38 strata launch --show-key --preset docker
```

`/health` reports `max_context: 1048576` and the model id above. This model
returns a `reasoning_content` field alongside `content`; small `max_tokens`
limits can be consumed by reasoning while `content` is empty.

In normal operation, use the unified endpoint (`/api/v1/` through
`nixos-webapp-vm`, or the nginx TLS port 8001 on the GPU host) rather than
port 8080 directly. `model-control` probes this runtime at
`http://127.0.0.1:8080/health`, injects the bearer key from
`/home/tianyixia/.model/strata/api-key` for proxied requests, and shows its
container logs in the control panel. The old vLLM control URL redirects to
`/private/model-control/`.

## 4-GPU benchmark (2026-12-27)

Measured with `strata_bench.py` (3× 4K/128 with unique cold prompts and one
32K/512 request) against the 4-GPU text profile (`PARALLEL=1`,
`VISION=off`, 1M context, layer split main GPU3 + helpers GPU0-2) on
v0.2.44-cuda13. Results are tok/s; mode E is the current default
nvdriver 580.178.04 + `gpu_unlock` + 32 GiB BAR1 all-pair P2P stack. The full
mode definitions and vLLM comparisons are in
[nvdriver-gpu-host.md](nvdriver-gpu-host.md).

| Mode | 4K/128 prefill mean (median) | 4K/128 decode mean (median) | 32K/512 prefill / decode |
| --- | ---: | ---: | ---: |
| A stock 595 + unlock | 883.77 (887.1) | 66.67 (70.2) | 2587.6 / 50.9 |
| B stock 595, no unlock | 831.47 (832.6) | 55.60 (56.3) | 2405.2 / 65.8 |
| C nvdriver, P2P off | 912.37 (911.9) | 60.13 (57.8) | 2760.7 / 50.9 |
| D nvdriver, no unlock, P2P off | 851.00 (849.3) | 58.87 (53.1) | 2524.5 / 51.2 |
| E nvdriver + unlock + P2P | **909.33 (907.7)** | **63.07 (66.9)** | **2760.2 / 51.1** |

Strata's layer-split pipeline is not all-to-all-communication bound like TP4
vLLM: enabling P2P brings Strata from mode C to roughly stock-A performance
(4K decode mean 63.1 vs 60.1, median 66.9 vs 57.8; 32K prefill/decode
essentially unchanged). The 4-GPU configuration is still required to fit the
1M-context model across four 22 GB cards (~20 GiB VRAM per card).

## 8-driver × 2-profile deterministic matrix (2026-12-28)

Eight driver configurations × 2 I/O profiles = 16 Strata profiles, all with
built-in suffix drafting active (`draft_n` > 0), `enable_thinking=false`,
`temperature=0`, `seed=0` and identical prompts per profile. All 8 outputs
per I/O profile matched exactly (SHA-256 `0c1025cf8fee...` for 4K/128 and
`33c077c1a793...` for 32K/512). The added drivers are `stock-p2p` and
`stock-p2p-gpu-unlock` (stock 595 open modules patched for PCIe P2P, 32 GiB
BAR1; NVLink pairs remain active). Full vLLM matrix and cross-driver
validation are in [nvdriver-gpu-host.md](nvdriver-gpu-host.md#full-80-profile-matrix-results-2026-12-28).

### Strata (built-in suffix drafting, 2 I/O profiles x 8 drivers)

Built-in suffix drafting active (`--spec 4`); `enable_thinking: false`, `temperature=0`, `seed=0`; identical deterministic prompts.

| Driver config | I/O profile | Prefill tok/s | Decode tok/s | Completion tokens | Draft/Accepted | Content chars | Out SHA | Secret |
|---|---|---:|---:|---:|---|---:|---|---|
| stock | 4K/128 | 828.1 | 51.3 | 128 | 22/7 | 134 | 0c1025cf8fee | True |
| stock | 32K/512 | 2453.6 | 47.8 | 512 | 45/6 | 518 | 33c077c1a793 | True |
| stock + gpu_unlock | 4K/128 | 865.8 | 51.3 | 128 | 22/7 | 134 | 0c1025cf8fee | True |
| stock + gpu_unlock | 32K/512 | 2686.2 | 47.7 | 512 | 45/6 | 518 | 33c077c1a793 | True |
| nvdriver P2P off | 4K/128 | 844.5 | 51.5 | 128 | 22/7 | 134 | 0c1025cf8fee | True |
| nvdriver P2P off | 32K/512 | 2581.0 | 47.8 | 512 | 45/6 | 518 | 33c077c1a793 | True |
| nvdriver P2P off + gpu_unlock | 4K/128 | 890.3 | 51.3 | 128 | 22/7 | 134 | 0c1025cf8fee | True |
| nvdriver P2P off + gpu_unlock | 32K/512 | 2827.4 | 47.6 | 512 | 51/7 | 518 | 33c077c1a793 | True |
| nvdriver P2P on | 4K/128 | 833.8 | 51.3 | 128 | 22/7 | 134 | 0c1025cf8fee | True |
| nvdriver P2P on | 32K/512 | 2580.3 | 47.8 | 512 | 45/6 | 518 | 33c077c1a793 | True |
| nvdriver P2P on + gpu_unlock | 4K/128 | 899.8 | 51.4 | 128 | 22/7 | 134 | 0c1025cf8fee | True |
| nvdriver P2P on + gpu_unlock | 32K/512 | 2824.0 | 47.7 | 512 | 45/6 | 518 | 33c077c1a793 | True |
| stock + PCIe P2P | 4K/128 | 822.7 | 51.3 | 128 | 22/7 | 134 | 0c1025cf8fee | True |
| stock + PCIe P2P | 32K/512 | 2471.2 | 47.6 | 512 | 51/7 | 518 | 33c077c1a793 | True |
| stock + PCIe P2P + gpu_unlock | 4K/128 | 871.3 | 51.2 | 128 | 22/7 | 134 | 0c1025cf8fee | True |
| stock + PCIe P2P + gpu_unlock | 32K/512 | 2644.9 | 47.7 | 512 | 51/7 | 518 | 33c077c1a793 | True |

#### Strata 4K/128 output validation
- all available configs identical: 8/8; prompt tokens: stock=4128, stock-gpu-unlock=4128, nvdriver-p2p-off=4128, nvdriver-p2p-off-gpu-unlock=4128, nvdriver-p2p-on=4128, nvdriver-p2p-on-gpu-unlock=4128, stock-p2p=4128, stock-p2p-gpu-unlock=4128

#### Strata 32K/512 output validation
- all available configs identical: 8/8; prompt tokens: stock=32800, stock-gpu-unlock=32800, nvdriver-p2p-off=32800, nvdriver-p2p-off-gpu-unlock=32800, nvdriver-p2p-on=32800, nvdriver-p2p-on-gpu-unlock=32800, stock-p2p=32800, stock-p2p-gpu-unlock=32800

### Validation summary

ALL CHECKS PASSED: **True**

## Historical 2-GPU benchmark (2026-12-16)

The table below was measured on the earlier 2-GPU configuration; the
2026-12-27 upgrade regenerated both run configs for a four-GPU layer split
(main GPU3, helpers GPU0-2). Both the text and vision profiles were verified
to load with ~20 GiB VRAM on each GPU through model-control; the vision
profile answered a red-circle test image through the unified API. The
current four-GPU benchmark is in the section above.

Measured on 2026-12-16 against the running NVFP4 container with `PARALLEL=1`,
`temperature: 0`, non-streaming `/v1/chat/completions`, and values reported by
the server's `timings` object. The three 4.5K prompts were independent
(`cache_n: 0` on each); short-chat and multi-turn prompts were unique cold
requests as well.

| Test | Prompt tokens | Prefill | Decode | Generated |
| --- | ---: | ---: | ---: | ---: |
| 4K/128, run 1 | 4,460 | 705.3 tok/s | 33.9 tok/s | 128 tokens |
| 4K/128, run 2 | 4,460 | 775.7 tok/s | 33.5 tok/s | 128 tokens |
| 4K/128, run 3 | 4,460 | 777.3 tok/s | 42.0 tok/s | 128 tokens |
| short chat | 66 | 61.3 tok/s | 58.6 tok/s | 43 tokens |
| 3-message conversation | 100 | 63.1 tok/s | 41.4 tok/s | 49 tokens |
| 32K context check | 30,898 | 1,675.3 tok/s | 63.3 tok/s | 32 tokens |

The short-chat test returned `hello from strata`; the multi-turn test returned
`43`. The three 4K runs and the 32K check reached `finish_reason: length` at
their token caps. The 32K request completed in 19.0 seconds wall time with
`cache_n: 0`. A 1M-token prompt was not run; `max_context` is 1,048,576, the
32K request exercised the long-context path, and the 1M setting is recorded in
the run config.

Raw timing objects are saved on the host:

```text
/home/tianyixia/.model/strata/bench-nvfp4-qwen38-1m-20261216-161311.json
/home/tianyixia/.model/strata/bench-nvfp4-qwen38-1m-cold.json
/home/tianyixia/.model/strata/bench-nvfp4-qwen38-1m-32k.json
```

For comparison, the earlier IQ3_XXS deployment at 128K measured about 1,250
tok/s prefill and 65–67 tok/s decode on 4.5K prompts.

## Notes

- `VISION=off` and `DRAFTING=off` keep the deployment text-only and avoid
  separate picture-reader or MTP draft downloads. The engine still uses its
  built-in suffix drafting (`--spec 4` in the generated args; `draft_n` appears
  in timings).
- The NVFP4 setup keeps the 51.2 GB PLE table out of RAM; the generated run
  config has `--ple-gguf` and no `--ple-io ram`. Under memory pressure the
  engine's residency policy can nevertheless try `--ple-io ram` first and
  release it after the expert arena cannot fit, so the wrapper explicitly sets
  `STRATA_PLE_AUTO_RAM=0` (the engine log then shows `PLE direct read probe`).
  With 1M context and `PARALLEL=1`, KV streaming reserves 14.4 GB in RAM and
  one slot's KV fits without the slot-count warning seen with `PARALLEL=2`.
- If the launcher refuses to start with "The saved launch at
  `/data/state/strata/launch/docker.json` belongs to qwen3.8-flash-next-iq3_xxs,
  not ...", remove the old launch state and preset before starting the new
  model:
  `rm -f /home/tianyixia/.model/strata/data/state/strata/launch/docker.json
  /home/tianyixia/.model/strata/data/config/strata/launch-presets/docker.json`.
  The old IQ3_XXS model files and `install/strata-iq3_xxs.json` remain on the
  host but are no longer used by the wrapper.
- Upstream's `docs/OLDER_GPUS.md` lists opt-in Turing tuning switches
  `STRATA_BF16_TC=1` (FP16 tensor-core BF16 projections; changes rounding) and
  `STRATA_SELECT_SIMT=1`. They can be passed through the container's
  `STRATA_SET` environment after benchmarking; the results above use the
  defaults.
- The scripts are installed by `./rebuild.sh nixos-gpu-host` from a checkout
  containing `hosts/nixos-gpu-host/strata/`.
