# nvdriver, CUDA P2P, and driver benchmarks on nixos-gpu-host

`nixos-gpu-host` runs the clean-room [nvdriver](https://github.com/nvdriver/nvdriver)
kernel driver (`nvidia_rs.ko`) with NVIDIA 580.178.04 userspace, the
`gpu_unlock` tensor-core unlock, and a boot-time 32 GiB BAR1 resize for CUDA
P2P through the Broadcom PEX880xx PCIe switch. The previous stock
NVIDIA 595.112.07 + `gpu_unlock` stack remains available as a named
systemd-boot entry, `NixOS (stock-nvidia)`.

This runbook records the configuration that makes all-to-all CUDA/NCCL P2P
work on these four Turing cards, the measurements that led to it, and the
exact failure reported for nvdriver when BAR1 was left at its stock 256 MiB.

## Why P2P needed extra work

The four RTX 2080 Ti 22 GB cards (`10de:1e07` / `10de:1e04`, TU102) sit behind
one external PEX880xx switch under root port `0000:80:01.1`:

- GPU 0 at `86:00.0`, GPU 1 at `89:00.0`, GPU 2 at `8c:00.0`, GPU 3 at
  `8d:00.0`; each card also exposes audio, USB-C xHCI (`*.0.2`), and USB-C
  UCSI (`*.0.3`) functions.
- The switch has empty downstream/upstream bridge ports (`82:0c.0`,
  `84:00.0`, `8e:00.0`, `8f:14.0`, `8f:15.0`) that Linux runtime-suspends
  when idle.
- GPU 0-1 and GPU 2-3 are NVLink pairs, but nvdriver on Turing leaves NVLink
  inactive (`nvidia-smi topo -m` shows `PXB`/`PIX`, not `NV#`, and
  `nvidia-smi nvlink -s` reports all links inactive). All CUDA P2P traffic
  therefore uses the PCIe switch.

With nvdriver's default `force_p2p=0x11` and `iommu=pt`, `nvidia-smi topo
-p2p r` reported `OK` for all pairs, and raw `cudaMemcpyPeerAsync` succeeded
at about 5.7 GB/s. However, PyTorch `copy_` and NCCL still failed with
`CUDA error: the operation cannot be performed in the present state`
(`cudaErrorIllegalState`, 401), including `ncclP2pImportShareableBuffer`
in NCCL. With the stock 256 MiB BAR1 the driver's `ga10x_peer_bar1` only maps
a peer's VRAM inside the owner's static 1:1 BAR1 window; the driver log showed
the mapped window was only `0x8200000` (~130 MiB). Peer mappings for normal
multi-hundred-MiB allocations had no static window and returned no mapping,
which surfaced as CUDA 401.

After enlarging BAR1 to 32 GiB per card (22 GiB VRAM fits the 32 GiB window),
the nvdriver log reports `BAR1 window: VRAM 1:1 (bytes ...) 580000000` (the
full 22 GiB), and both PyTorch and NCCL P2P work on every pair.

### Measured P2P after the fix (mode E)

| Path | Before (mode C, P2P disabled) | After (mode E, BAR1 32 GiB) |
| --- | ---: | ---: |
| `nvidia-smi topo -p2p r` | OK matrix, but CUDA 401 | OK matrix, CUDA verified |
| `torch` D2D copy, all 12 ordered pairs | failed / SHM fallback | 13.19 GB/s, verified |
| raw `cudaMemcpyPeerAsync` | 5.7 GB/s | 5.69–5.73 GB/s |
| NCCL all-reduce 2 ranks, 64 MiB | 1.45 GB/s (SHM) | 11.37–11.56 GB/s |
| NCCL all-reduce 2 ranks, 256 MiB | 1.45 GB/s (SHM) | 11.93–12.12 GB/s |
| NCCL all-reduce 4 ranks, 256 MiB | 0.73–0.74 GB/s payload | 8.42 GB/s payload / 12.63 GB/s bus |

For comparison, stock NVIDIA 595 (`gpu_unlock` on) had NVLink active within
each pair (torch copy 46.95 GB/s, NCCL 34.5–37.9 GB/s) but cross-pair P2P was
unavailable (torch copy ~5.7 GB/s, NCCL ~1.45 GB/s host-staged), because stock
GeForce drivers still report cross-pair P2P as `CNS`. nvdriver with the 32 GiB
BAR1 gives every pair (including the NVLink pairs) ~13.2 GB/s direct D2D and
~12 GB/s NCCL, independent of pair placement. That is enough to make TP4
competitive with, and for DFlash2 substantially faster than, the stock stack
on this switch.

## Configuration that makes it work

### Driver/source pins

The host flake pins:

| Input | Pin |
| --- | --- |
| `nixos-gpu-host-nvdriver-src` | `github:nvdriver/nvdriver/4b7278a59ec6c0260c93656e50ace534ba3fb3f6` (`flake = false`) |
| `nixos-gpu-host-rust-overlay` | `github:oxalica/rust-overlay/b444040d9bdb292abbd223922d24d57f7ee8b7cd` |
| `gpu-unlock-src` | existing RakkiPoni PR #294 pin |
| `nixos-gpu-host-vllm-2080ti-src` | `weicj/vLLM-2080Ti-Definitive/fb4c151` (`v0.3.7-post3`) |

`hosts/nixos-gpu-host/nvdriver/` owns the NixOS packaging copied from the
unmerged packaging PR #113 (`nix/`, `tools/bind_dev_nodes.sh`,
`tools/extract_gv100_firmware.py`), plus `default.nix`:

- `hardware.nvidia.open = true`
- `hardware.nvidia.package = nvidiaPackage config.boot.kernelPackages { userspace = "580.178.04"; }`
- nvdriver's own module options/defaults are kept, including
  `force_p2p=0x11`.

The host module `hosts/nixos-gpu-host/default.nix` imports `./nvdriver`, sets
`hardware.nvidia.nvidiaSettings = false`, keeps `local.gpuUnlock.enable = true`,
and adds the named stock fallback:

```nix
specialisation.stock-nvidia.configuration = {config, lib, ...}: {
  hardware.nvidia.package = lib.mkForce config.boot.kernelPackages.nvidiaPackages.stable;
  hardware.nvidia.open = lib.mkForce false;
  local.gpuUnlock.enable = lib.mkForce true;
};
```

`gpu_unlock` stays necessary for tensor-core throughput; it is independent of
the kernel driver. `hosts/nixos-gpu-host/gpu-unlock/default.nix` keeps the
initrd module/firmware and the kernel parameters needed for P2P:

- `iommu=pt` — nvdriver's `pcie_p2p_allowed_pair` rejects a pair behind a
  translating IOMMU; identity/passthrough DMA allows it.
- `pci=disable_acs_redir=0000:82:00.0;0000:82:04.0;0000:82:08.0;0000:82:0c.0;0000:84:00.0;0000:84:10.0;0000:88:00.0;0000:8b:00.0;0000:8b:10.0;0000:8f:14.0;0000:8f:15.0`
  — clear ACS P2P redirect on the PEX880xx downstream ports.

`local.gpuUnlock.enable` toggles the tensor unlock for benchmark baselines;
the `stock-nvidia` specialisation forces it back on.

### Boot-time BAR1 resize (32 GiB)

`hosts/nixos-gpu-host/bar1-resize/` vendors `geforce-bar1-resize` and the
`gbr_layout` kernel module from upstream `geforce-bar1-resize` and installs
them as a NixOS module:

- `/etc/geforce-bar1-resize.conf`:
  `CARDS="0000:86:00.0 0000:89:00.0 0000:8c:00.0 0000:8d:00.0"`,
  `SIZE=32G`, `ROUTE=auto`, `LAYOUT=auto`, `DRIVER_OPTION=off`,
  `CONSOLE=skip`.
- `geforce-bar1-resize.service` runs early (`DefaultDependencies=false`,
  after journald socket, before `systemd-modules-load` and udev coldplug),
  so no GPU or switch driver has bound when the windows are moved.
- `gbr_layout.ko` is built for the running kernel by
  `bar1-resize/gbr-layout.nix`; the service lets it plan and apply the whole
  switch-window layout, then releases the driver hold before nvdriver binds.
- The four cards report `BAR1 [size=32G]` in `lspci` and nvdriver maps the
  full `0x580000000` (22 GiB) static BAR1 window.

Two kernel parameters are required for the layout service on this board:

- `module_blacklist=xhci_pci` — without it, `xhci_pci` binds the TU102 USB-C
  xHCI functions (`86:00.2`, `89:00.2`, `8c:00.2`, `8d:00.2`) from the initrd
  before the layout service runs, and `gbr_layout` refuses the root port
  because a bound function sits below it. The host is headless, so USB-C is
  unused. Do **not** instead remove `xhci_pci` from
  `boot.initrd.availableKernelModules`: that was tested and prevented the
  host from completing boot (no network/journal). Keep the original initrd
  module list and use the blacklist.
- `pcie_port_pm=off` — the empty PEX880xx bridge ports (`82:0c.0`, `84:00.0`,
  `8e:00.0`, `8f:14.0`, `8f:15.0`) are runtime-suspended/D3 or read all-ones
  with PCIe port runtime PM enabled at boot; `gbr_layout` then refuses the
  root port (`would-refuse ... runtime-suspended`, `in D3`, `config space
  reads all ones`). With `pcie_port_pm=off` they stay active and the dry run
  has no refusals, then the real layout reports `result ok` and all four
  cards are `armed and resized to 32768 MiB via the layout module`.

No BIOS changes are needed for this host: the dry run already predicted the
layout fits the host bridge (`window 0x3802100000 align 0x800000000 predicted
0x18800000000`), and the failure was the Linux-side port/driver state above.
The `pci=realloc,hpmemsize=...` style BIOS-side workarounds from stock-driver
guides were not required.

### Bootloader and fallback

`bootctl` writes EFI `LoaderEntryDefault`, which overrides
`/boot/loader/loader.conf`. Check the effective default with:

```bash
sudo bootctl list | grep -E 'default|selected|Generation'
```

The current default is `nixos-generation-97.conf` (nvdriver 580.178.04 +
`gpu_unlock` + BAR1 32 GiB + P2P). The explicit fallback entry is
`NixOS (stock-nvidia)` (`nixos-generation-97-specialisation-stock-nvidia.conf`):
the same layout was booted on generation 95 specialisation and verified to
bring up stock NVIDIA 595.112.07, `gpu_unlock`, the same 32 GiB BAR1 layout,
and normal SSH. Selecting it from systemd-boot is the safe recovery if a
future nvdriver/boot experiment fails; the nvdriver entry remains the default. If a layout experiment
ever hangs, IPMI power cycling restores the firmware's PCIe layout and the
service retries on the next boot; boot the stock specialisation to stop using
nvdriver.

`model-control.service` has an `ExecStartPre` loop waiting up to 120 s for
`/run/current-system/sw/bin/nvidia-smi -L` and
`/run/cdi/nvidia-container-toolkit.json`. nvdriver binds `/dev/nvidia*` and
refreshes the CDI spec several seconds after boot; without this wait the
model-control boot auto-start failed with "Driver Not Loaded" and stayed idle
until a manual switch. The wait is harmless on the stock fallback (driver
and CDI are ready earlier).

## Driver benchmark matrix

All modes ran on 2026-12-27 with `vLLM v0.3.7-post3`, Qwen4-35B-A3B NVFP4,
260K-class profiles (TP4/PP1 DCP2 DFlash2, TP2×PP2/PP4 no-spec), and Strata
0.2.44 (4-GPU layer split). Raw results are under
`/home/tianyixia/Projects/local_ai/work/bench-results/mode-{a,b,c,d,e-p2p}`;
the scripts are in `experiments/nvdriver-bench/`.

| Mode | Driver | `gpu_unlock` | P2P | BAR1 |
| --- | --- | --- | --- | --- |
| A | stock 595.112.07 | on | stock (NVLink pairs only) | 256 MiB |
| B | stock 595.112.07 | off | stock (NVLink pairs only) | 256 MiB |
| C | nvdriver 580.178.04 | on | disabled (`force_p2p=0`, matching stock failure workaround) | 256 MiB |
| D | nvdriver 580.178.04 | off | disabled | 256 MiB |
| E | nvdriver 580.178.04 | on | all pairs (`force_p2p=0x11`, `iommu=pt`) | 32 GiB |

### GPU microbenchmarks

FP16/FP32 are per-GPU GEMM TFLOPS (mean workload in `gpu_bench.py`).

| Mode | FP16 TFLOPS (GPU0–3) | FP32 TFLOPS (GPU0–3) | torch copy pair / cross | NCCL 2-rank pair / cross | NCCL 4-rank |
| --- | --- | --- | --- | --- | --- |
| A | 108.77, 105.66, 104.27, 109.56 | 11.78, 13.07, 11.76, 12.69 | 46.95 / 5.68–5.74 GB/s | 34.5–37.9 / 1.45–1.46 GB/s | 1.92–1.99 GB/s |
| B | 59.43, 57.74, 55.38, 58.92 | 13.81, 12.83, 12.63, 13.00 | 46.96 / 5.76–5.83 GB/s | 34.8–38.0 / 1.45–1.46 GB/s | 1.92–2.00 GB/s |
| C | 109.55, 107.21, 106.31, 110.04 | 13.83, 14.81, 14.47, 14.17 | 5.85–5.87 / 5.85–5.87 GB/s (all SHM) | 1.45 / 1.45 GB/s | 0.73–0.74 GB/s |
| D | 60.07, 58.98, 57.87, 61.96 | 13.57, 13.00, 12.79, 12.92 | 5.79–5.84 / 5.79–5.84 GB/s | 1.45 / 1.45 GB/s | 0.74 GB/s |
| E | 108.35, 106.49, 105.73, 110.98 | 13.90, 14.77, 13.84, 15.29 | **13.19 / 13.19 GB/s** | **11.56–12.12 / 11.48–11.93 GB/s** | **8.42 GB/s payload / 12.63 GB/s bus** |

GPU0–3 in modes A/B are the four cards; "pair" for stock is the NVLink pairs
0-1 and 2-3, "cross" is any other pair. Mode E used `gpu_bench.py` with the
new BAR1 and P2P enabled; all 12 torch copies and NCCL reductions verified
their outputs.

### vLLM Qwen4 results (4K/128 and 32K/512)

Prefill / decode tok/s from the same runner (`tp4pp1-nospec`,
`tp2pp2-nospec`, `pp4-nospec`, `tp4pp1-dcp2-dflash`). The last column is the
best-performing supported layout (TP4 PP1 + DCP2 + DFlash2/7).

> **TP2×PP2 caveat (2026-12-28):** the TP2×PP2 rows above are the
> `tp2pp2-nospec` layout: vLLM v0.3.7-post3 rejects Qwen4 DFlash2 when
> `pipeline_parallel_size > 1`, so speculation had to be disabled for
> TP2×PP2. The earlier two-card TP2 DFlash2/7 baseline measured 426.92
> decode tok/s at 4K/128 (and 6075.93 prefill at 32K/512). A correctly
> working four-card TP2×PP2 with equivalent speculation should be roughly
> the same speed (~400 TPS decode, somewhat less), so these four-card
> TP2×PP2 numbers (88–89 decode tok/s, ~4300 prefill) are **underperforming
> and not a correct four-card TP2×PP2 result**. They must not be cited as
> evidence that TP2×PP2 works properly on four cards; the layout needs
> Qwen4 DFlash2/PP support in the runtime (or another fix) before it can
> match the two-card TP2 baseline.
>
> Bandwidth sanity check (A3B active weights): PP4 only uses one card's
> ~600 GB/s aggregate bandwidth per token and should be around ~200 TPS
> decode; TP2×PP2 uses the TP2 pair's ~1.2 TB/s and should be around
> ~400 TPS decode, matching the ~400 TPS two-card TP2 result from
> vllm-2080Ti-definitive (our historical two-card DFlash2/7 baseline:
> 426.92 decode tok/s). The measured four-card no-spec decode numbers
> (PP4 ~67–68 tok/s, TP2×PP2 ~88–89 tok/s) are far below those
> expectations: PP4 and TP2×PP2 are both underperforming on four cards,
> not merely the speculative-decoding comparison.

| Layout | Mode A | Mode B | Mode C | Mode D | Mode E (P2P) |
| --- | --- | --- | --- | --- | --- |
| TP4 PP1 no-spec, 4K/128 | 1917.57 / 81.86 | 1861.53 / 81.29 | 1239.93 / 70.38 | 1217.79 / 71.23 | 4041.95 / 78.91 |
| TP4 PP1 no-spec, 32K/512 | 1766.60 / 80.82 | 1813.71 / 80.28 | 1137.57 / 69.38 | 1140.38 / 70.23 | 3644.50 / 77.58 |
| TP2×PP2 no-spec, 4K/128 | 4307.20 / 88.48 | 4064.50 / 88.31 | 2348.75 / 73.03 | 2274.99 / 73.04 | 4221.64 / 89.05 |
| TP2×PP2 no-spec, 32K/512 | 6246.95 / 87.35 | 5843.65 / 87.14 | 2636.12 / 72.22 | 2569.86 / 72.11 | 6156.05 / 87.88 |
| PP4 no-spec, 4K/128 | 3714.27 / 67.50 | 3464.65 / 67.47 | 3605.47 / 66.38 | 3376.81 / 66.62 | 3798.02 / 67.77 |
| PP4 no-spec, 32K/512 | 6465.61 / 66.91 | 6050.93 / 66.86 | 6148.36 / 65.75 | 5802.32 / 65.96 | 6722.06 / 67.07 |
| TP4 PP1 DCP2 DFlash2, 4K/128 | 2099.17 / 292.92 | 2035.06 / 292.19 | 1106.06 / 225.48 | 1086.81 / 225.77 | **8255.97 / 488.89** |
| TP4 PP1 DCP2 DFlash2, 32K/512 | 2066.59 / 291.57 | 2010.95 / 292.10 | 1065.77 / 224.99 | 1048.33 / 225.09 | **7136.70 / 483.29** |

KV cache / concurrency at 256K/8: mode E measured 2,750,069 KV tokens
(10.49× concurrency) for TP4 PP1 DCP2 DFlash2 versus 2,455,361 (9.37×) in mode C; TP4 no-spec
1,983,905 (7.57×), TP2×PP2 4,595,345 (17.53×), PP4 3,785,437 (14.44×).

Key comparisons:

- The 32 GiB BAR1 + all-pair P2P makes TP4 PP1 DCP2 DFlash2 roughly 7.5×
  faster prefill and 2.2× faster decode than mode C (P2P-disabled nvdriver),
  and faster than the stock NVLink-pair-only mode A (8256 vs 2099 prefill,
  489 vs 293 decode at 4K/128).
- The TP2×PP2 no-spec rows match the stock mode A no-spec rows (both are
  non-speculative), but that is not a valid four-card TP2×PP2 comparison; see
  the TP2×PP2 caveat above. Its prefill/decode is far below the two-card TP2
  DFlash2 baseline (~427 decode tok/s).
- TP4 no-spec improves from ~1240/1218 prefill (C/D) to ~4042 prefill (E),
  showing P2P also matters for the non-speculative TP4 layout.
- `gpu_unlock` remains a separate ~1.8× FP16 uplift (A vs B; C vs D/E);
  P2P changes communication, not GEMM throughput.

The TP2×PP2 numbers are also much slower than the historical two-card TP2
DFlash2 baseline in both prefill (4K/128 ~4307 vs 7215 tok/s) and decode
(~88 vs 427 tok/s), confirming that the four-card TP2×PP2 layout is not
currently performing correctly; PP4 (~67 decode vs the ~200 TPS
single-card-bandwidth expectation) is also underperforming. This is a
runtime/layout issue, not a P2P bandwidth issue (P2P only accounts for the
small difference between modes C and E).

### Strata 4-GPU results

Strata's 4-GPU layer split (text profile, 1M context) was measured with
`strata_bench.py` (3× 4K/128 with unique cold prompts + 32K/512). Values are
tok/s:

| Mode | 4K/128 prefill mean (median) | 4K/128 decode mean (median) | 32K/512 prefill / decode |
| --- | ---: | ---: | ---: |
| A stock + unlock | 883.77 (887.1) | 66.67 (70.2) | 2587.6 / 50.9 |
| B stock no-unlock | 831.47 (832.6) | 55.60 (56.3) | 2405.2 / 65.8 |
| C nvdriver P2P off | 912.37 (911.9) | 60.13 (57.8) | 2760.7 / 50.9 |
| D nvdriver no-unlock | 851.00 (849.3) | 58.87 (53.1) | 2524.5 / 51.2 |
| E nvdriver P2P | 909.33 (907.7) | 63.07 (66.9) | 2760.2 / 51.1 |

Strata is layer-split, so its pipeline is not dominated by all-to-all
all-reduce in the way TP4 vLLM is; P2P moves Strata from mode C to
~stock-A performance (4K decode mean 63.1 vs 60.1, median 66.9 vs 57.8;
32K prefill/decode essentially unchanged). The full 4-GPU configuration is
still required for the 1M-context/22 GB-per-card fit; see
`docs/strata-gpu-host.md`.

## Reproducing

The benchmark runner and scripts live in `experiments/nvdriver-bench/`:

- `run_suite.sh <mode-label>` — captures system info, stops services,
  runs GPU/NCCL microbenchmarks, vLLM layouts, and Strata;
  `RUN_GPU_BENCH=0 RUN_NCCL=0` skips the microbenchmarks when reusing an
  existing mode directory.
- `gpu_bench.py`, `nccl_bench.py`, `strata_bench.py` — standalone tests.

Checks after boot:

```bash
nvidia-smi --query-gpu=index,driver_version,name --format=csv
lsmod | grep -E 'nvidia_rs|gpu_unlock|xhci'
sudo journalctl -b -u geforce-bar1-resize --no-pager | tail -30
for b in 86:00.0 89:00.0 8c:00.0 8d:00.0; do
  sudo lspci -vv -s "$b" | grep 'Region 1'
done
nvidia-smi topo -p2p r
```

Expected on the current generation: `nvidia_rs`, `gpu_unlock`, no
`xhci_pci`, all four `Region 1 ... [size=32G]`, `nvidia-smi` 580.178.04,
and an all-`OK` P2P matrix.

## Field report notes for nvdriver

1. With default `force_p2p=0x11` + `iommu=pt` but a stock 256 MiB BAR1:
   `nvidia-smi topo -p2p r` reports all pairs `OK`, raw
   `cudaMemcpyPeerAsync` works (~5.7 GB/s), while PyTorch D2D copy and
   NCCL IPC gather fail with `cudaErrorIllegalState` (401). The driver's
   static 1:1 peer BAR1 window is only ~0x8200000 (~130 MiB) on a 22 GB
   card; enlarging BAR1 to 32 GiB makes the full 22 GiB window map and fixes
   both PyTorch and NCCL. This may warrant a clearer error or a peer-mapping
   path that uses the dynamic BAR1 window for allocations beyond the static
   window.
2. On Turing, nvdriver does not bring NVLink up (`PXB`/`PIX`, all NVLink
   links inactive) even though the physical GPU0-GPU1/GPU2-GPU3 NVLink links
   work under stock 595. With PCIe P2P fixed via the switch, nvdriver gives
   ~12–13 GB/s all pairs; enabling NVLink pairs on Turing would restore the
   ~47 GB/s pair path for TP2×PP2/TP2 workloads.
3. The stock-fallback path (`NixOS (stock-nvidia)`, 595.112.07) continues to
   work with the same 32 GiB BAR1 layout and `gpu_unlock`; stock cross-pair
   P2P remains `CNS` (the known GeForce limitation).
