# Stock NVIDIA 595 driver + PCIe P2P on nixos-gpu-host

This page records how all-pair PCIe P2P was unlocked while keeping the
**stock NVIDIA driver stack** (not `nvdriver`), and the comparison results for
the two added driver configurations:

| Label | Kernel modules | `gpu_unlock` | PCIe P2P | NVLink | Boot entry |
| --- | --- | --- | --- | --- | --- |
| `stock-p2p` | stock 595.112.07 **open** modules + P2P patch | off | all pairs via PEX880xx | pairs 0-1 / 2-3 active | `nixos-generation-100-specialisation-stock-p2p.conf` |
| `stock-p2p-gpu-unlock` | same + `gpu_unlock` | on | all pairs via PEX880xx | pairs 0-1 / 2-3 active | `nixos-generation-100-specialisation-stock-p2p-gpu-unlock.conf` |

The default boot entry remains generation 99 (nvdriver 580.178.04 + P2P on +
`gpu_unlock`); the generated generation-100 entries are available in the
systemd-boot menu.

## Research: what actually unlocks P2P on stock 595

1. **The stock closed kernel modules cannot be patched.** With stock closed
   595.112.07 we already had `iommu=pt`, the ACS redirect disable list, and
   32 GiB BAR1; we also tested `amd_iommu=off` earlier. The cross-pair matrix
   stayed `CNS` (only the two NVLink pairs worked). This is a policy/route in
   the NVIDIA kernel modules, not a PCIe switch or BIOS limitation.
2. **Use NVIDIA's official open kernel modules of the same 595.112.07
   release and apply the consumer P2P patch.** The patch used here is
   `p2p-combined-595.112.07.patch` from
   [`iosis3/nvidia-unlock`](https://github.com/iosis3/nvidia-unlock)
   (commit `6919521575ce4fe7ad0c91874e4c8e06b079bb2c`), which carries the
   combined P2P work originally from
   [`aikitoria/open-gpu-kernel-modules`](https://github.com/aikitoria/open-gpu-kernel-modules)
   (with the geohot/5090/NVLink changes). It sets P2P override `0x11`
   (reads+writes), selects BAR1 P2P type, enables `NVreg_EnableResizableBar=1`
   by default, and uses the GH100 BAR1 P2P helpers for the function table.
   The userspace (`libcuda`, `nvidia-smi`, `nvidia-persistenced`) and
   firmware remain the stock 595.112.07 packages.
3. **Keep the 32 GiB BAR1 workaround.** The stock static 1:1 BAR1 peer window
   is only 256 MiB by default (~130 MiB usable); `geforce-bar1-resize` /
   `gbr_layout` gives each card a 32 GiB BAR1 at first boot, so the full 22 GiB
   VRAM window is peer-mappable. The host already has this service and keeps
   `DRIVER_OPTION=off` (static BAR1, no `RMForceStaticBar1=0`), plus
   `iommu=pt`, the `pci=disable_acs_redir=...` list, `module_blacklist=xhci_pci`,
   and `pcie_port_pm=off`.
4. **Alternative evaluated:** the Turing-opt-in
   [`Cinderella-Man/geforce-dynbar1-p2p`](https://github.com/Cinderella-Man/geforce-dynbar1-p2p)
   fork of NVIDIA 620.73.04 uses dynamic BAR1 and per-card
   `RMForceStaticBar1=0`/`RMDynBar1P2PEnable=1` keys; it requires building
   620.73.04 userspace/firmware and Turing is marked opt-in untested. It was
   not needed because the stock 595 open-module static-BAR1 patch works on
   these TU102 cards with the existing 32 GiB BAR1.

## Configuration in `nixos-config`

`hosts/nixos-gpu-host/default.nix` builds the patched stock driver package
from `config.boot.kernelPackages.nvidiaPackages.stable` (595.112.07) by
overriding `passthru.open.patches` with
`hosts/nixos-gpu-host/stock-p2p/p2p-combined-595.112.07.patch`, then selects
it with:

```nix
hardware.nvidia.package = lib.mkForce stockP2pDriver;
hardware.nvidia.open = lib.mkForce true;
```

`stock-p2p` sets `local.gpuUnlock.enable = false`;
`stock-p2p-gpu-unlock` sets it to `true`. The base kernel parameters and
`bar1-resize` service are inherited unchanged. No `nvdriver` kernel modules
or `force_p2p` parameter are loaded in these entries.

## Verification on the host

Under both new entries:

- `nvidia-smi` reports `595.112.07`; `lsmod` shows `nvidia`, `nvidia_uvm`,
  `nvidia_modeset`, `nvidia_drm` (no `nvidia_rs`).
- `nvidia-smi topo -m` shows `NV2` for GPU0-GPU1 and GPU2-GPU3 and `PXB` for
  cross pairs; `nvidia-smi nvlink -s` reports the NVLink links active
  (`25.781 GB/s`).
- `nvidia-smi topo -p2p r` reports **`OK` for all six pairs** (previously only
  the NVLink pairs under stock closed 595).
- `lspci` shows `Region 1 ... [size=32G]` on all four cards.
- No P2P/P2P-capability error lines in `dmesg`.

## Results: 20 new profiles, all deterministic outputs matched

For each of the two new driver configurations, the full vLLM layout matrix
(4 layouts × 2 I/O = 8 profiles) and the Strata matrix (2 I/O profiles) were
run, adding 20 profiles to the previous 60 (now **80 total**). The cross-driver
analyzer reports all checks passed: every vLLM I/O profile matches across all
8 drivers × 4 layouts (32/32 configs each), and every Strata profile matches
across all 8 drivers (8/8 each).

`stock-p2p` single-stream results (prefill / decode tok/s):

| Layout | 4K/128 | 32K/512 |
| --- | ---: | ---: |
| TP2 + dspark | 4733.5 / 425.2 | 5885.9 / 411.4 |
| TP4 + dspark | 5751.1 / 461.9 | 8509.6 / 482.1 |
| TP2xPP2 + dspark | 4008.5 / 420.3 | 6361.2 / 406.1 |
| PP4 + dspark | 3337.0 / 277.0 | 6413.9 / 289.7 |
| Strata | 822.7 / 51.3 | 2471.2 / 47.6 |

`stock-p2p-gpu-unlock` (same layout matrix; GEMM FP16 unlock applies):

| Layout | 4K/128 | 32K/512 |
| --- | ---: | ---: |
| TP2 + dspark | 5217.5 / 427.7 | 6524.4 / 413.1 |
| TP4 + dspark | 6146.0 / 493.1 | 9213.6 / 485.6 |
| TP2xPP2 + dspark | 4278.3 / 423.1 | 6813.6 / 414.4 |
| PP4 + dspark | 3630.7 / 279.3 | 6817.4 / 291.9 |
| Strata | 871.3 / 51.2 | 2644.9 / 47.7 |

For comparison, stock **closed** 595 (NVLink pairs only, cross-pair P2P off)
TP4+DFlash2 was 1916.6 / 294.7 at 4K/128 and 2220.1 / 290.1 at 32K/512;
stock 595 + P2P patch raises TP4 to 5751.1 / 461.9 and 8509.6 / 482.1
(+~3x prefill, +~57–66% decode), while keeping NVLink pairs active. The
nvdriver P2P-on + unlock stack (TP4: 5711.1 / 459.6 at 4K/128, 7745.9 / 479.5
at 32K/512) is very close; the patched stock stack has the extra NVLink pair
path available to TP2 layouts.

Full 80-profile tables are in
[nvdriver-gpu-host.md](nvdriver-gpu-host.md#full-80-profile-matrix-results-2026-12-28),
[qwen4-gpu-host.md](qwen4-gpu-host.md), and
[strata-gpu-host.md](strata-gpu-host.md). Raw results stay on the host under
`/home/tianyixia/model-workspace/bench-results/outputs-stock-p2p/` and
`outputs-stock-p2p-gpu-unlock/`.
