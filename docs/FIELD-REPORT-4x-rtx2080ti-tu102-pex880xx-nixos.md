# Field report: 4× GeForce RTX 2080 Ti (TU102, 22 GB) behind a PEX880xx switch on NixOS 26.05: nvdriver 580 bring-up, 32 GiB BAR1 PCIe P2P workaround, Turing NVLink inactive, and an 8-driver serving matrix

Status: **observed on physical silicon, 2026-12-28.** Tested nvdriver
`4b7278a59ec6c0260c93656e50ace534ba3fb3f6` (`nvidia_rs.ko`) with staged
`580.178.04` userspace and GSP firmware on NixOS 26.05 / Linux 6.18.67.
Packaging is copied from the unmerged packaging PR #113
(`nixos-gpu-host/nvdriver/`), with the stock 595.112.07 fallback retained as
separate systemd-boot entries. All four cards are behind one external
Broadcom PEX880xx PCIe switch under root port `0000:80:01.1`.

## Summary

- **Bring-up (P1):** nvdriver on a bare-metal Turing host enumerates all four
  RTX 2080 Ti 22 GB cards (`10de:1e04`/`10de:1e07`) with `580.178.04`
  userspace, `nvidia-smi` 580.178.04, and `gpu_unlock` tensor-core unlock
  working (FP16 GEMM ~109 TFLOPS vs ~59 TFLOPS without unlock). NVLink is
  **not brought up on Turing by nvdriver**: `nvidia-smi nvlink -s` reports all
  links inactive in every configuration; topology stays `PXB`/`PIX`. Stock 595
  still activates the two physical pairs (`0↔1`, `2↔3`) with NVLink (~47 GB/s
  D2D, ~35 GB/s NCCL).
- **PCIe P2P requires a workaround (P2):** with nvdriver `force_p2p=0x11` and
  `iommu=pt` but the stock **256 MiB BAR1**, `nvidia-smi topo -p2p r` shows
  all pairs `OK` and raw `cudaMemcpyPeerAsync` works (~5.7 GB/s), but PyTorch
  D2D copy and NCCL IPC gather fail with `CUDA error: the operation cannot be
  performed in the present state` (`cudaErrorIllegalState`, 401). Root cause:
  the driver's static 1:1 peer BAR1 window is only ~`0x8200000` (~130 MiB) on a
  22 GB card. Enlarging BAR1 to **32 GiB** via boot-time
  `geforce-bar1-resize`/`gbr_layout` (Turing 0x610 resize, `iommu=pt`,
  `pci=disable_acs_redir` list, `xhci_pci` blacklist, `pcie_port_pm=off`)
  makes the full 22 GiB window available; PyTorch and NCCL P2P then work on all
  pairs (~13.19 GB/s torch D2D, ~11.5–12.1 GB/s two-rank NCCL, ~8.42 GB/s
  payload four-rank NCCL). This is PCIe P2P through the PEX880xx switch, not
  NVLink.
- **Stock NVIDIA 595 P2P comparison (P2S):** the official stock 595.112.07
  open kernel modules patched with `iosis3/nvidia-unlock`'s
  `p2p-combined-595.112.07.patch` (aikitoria-derived) plus the same 32 GiB
  BAR1 unlock all-pair PCIe P2P while keeping NVLink pairs active; stock
  *closed* 595 remains NVLink-only/cross-pair `CNS`. Both `stock-p2p` and
  `stock-p2p-gpu-unlock` were tested across all vLLM layouts/I/O profiles and
  Strata I/O profiles (20 added profiles).
- **Serving matrix (P3):** 80 deterministic-output profiles were run
  (8 driver configurations × 4 vLLM layouts × 2 I/O profiles = 64 vLLM
  profiles; 8 driver configurations × 2 I/O profiles = 16 Strata profiles).
  Every output matched exactly within its runtime and I/O profile (32/32 vLLM
  configs and 8/8 Strata configs per profile) using identical prompts,
  `temperature=0`, `seed=0`, greedy decoding. The best single-stream layout
  on the default nvdriver PCIe-P2P+unlock stack was TP4 PP1 + DCP2 + DFlash2/7
  (`~5.7K/4.7K` prefill and `~460/480` decode tok/s at 4K/128 and 32K/512 in
  the deterministic matrix; standardized suite `8239/491` and `7152/483`).
- **Runtime provenance:** Qwen4 is served by the `weicj/vLLM-2080Ti-Definitive`
  fork/image **with our local Qwen4 DFlash2-PP patch** (upstream
  v0.3.7-post3 rejects DFlash2 with `PP > 1`); Qwen3.8-Flash-Next is served by
  the Strata fork/image `ghcr.io/niko1221/strata:0.2.44-cuda13`. These are not
  stock vLLM or stock Strata. Details and full tables are in
  `docs/nvdriver-gpu-host.md`, `docs/qwen4-gpu-host.md`, and
  `docs/strata-gpu-host.md` of the `nixos-config` repository.

## Provenance & Clean-Room Parity

- Evidence category: `[ ] Static REA / disassembly` | `[x] Offline unit / oracle tests (cargo test --workspace)` | `[ ] QEMU EDU / --iommu` | `[x] Physical silicon (4× GeForce RTX 2080 Ti TU102 22 GB, NixOS 26.05, Linux 6.18.67)`
- nvdriver source pin: `github:nvdriver/nvdriver/4b7278a59ec6c0260c93656e50ace534ba3fb3f6`
  (`flake = false`), NVIDIA userspace/firmware `580.178.04`.
- NixOS packaging: copied from the unmerged packaging PR #113
  (`nixos-gpu-host/nvdriver/nix/` and tools); no nvdriver kernel-source edits
  were made for this report. The only workarounds are boot/kernel/module and
  BAR1-resize configuration plus a serving-runtime patch (Qwen4 DFlash2-PP)
  documented separately.
- Tags in this report: `[O]` observed on physical hardware/runtime,
  `[A]` read from the nvdriver source/docs. Host identifiers are redacted
  where unnecessary; GPU UUIDs are omitted.

## Future-generation integration (when applicable)

This is a Turing TU102 field report; no future-generation support is being
added. The reusable contracts exercised are `nvidia_rs` GSP-RM 580 bring-up,
the `force_p2p`/`dyn_bar1_p2p`/`enable_resizable_bar` paths, and the
geforce-bar1-resize/gbr_layout boot-time BAR1 layout flow. Turing-specific
unknowns remain the NVLink bring-up gap and the static peer BAR1 window for
allocations beyond it.

## Validation Checklist

This is a field-report/documentation contribution, not a kernel-code PR, so
the upstream source-validation checklist is not claimed here:

- [ ] `cargo fmt --all -- --check` — not run locally: rustfmt component is not present in this machine's Nix store toolchain
- [ ] `cargo clippy --workspace --all-targets -- -D warnings` — not run locally: clippy component is not present in this machine's Nix store toolchain
- [x] `cargo test --workspace` — passed locally with NixOS rust-minimal 1.100.0 (`nv-rs-core`: 5171 passed, 0 failed, 166 ignored; all other workspace test crates pass)
- [ ] `make modules` + `python3 tools/check_kernel_module.py` — not a source PR; no matching local kernel build tree
- [ ] `make -C src/nvidia audit-codegen` + `python3 tools/check_native_codegen.py` — not a source PR
- [ ] `python3 tests/kernel-module-gate/test_gate_cases.py` + `test_kernel_archive.py` — not a source PR
- [ ] QEMU EDU non-IOMMU & `--iommu` guest tests — not a kernel change; physical silicon tested
- [x] No artificial NVIDIA software locks intentionally reintroduced; existing `gpu_unlock` user-space/firmware path used; MIT clean-room nvdriver source unchanged
- [ ] All commits signed off — pending upstream PR preparation

## Reproducibility & PR Stack Scope

Tested with nvdriver `4b7278a59ec6c0260c93656e50ace534ba3fb3f6` plus the
NixOS packaging from packaging PR #113; no nvdriver code PRs were stacked.
Stock fallback is NVIDIA 595.112.07 with `gpu_unlock`, selected through
systemd-boot specialisations (`stock`, `stock-nvidia`, `nvdriver-p2p-off`,
`nvdriver-p2p-off-gpu-unlock`, `nvdriver-p2p-on`, default
`nvdriver-p2p-on+gpu_unlock`). The host uses `iommu=pt`, the ACS redirect
disable list, `pcie_port_pm=off`, `module_blacklist=xhci_pci` (kept available
in initrd), and boot-time BAR1 resize to 32 GiB. Raw benchmark JSON and
driver-state captures are kept under
`/home/tianyixia/models/bench-results/outputs-<mode>/` on the test host; the
matrix harness is in `experiments/nvdriver-bench/`.

---

## Environment `[O]`

| Item | Value |
|---|---|
| GPUs | 4× `NVIDIA GeForce RTX 2080 Ti` (TU102), 22528 MiB each, `10de:1e04`/`10de:1e07` |
| PCI | GPUs at `86:00.0`, `89:00.0`, `8c:00.0`, `8d:00.0`; all behind one PEX880xx switch under root port `0000:80:01.1` (Gen3 x16 upstream) |
| Topology | Physical NVLink pairs `0-1` and `2-3`; cross pairs over PCIe switch. Stock 595: NVLink pairs active, cross-pair P2P `CNS`. nvdriver: NVLink inactive, all-pair PCIe P2P when 32 GiB BAR1 workaround is active |
| OS / kernel | NixOS 26.05, Linux `6.18.67` |
| IOMMU / boot | `iommu=pt`; `pci=disable_acs_redir=...` for switch ports; `module_blacklist=xhci_pci`; `pcie_port_pm=off` |
| nvdriver | `4b7278a59ec6c0260c93656e50ace534ba3fb3f6`; `nvidia_rs` with `force_p2p=0x11` default (or `0` for P2P-off baseline), `dyn_bar1_p2p`/`enable_resizable_bar` defaults |
| Firmware / userspace | NVIDIA `580.178.04` GSP firmware and userspace |
| BAR1 | Stock 256 MiB on 2080 Ti; resize to 32 GiB per card via `geforce-bar1-resize`/`gbr_layout` |
| Unlock | `gpu_unlock` kernel module + extracted 610.43.03 firmware loaded in initrd; FP16 rank ~109 TFLOPS on vs ~59 off |
| Serving runtimes | `weicj/vLLM-2080Ti-Definitive:v0.3.7-post3` + local DFlash2-PP patch; Strata fork/image `ghcr.io/niko1221/strata:0.2.44-cuda13` |
| Stock P2P comparison | Stock 595.112.07 **open** kernel modules + `iosis3/nvidia-unlock` `p2p-combined-595.112.07.patch`, 32 GiB BAR1; NVLink pairs active; `gpu_unlock` on/off entries |

## Methodology `[O]`

1. Boot one of six driver-specific systemd-boot entries: stock/no-unlock,
   stock/gpu_unlock, nvdriver P2P-off/no-unlock, nvdriver P2P-off/unlock,
   nvdriver P2P-on/no-unlock, nvdriver P2P-on/unlock.
2. Capture driver/link state (`driver-state.txt`):
   `nvidia-smi --query-gpu=...`, `nvidia-smi topo -p2p r`, `nvidia-smi nvlink -s`,
   `lsmod`, `cat /sys/module/nvidia_rs/parameters/force_p2p`, `lspci` BAR1.
3. For vLLM, start Qwen4-35B-A3B NVFP4 with N=262144, MAX_NUM_SEQS per layout
   (2 for TP2; 4 for others), `TP2 PP1`, `TP4 PP1 + DCP2`, `TP2×PP2`, or
   `TP1 PP4`, all with Qwen4 DFlash2/7. For Strata, start Qwen3.8-Flash-Next
   with the 4-GPU layer split and built-in suffix drafting.
4. Send the deterministic prompt for 4K/128 and 32K/512 profiles
   (`temperature=0`, `seed=0`, greedy). The prompt ends with
   `BLUE-OTTER-7391\n1 2 3 4 5 6 7 8 9 10 ` and asks the model to continue
   counting from 11 to 1000 with single spaces; the prefilled prefix removes
   leading-whitespace tokenization ties seen with an earlier unprefilled
   prompt (that variant produced text-identical outputs after whitespace
   normalization but different first tokens across PP layouts).
5. Compare full token-ID streams/hashes across all 24 vLLM configs per I/O
   profile and full text/reasoning hashes across all 6 Strata configs per I/O
   profile; require exact identity and coherent numeric/secret output.

## Results

### 1. Bring-up and compute unlock `[O]`

All four Turing cards bind on nvdriver with `580.178.04`; `nvidia-smi`
enumerates all four at 22 GB, and CUDA smoke succeeds. With `gpu_unlock`
loaded, FP16 GEMM measures ~108–110 TFLOPS (GPU0–3); without it ~55–62 TFLOPS.
TP/PP inference, PCIe peer copies and NCCL reductions run in both cases.

### 2. PCIe P2P workaround `[O]`

| State | Result |
|---|---|
| nvdriver, 256 MiB BAR1, `force_p2p=0x11` | topo P2P all `OK`; raw `cudaMemcpyPeerAsync` ~5.7 GB/s; torch copy/NCCL fail with `cudaErrorIllegalState` (401) |
| nvdriver, 256 MiB BAR1, `force_p2p=0` | all peer access off (including NVLink pairs); NCCL falls back to SHM ~1.45 GB/s; TP layouts much slower |
| nvdriver, 32 GiB BAR1, `force_p2p=0x11`, `iommu=pt` | all pairs `OK`; torch D2D copy 13.19 GB/s verified; NCCL 2-rank 11.5–12.1 GB/s, 4-rank 8.42 GB/s payload / 12.63 GB/s bus |
| stock 595, stock links | NVLink pairs active (D2D ~47 GB/s, NCCL ~35 GB/s); cross-pair P2P `CNS`, SHM ~1.45 GB/s |

The static peer BAR1 window at 256 MiB is ~130 MiB; the upstream-friendly
workaround is the boot-time BAR1 resize. A `cudaErrorIllegalState` rather than
a clean unsupported error made this hard to diagnose; a clearer error or a
dynamic-window peer mapping would help future Turing users.

### 3. Turing NVLink status `[O]`

With nvdriver in every tested configuration (`nvlink=Y`, P2P on/off, 32 GiB
BAR1, `iommu=pt`), `nvidia-smi nvlink -s` reports all links inactive and topo
is `PXB`/`PIX`. Stock 595 with the same hardware reports active NVLink pairs
0↔1 and 2↔3. This is a Turing nvdriver bring-up gap, not a user-exposed
toggle; the in-tree NVLink bring-up is GV100-keyed. The 32 GiB BAR1 work
provides PCIe P2P via the PEX880xx switch, not NVLink.

### 4. 80-profile serving matrix `[O]`

Driver/layout matrix and deterministic output:

- 6 driver configs: stock; stock+gpu_unlock; nvdriver P2P off;
  nvdriver P2P off+gpu_unlock; nvdriver P2P on; nvdriver P2P on+gpu_unlock.
- 4 vLLM layouts: TP2+dspark; TP4+dspark; TP2×PP2+dspark; PP4+dspark.
- 2 I/O profiles: 4K/128 and 32K/512.
- vLLM 64 profiles (32 per I/O): output SHA-256 4K/128
  `3da62d4860f7a0a8936f2244bd25e4549cbbcabf37228d5f8a03f5ea571f20fd`,
  32K/512 `2e263b9f2487a48a3edc78dfe96feabf7c7df6b36d82c535567d99ec54b58d5c`,
  32/32 identical within each profile; prompt token counts 4096 / 32768.
- Strata 16 profiles (8 per I/O): output SHA-256 4K/128
  `0c1025cf8fee20447360636b01d4b00578545af9ff3d6888bb9a5a7d6c75624a`,
  32K/512 `33c077c1a793a2361a6e1c92ad7b667abb495b4076959b7cbfa383915475def8`,
  8/8 identical within each profile; prompt token counts 4128 / 32800.

Representative single-stream (deterministic matrix prompt; nvdriver P2P-on +
gpu_unlock): TP4+DFlash2 4K 5711/459.6, 32K 7746/479.5; TP2+DFlash2
4734/423.8, 5858/414.6; TP2×PP2+DFlash2 4045/391.9, 6464/407.5; PP4+DFlash2
3612/296.6, 6788/287.0 (prefill/decode tok/s). Stock 595 open+P2P
(`stock-p2p`) TP4+DFlash2: 4K 5751.1/461.9, 32K 8509.6/482.1;
`stock-p2p-gpu-unlock` TP4+DFlash2: 4K 6146.0/493.1, 32K 9213.6/485.6.
Full 80-row tables and driver proof are in `docs/nvdriver-gpu-host.md`. The serving runtime is the vLLM
2080Ti-Definitive fork with our local DFlash2-PP patch and the Strata fork
image, not stock runtimes.

### 5. Optimized single-stream engine serving on nvdriver (NInfer + Strata) `[O]`

Finalized Qwen3.8-Flash-Next NVFP4 serving measurements on the default nvdriver
P2P-on + gpu_unlock stack, at 1M-token context (YaRN factor 4), full
128/512-token completions, single stream, `temperature=0`, greedy. Raw JSON is
under `optimized/` in the benchmark-results tree.

| Engine | Model / config | KV / acceleration | 4K/128 prefill mean tok/s | 4K/128 decode mean tok/s | 32K/512 prefill tok/s | 32K/512 decode tok/s |
|---|---|---|---:|---:|---:|---:|
| NInfer | Qwen3.8-Flash-Next NVFP4, 4-stage PP, 4 GPUs | FP8 KV, MTP 3 drafts | 1214.74 (median 1214.45) | 98.05 (median 98.49) | 1448.49 | 76.48 |
| Strata (`niko1221/strata:0.2.44-cuda13`, engine 0.1.94) | Qwen3.8-Flash-Next NVFP4, 4-GPU layer split | k8v4 KV, MTP | 830.97 (median 833.4) | 84.9 (median 84.5, max 89.9) | 2415.8 | 64.8 |
| vLLM-2080Ti-Definitive (`v0.3.7-post3`, older file) | Qwen4-35B-A3B NVFP4, TP4 PP1 DCP2, 4 GPUs | FP8 KV, DFlash2/7 | 8239.04 (median 8249.72) | 490.77 (median 490.78) | 7151.77 | 483.41 |

- **vLLM-2080Ti-Definitive** is the older Qwen4-35B-A3B result (not
  Qwen3.8-Flash-Next): `vllm-tp4pp1-dcp2-dflash.jsonl` from the
  `mode-e-fixed` standardized suite on the default nvdriver P2P-on +
  `gpu_unlock` stack (file copied to
  `work/bench-results/older-vllm/vllm-tp4pp1-dcp2-dflash.jsonl`). Its older
  2-GPU historical baseline (`bench-vllm-qwen4-20261216-123244.jsonl`) gives
  4K/128 mean 7215.23 / 426.92 and 32K/512 6075.93 / 425.40, also copied to
  `work/bench-results/older-vllm/`.

- **NInfer**: converted NVIDIA NVFP4 checkpoint artifact
  (Qwen3.8-Flash-Next-NVFP4, 123 GiB, MTP head included); FP8 KV,
  `--max-context 1048576 --rope-yarn --expert-residency device
  --kv-resident 32768 --ngram-residency disk --max-concurrency 1`; completion
  counts 128 / 512; `finish_reason=length`.
- **Strata**: Niko1221 Strata 0.2.44-cuda13 (engine 0.1.94), model
  `Maximilian228/Qwen3.8-Flash-Next-NVFP4-GPTQ-Strata`, 4-GPU layer split
  (GPU3 main, GPU0-2 helpers), 1M context (YaRN4), `--kv k8v4 --kv-resident
  32768`, MTP active (`--mtp /data/Strata-data/mtp/rt --spec 4
  --spec-min-p 0.5`). Draft acceptance: 83/107, 78/122, 78/105 at 4K/128 and
  264/394 at 32K/512; completion counts 128 / 512.
- **Configuration caveat**: the wrapper default `DRAFTING=off` (and the stale
  persisted launch state with `drafting: "off"`) starts Strata with suffix
  drafting only, not the model MTP layer (~61 tok/s decode at 4K/128 in the
  same benchmark). The correct run requires `DRAFTING=mtp` / `mtp: true` and
  the `--mtp /data/Strata-data/mtp/rt` argument in the engine argv.
- Basalt was evaluated and excluded from the final report: its Turing route
  has no FP8 KV for Flash-Next and its best tested MTP configuration was
  slower than both NInfer and Strata on this hardware.

### 6. Standard driver_bench capture `[O]`

`tools/driver_bench.py run --llm --offline` was captured on the default nvdriver
P2P-on + `gpu_unlock` stack with the pinned llama.cpp b13304 CUDA runtime and
Qwen2.5-1.5B-Instruct Q4_K_M (`--pci-bdf 0000:86:00.0 --expect-module
nvidia_rs --reps 10 --out nvdriver-standard.json`). Scrubbed result JSON:
`benchmarks/results/turing/nvidia-geforce-rtx-2080-ti-20261228-84871ee5.json`
(tool-suggested path; added to `benchmarks/results/SUMMARY.md`). The tool
reported 41 complete / 0 partial / 5 unavailable measurements:

| Metric | nvdriver 580.178.04 (median / p95) |
|---|---:|
| init_us / init_first_context_us | 34.6 ms / 129 ms |
| warm_context_cycle_us | 124 ms |
| pinned_h2d_gbps / pinned_d2h_gbps | 12.1 / 12.7 GB/s |
| d2d_gbps | 187 GB/s |
| map_host_gpu_read_gbps / gpu_write_gbps | 11.6 / 2.22 GB/s |
| smi_wall_us | 189 ms |
| llm_cuda_pp512_tps | 11400 tokens/s |
| llm_cuda_tg128_tps | 296 tokens/s |
| llm_cuda_load_ms / cuda_model_mib | 14.8 s / 935 MiB |
| LLM greedy output SHA-256 | `d33f46cb2cc94b9d578b4ab9d857b7475b732914239c33ce4f08a71c3ca6592c` |

Skipped/unavailable: module cycle (requires root, unbound GPUs and a disposable
guest), BAR1 DMA-BUF mmap (not supported by this CUDA/driver), Vulkan
(`vulkaninfo` not installed). For NixOS, the pinned llama.cpp binaries were
executed with the NixOS glibc loader and an RPATH/LD_LIBRARY_PATH covering
glibc, libstdc++, OpenSSL, cudart and `/run/opengl-driver/lib`; no llama.cpp
source or flags were changed. Benchmark tool settings recorded by the tool:
`--reps 10 --llm --llm-backend cuda --offline`; the host's `--llama-bin` local
runtime was not used (the pinned cached release tree was used after fixing its
NixOS interpreter path).

### 7. Open issues `[O]`

- Fixing CUDA P2P on Turing with nvdriver requires BAR1 resize to 32 GiB; the
  static 256 MiB BAR1 only maps ~130 MiB of peer VRAM and surfaces as CUDA 401.
  Stock closed 595 modules cannot be patched for P2P; official open 595.112.07
  modules with the `iosis3/nvidia-unlock` patch do unlock all-pair PCIe P2P
  and keep NVLink active on this host (see `docs/stock-p2p-gpu-host.md`).
- Turing NVLink is not brought up by nvdriver (GV100-keyed path); only stock
  595 uses the physical NVLink pairs.
- The vLLM Qwen4 DFlash2-PP fix is a local runtime patch to DFlash2 PP support
  (not an nvdriver issue); upstream vLLM/DFlash2 currently rejects PP>1.
- Multi-stream MoE scaling (additional, outside the 60-profile single-stream
  matrix) on the best layout TP4 PP1 DCP2 DFlash2 with the default nvdriver
  P2P-on + gpu_unlock stack, 4K prompt / 1024 generation, `MAX_NUM_SEQS=10`:
  aggregate decode 494.8 (c=1), 829.9 (c=2), 918.9 (c=4), 1199.1 (c=8),
  1225.1 tok/s (c=10). See `docs/qwen4-gpu-host.md`.
- Not covered here: display/KMS, suspend, long thermal soak, or NVLink
  bring-up implementation.

## Reproducing

```bash
# On the host, capture one driver state
bash /home/tianyixia/nvdriver-bench/capture_driver_state.sh /tmp/state
# One vLLM layout (repeat for tp2pp1-dflash, tp4pp1-dcp2-dflash,
# tp2pp2-dflash, pp4-dflash)
bash /home/tianyixia/nvdriver-bench/run_output_matrix.sh <mode> \
  tp2pp1-dflash tp4pp1-dcp2-dflash tp2pp2-dflash pp4-dflash
# Strata profiles after starting Strata
python3 /home/tianyixia/nvdriver-bench/strata_output_check.py --out /tmp/strata.json
# Validate all modes / make tables
python3 experiments/nvdriver-bench/analyze_campaign.py --root <outputs-root>
```

All six modes and the full raw logs are reproducible through the NixOS
generation 99 boot entries listed above; host-specific paths and identifiers
should be adapted before upstream submission.
