# nvdriver, CUDA P2P, and driver benchmarks on nixos-gpu-host

`nixos-gpu-host` runs the clean-room [nvdriver](https://github.com/nvdriver/nvdriver)
kernel driver (`nvidia_rs.ko`) with NVIDIA 580.178.04 userspace, the
`gpu_unlock` tensor-core unlock, and a boot-time 32 GiB BAR1 resize for CUDA
P2P through the Broadcom PEX880xx PCIe switch. The previous stock
NVIDIA 595.112.07 + `gpu_unlock` stack remains available as a named
systemd-boot entry, `NixOS (stock-nvidia)`. A further stock-driver P2P
variant is available on generation 100 as `stock-p2p` and
`stock-p2p-gpu-unlock`: the official stock 595.112.07 open kernel modules
patched with the `iosis3/nvidia-unlock` P2P patch (`p2p-combined-595.112.07.patch`,
derived from `aikitoria/open-gpu-kernel-modules`) plus the same 32 GiB BAR1
setup. It keeps stock 595 userspace and, on this host, both the physical
NVLink pairs and all-pair PCIe P2P are active.

This runbook records the configuration that makes all-to-all CUDA/NCCL P2P
work on these four Turing cards, the measurements that led to it, and the
exact failure reported for nvdriver when BAR1 was left at its stock 256 MiB.

> **Runtime provenance (not stock vLLM / stock Strata):** the serving stack is
> `weicj/vLLM-2080Ti-Definitive` (`ghcr.io/weicj/vllm-2080ti-definitive:v0.3.7-post3`)
> with our local Qwen4 DFlash2 PP patch (`hosts/nixos-gpu-host/vllm/dflash2-pp/`),
> and the Strata fork/image `ghcr.io/niko1221/strata:0.2.44-cuda13` used here
> (not upstream/stock vLLM or stock Strata). All numbers below are from that
> stack.
> **Link summary:** nvdriver never brings NVLink up on Turing (`nvidia-smi
> nvlink -s`: all links inactive; topo `PXB`/`PIX`); the 32 GiB BAR1 work is
> PCIe P2P through the PEX880xx switch. Stock 595 closed modules activate
> NVLink on the two pairs (0-1 and 2-3) with PCIe cross-pair P2P off. Stock
> 595 open modules with the P2P patch keep NVLink active on those pairs and
> add all-pair PCIe P2P (32 GiB BAR1).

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

The current default is `nixos-generation-99.conf` (nvdriver 580.178.04 +
`gpu_unlock` + BAR1 32 GiB + P2P on). Generation 99 also provides explicit
systemd-boot entries for the benchmark/fallback driver states:
`stock` (stock 595, no gpu_unlock), `stock-nvidia` (stock 595 +
`gpu_unlock`), `nvdriver-p2p-off` (nvdriver, `force_p2p=0`, no gpu_unlock),
`nvdriver-p2p-off-gpu-unlock`, and `nvdriver-p2p-on` (nvdriver P2P on, no
gpu_unlock). Generation 100 adds `stock-p2p` (stock 595 open modules + P2P
patch, no unlock) and `stock-p2p-gpu-unlock` (same + `gpu_unlock`). Selecting
`stock-nvidia` from systemd-boot is the safe recovery
if a future nvdriver/boot experiment fails; the nvdriver entry remains the
default. If a layout experiment ever hangs, IPMI power cycling restores the
firmware's PCIe layout and the service retries on the next boot; boot the
stock specialisation to stop using nvdriver.

`model-control.service` has an `ExecStartPre` loop waiting up to 120 s for
`/run/current-system/sw/bin/nvidia-smi -L` and
`/run/cdi/nvidia-container-toolkit.json`. nvdriver binds `/dev/nvidia*` and
refreshes the CDI spec several seconds after boot; without this wait the
model-control boot auto-start failed with "Driver Not Loaded" and stayed idle
until a manual switch. The wait is harmless on the stock fallback (driver
and CDI are ready earlier).

## Driver benchmark matrix

On 2026-12-28 the **80-profile** matrix was run (all single-stream,
deterministic-output test prompt with `temperature=0`, `seed=0`):
8 driver configurations × 4 vLLM layouts × 2 I/O profiles = 64 vLLM
profiles, plus 8 driver configurations × 2 Strata profiles = 16 Strata
profiles. Every output was checked for exact token/text identity and
coherent continuation.

Driver configurations and link states:

| Label | Driver | `gpu_unlock` | PCIe P2P | NVLink | Boot entry |
| --- | --- | --- | --- | --- | --- |
| stock | stock 595.112.07 | off | cross-pair off | on for pairs 0-1 / 2-3 | `nixos-generation-99-specialisation-stock.conf` |
| stock + gpu_unlock | stock 595.112.07 | on | cross-pair off | on for pairs 0-1 / 2-3 | `nixos-generation-99-specialisation-stock-nvidia.conf` |
| nvdriver P2P off | nvdriver 580.178.04 (`force_p2p=0`) | off | off (all pairs) | off | `nixos-generation-99-specialisation-nvdriver-p2p-off.conf` |
| nvdriver P2P off + gpu_unlock | nvdriver 580.178.04 (`force_p2p=0`) | on | off (all pairs) | off | `nixos-generation-99-specialisation-nvdriver-p2p-off-gpu-unlock.conf` |
| nvdriver P2P on | nvdriver 580.178.04 (`force_p2p=0x11`, BAR1 32 GiB) | off | on (all pairs via PEX880xx) | off | `nixos-generation-99-specialisation-nvdriver-p2p-on.conf` |
| nvdriver P2P on + gpu_unlock | nvdriver 580.178.04 (`force_p2p=0x11`, BAR1 32 GiB) | on | on (all pairs via PEX880xx) | off | `nixos-generation-99.conf` (default) |
| stock + PCIe P2P | stock 595.112.07 open modules + P2P patch (`force_p2p` n/a; BAR1 32 GiB) | off | on (all pairs via PEX880xx) | on for pairs 0-1 / 2-3 | `nixos-generation-100-specialisation-stock-p2p.conf` |
| stock + PCIe P2P + gpu_unlock | stock 595.112.07 open modules + P2P patch (BAR1 32 GiB) | on | on (all pairs via PEX880xx) | on for pairs 0-1 / 2-3 | `nixos-generation-100-specialisation-stock-p2p-gpu-unlock.conf` |

**P2P workaround required on nvdriver Turing:** default 256 MiB BAR1 gives an
`OK` topo matrix and working raw `cudaMemcpyPeerAsync`, but PyTorch/NCCL P2P
fail with `cudaErrorIllegalState` (401) because the static peer BAR1 window is
only ~130 MiB. The working stack needs `iommu=pt`, the `pci=disable_acs_redir`
list, `xhci_pci` blacklisted (keep it available in initrd), `pcie_port_pm=off`,
boot-time BAR1 resize to 32 GiB (`geforce-bar1-resize` + `gbr_layout`), and
`force_p2p=0x11` (default). Full details are in the sections above.

**NVLink:** nvdriver does not bring NVLink up on Turing (links remain inactive;
not just a settings toggle in the current nvdriver build). Stock 595 activates
the two physical NVLink pairs (both closed and patched-open modules). The
nvdriver "P2P on" configuration means PCIe P2P through the PEX880xx switch,
~12–13 GB/s NCCL / ~13 GB/s torch D2D, not NVLink (~35 GB/s NCCL / ~47 GB/s
D2D on stock pairs). The patched stock open modules expose both paths: NVLink
for pairs 0-1/2-3 and all-pair PCIe P2P via the PEX880xx switch.

**Stock-driver P2P unlock (generation 100):** the NVIDIA closed kernel
modules cannot be patched; stock closed 595 remains NVLink-only on these
cards. The working stock-driver route is `hardware.nvidia.open = true` with
the official 595.112.07 open modules patched by
`hosts/nixos-gpu-host/stock-p2p/p2p-combined-595.112.07.patch` (copied from
`iosis3/nvidia-unlock`, derived from `aikitoria/open-gpu-kernel-modules`). It
sets P2P override `0x11`, BAR1 P2P type, and enables Resizable BAR; with the
same 32 GiB BAR1 layout, `iommu=pt`, ACS disable list, blacklisted `xhci_pci`,
and `pcie_port_pm=off`, `nvidia-smi topo -p2p r` reports `OK` for all six
pairs and `nvidia-smi topo -m` still shows `NV2` for pairs 0-1/2-3. Details
and provenance are in [stock-p2p-gpu-host.md](stock-p2p-gpu-host.md).

The earlier A-E mode labels are retained only for the historical
microbenchmarks below; the full current matrix is the six driver states in the
table above.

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

### Full 80-profile matrix results (2026-12-28)

The matrix was extended from 6 to 8 driver configurations by adding the two
stock 595 open-module P2P configurations (`stock-p2p` and
`stock-p2p-gpu-unlock`): 64 vLLM profiles and 16 Strata profiles, 80 total
deterministic-output profiles. All 32 vLLM configs per I/O profile and all 8
Strata configs per I/O profile matched exactly.

#### vLLM deterministic output + single-request timings

Prompt: identical deterministic prompt per I/O profile; `temperature=0`, `seed=0`, greedy; 4K/128 and 32K/512. Prefill/decode tok/s are from the streaming response.

##### 4K/128

| Driver config | Layout | Prefill tok/s | Decode tok/s | Tokens | Out SHA | Prefix OK |
|---|---|---:|---:|---:|---|---|
| stock | TP2 + dspark | 4820.1 | 426.0 | 128 | 3da62d4860f7 | True |
| stock | TP4 + dspark | 1916.6 | 294.7 | 128 | 3da62d4860f7 | True |
| stock | TP2xPP2 + dspark | 3895.9 | 395.4 | 128 | 3da62d4860f7 | True |
| stock | PP4 + dspark | 3283.3 | 276.3 | 128 | 3da62d4860f7 | True |
| stock + gpu_unlock | TP2 + dspark | 5235.9 | 427.7 | 128 | 3da62d4860f7 | True |
| stock + gpu_unlock | TP4 + dspark | 1975.0 | 292.8 | 128 | 3da62d4860f7 | True |
| stock + gpu_unlock | TP2xPP2 + dspark | 4190.7 | 398.1 | 128 | 3da62d4860f7 | True |
| stock + gpu_unlock | PP4 + dspark | 3542.7 | 278.4 | 128 | 3da62d4860f7 | True |
| nvdriver P2P off | TP2 + dspark | 1939.1 | 301.0 | 128 | 3da62d4860f7 | True |
| nvdriver P2P off | TP4 + dspark | 639.8 | 223.2 | 128 | 3da62d4860f7 | True |
| nvdriver P2P off | TP2xPP2 + dspark | 2221.9 | 285.7 | 128 | 3da62d4860f7 | True |
| nvdriver P2P off | PP4 + dspark | 3177.8 | 276.2 | 128 | 3da62d4860f7 | True |
| nvdriver P2P off + gpu_unlock | TP2 + dspark | 2035.6 | 303.8 | 128 | 3da62d4860f7 | True |
| nvdriver P2P off + gpu_unlock | TP4 + dspark | 1069.9 | 227.5 | 128 | 3da62d4860f7 | True |
| nvdriver P2P off + gpu_unlock | TP2xPP2 + dspark | 2291.9 | 305.4 | 128 | 3da62d4860f7 | True |
| nvdriver P2P off + gpu_unlock | PP4 + dspark | 3415.7 | 294.5 | 128 | 3da62d4860f7 | True |
| nvdriver P2P on | TP2 + dspark | 4298.5 | 422.2 | 128 | 3da62d4860f7 | True |
| nvdriver P2P on | TP4 + dspark | 5383.9 | 463.5 | 128 | 3da62d4860f7 | True |
| nvdriver P2P on | TP2xPP2 + dspark | 3788.4 | 390.2 | 128 | 3da62d4860f7 | True |
| nvdriver P2P on | PP4 + dspark | 3415.6 | 294.5 | 128 | 3da62d4860f7 | True |
| nvdriver P2P on + gpu_unlock | TP2 + dspark | 4734.3 | 423.8 | 128 | 3da62d4860f7 | True |
| nvdriver P2P on + gpu_unlock | TP4 + dspark | 5711.1 | 459.6 | 128 | 3da62d4860f7 | True |
| nvdriver P2P on + gpu_unlock | TP2xPP2 + dspark | 4045.3 | 391.9 | 128 | 3da62d4860f7 | True |
| nvdriver P2P on + gpu_unlock | PP4 + dspark | 3612.1 | 296.6 | 128 | 3da62d4860f7 | True |
| stock + PCIe P2P | TP2 + dspark | 4733.5 | 425.2 | 128 | 3da62d4860f7 | True |
| stock + PCIe P2P | TP4 + dspark | 5751.1 | 461.9 | 128 | 3da62d4860f7 | True |
| stock + PCIe P2P | TP2xPP2 + dspark | 4008.5 | 420.3 | 128 | 3da62d4860f7 | True |
| stock + PCIe P2P | PP4 + dspark | 3337.0 | 277.0 | 128 | 3da62d4860f7 | True |
| stock + PCIe P2P + gpu_unlock | TP2 + dspark | 5217.5 | 427.7 | 128 | 3da62d4860f7 | True |
| stock + PCIe P2P + gpu_unlock | TP4 + dspark | 6146.0 | 493.1 | 128 | 3da62d4860f7 | True |
| stock + PCIe P2P + gpu_unlock | TP2xPP2 + dspark | 4278.3 | 423.1 | 128 | 3da62d4860f7 | True |
| stock + PCIe P2P + gpu_unlock | PP4 + dspark | 3630.7 | 279.3 | 128 | 3da62d4860f7 | True |

###### 4K/128 output validation

- identical prompt token count: 4096
- all available configs identical: 32/32

##### 32K/512

| Driver config | Layout | Prefill tok/s | Decode tok/s | Tokens | Out SHA | Prefix OK |
|---|---|---:|---:|---:|---|---|
| stock | TP2 + dspark | 5889.5 | 411.3 | 512 | 2e263b9f2487 | True |
| stock | TP4 + dspark | 2220.1 | 290.1 | 512 | 2e263b9f2487 | True |
| stock | TP2xPP2 + dspark | 6128.1 | 411.9 | 512 | 2e263b9f2487 | True |
| stock | PP4 + dspark | 6208.2 | 283.8 | 512 | 2e263b9f2487 | True |
| stock + gpu_unlock | TP2 + dspark | 6523.3 | 419.4 | 512 | 2e263b9f2487 | True |
| stock + gpu_unlock | TP4 + dspark | 2288.1 | 288.5 | 512 | 2e263b9f2487 | True |
| stock + gpu_unlock | TP2xPP2 + dspark | 6549.9 | 412.7 | 512 | 2e263b9f2487 | True |
| stock + gpu_unlock | PP4 + dspark | 6561.6 | 290.9 | 512 | 2e263b9f2487 | True |
| nvdriver P2P off | TP2 + dspark | 2068.2 | 291.3 | 512 | 2e263b9f2487 | True |
| nvdriver P2P off | TP4 + dspark | 1103.6 | 221.1 | 512 | 2e263b9f2487 | True |
| nvdriver P2P off | TP2xPP2 + dspark | 2721.0 | 292.7 | 512 | 2e263b9f2487 | True |
| nvdriver P2P off | PP4 + dspark | 5940.5 | 288.9 | 512 | 2e263b9f2487 | True |
| nvdriver P2P off + gpu_unlock | TP2 + dspark | 2162.9 | 297.9 | 512 | 2e263b9f2487 | True |
| nvdriver P2P off + gpu_unlock | TP4 + dspark | 1176.8 | 226.1 | 512 | 2e263b9f2487 | True |
| nvdriver P2P off + gpu_unlock | TP2xPP2 + dspark | 2946.8 | 299.4 | 512 | 2e263b9f2487 | True |
| nvdriver P2P off + gpu_unlock | PP4 + dspark | 6275.2 | 286.7 | 512 | 2e263b9f2487 | True |
| nvdriver P2P on | TP2 + dspark | 5327.9 | 406.5 | 512 | 2e263b9f2487 | True |
| nvdriver P2P on | TP4 + dspark | 7193.6 | 480.2 | 512 | 2e263b9f2487 | True |
| nvdriver P2P on | TP2xPP2 + dspark | 6021.4 | 405.8 | 512 | 2e263b9f2487 | True |
| nvdriver P2P on | PP4 + dspark | 6422.0 | 290.2 | 512 | 2e263b9f2487 | True |
| nvdriver P2P on + gpu_unlock | TP2 + dspark | 5857.8 | 414.6 | 512 | 2e263b9f2487 | True |
| nvdriver P2P on + gpu_unlock | TP4 + dspark | 7745.9 | 479.5 | 512 | 2e263b9f2487 | True |
| nvdriver P2P on + gpu_unlock | TP2xPP2 + dspark | 6463.7 | 407.5 | 512 | 2e263b9f2487 | True |
| nvdriver P2P on + gpu_unlock | PP4 + dspark | 6788.1 | 287.0 | 512 | 2e263b9f2487 | True |
| stock + PCIe P2P | TP2 + dspark | 5885.9 | 411.4 | 512 | 2e263b9f2487 | True |
| stock + PCIe P2P | TP4 + dspark | 8509.6 | 482.1 | 512 | 2e263b9f2487 | True |
| stock + PCIe P2P | TP2xPP2 + dspark | 6361.2 | 406.1 | 512 | 2e263b9f2487 | True |
| stock + PCIe P2P | PP4 + dspark | 6413.9 | 289.7 | 512 | 2e263b9f2487 | True |
| stock + PCIe P2P + gpu_unlock | TP2 + dspark | 6524.4 | 413.1 | 512 | 2e263b9f2487 | True |
| stock + PCIe P2P + gpu_unlock | TP4 + dspark | 9213.6 | 485.6 | 512 | 2e263b9f2487 | True |
| stock + PCIe P2P + gpu_unlock | TP2xPP2 + dspark | 6813.6 | 414.4 | 512 | 2e263b9f2487 | True |
| stock + PCIe P2P + gpu_unlock | PP4 + dspark | 6817.4 | 291.9 | 512 | 2e263b9f2487 | True |

###### 32K/512 output validation

- identical prompt token count: 32768
- all available configs identical: 32/32

#### Strata (built-in suffix drafting, 2 I/O profiles x 8 drivers)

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

##### Strata 4K/128 output validation
- all available configs identical: 8/8; prompt tokens: stock=4128, stock-gpu-unlock=4128, nvdriver-p2p-off=4128, nvdriver-p2p-off-gpu-unlock=4128, nvdriver-p2p-on=4128, nvdriver-p2p-on-gpu-unlock=4128, stock-p2p=4128, stock-p2p-gpu-unlock=4128

##### Strata 32K/512 output validation
- all available configs identical: 8/8; prompt tokens: stock=32800, stock-gpu-unlock=32800, nvdriver-p2p-off=32800, nvdriver-p2p-off-gpu-unlock=32800, nvdriver-p2p-on=32800, nvdriver-p2p-on-gpu-unlock=32800, stock-p2p=32800, stock-p2p-gpu-unlock=32800

#### Validation summary

ALL CHECKS PASSED: **True**

## Reproducing

The benchmark runner and scripts live in `experiments/nvdriver-bench/`:

- `run_suite.sh <mode-label>` — captures system info, stops services,
  runs GPU/NCCL microbenchmarks, vLLM layouts, and Strata;
  `RUN_GPU_BENCH=0 RUN_NCCL=0` skips the microbenchmarks when reusing an
  existing mode directory.
- `gpu_bench.py`, `nccl_bench.py`, `strata_bench.py` — standalone tests.
- `run_output_matrix.sh <mode> <layouts...>`, `output_check.py`,
  `strata_output_check.py`, `run_strata_output.sh`,
  `capture_driver_state.sh` — the deterministic 80-profile matrix used above
  (prompts are built inside the vLLM/Strata containers with the model
  tokenizer; results on the host are under
  `/home/tianyixia/model-workspace/bench-results/outputs-<mode>/`).
- `analyze_campaign.py` — validates identical prompt tokens and output hashes
  across all driver/layout configurations and generates the tables in this
  section; `run_moe_scaling_tp4.sh` — optional multi-stream MoE scaling
  benchmark on the best layout (TP4 PP1 DCP2 DFlash2).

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
3. The stock-fallback path (`NixOS (stock-nvidia)`, 595.112.07 closed
   modules) continues to work with the same 32 GiB BAR1 layout and
   `gpu_unlock`; stock *closed* cross-pair P2P remains `CNS` (the known
   GeForce limitation). Stock *open* 595.112.07 modules with the
   `iosis3/nvidia-unlock` P2P patch (`stock-p2p`/`stock-p2p-gpu-unlock`, gen
   100) unlock all-pair PCIe P2P while keeping NVLink active; all 20 added
   profiles passed deterministic-output validation and are included in the
   80-profile tables above. This confirms the P2P limit on stock 595 is in
   the closed kernel modules' policy, not a hardware/switch limit.
4. A PR-template-based field report draft is in
   `docs/FIELD-REPORT-4x-rtx2080ti-tu102-pex880xx-nixos.md`; upstream
   nvdriver field-report examples and `.github/PULL_REQUEST_TEMPLATE.md` were
   used for its structure.
