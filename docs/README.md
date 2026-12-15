# Documentation

Runbooks and reports for this configuration. For installation, checks, and
input updates, start with the [root README](../README.md).

## Current guides

- [Bottles on Asahi](bottles-asahi.md) — Bottles/Wine setup on the MacBook.
- [Steam on Asahi](steam-asahi.md) — Steam through a Bottles bottle.
- [Waydroid on Asahi](waydroid-asahi.md) — Android apps on the MacBook.
- [Cadence via FEX/muvm](cadence-fex.md) — running Cadence tools through
  FEX/muvm.
- [Cadence Xwayland freeze](cadence-freeze.md) — root cause and fix notes.
- [Cadence porting notes](cadence-porting.md) — library/packaging details.
- [USC VPN with OpenConnect SSO](usc-vpn-openconnect-sso.md) — VPN login
  setup.
- [VPN split-tunnel setup](vpn-split-tunnel.md) — routing and DNS layout.

## Technical reports

- [Qwen3.8-27B vLLM on 2× RTX 2080 Ti](qwen3.8-27b-vllm-2080ti-report.md) —
  serving and performance notes for `nixos-gpu-host`.

## Archived experiments

These are kept as an engineering record, not as current instructions. They may
reference retired hosts (`nixos-gpu-vm`, `nixos-intel-7700k`), removed
llama.cpp RPC services, and old topologies.

- [llama.cpp RPC cluster](archive/llama-rpc-cluster.md)
- [llama.cpp cluster handoff](archive/llama-cluster-handoff.md)
- [llama.cpp cluster follow-up](archive/llama-cluster-followup-20260810.md)
- [DeepSeek V4 cluster report](archive/deepseek-v4-flash-cluster-report.md)
- [Reims vGPU overview](archive/reims-vgpu.md)
  - [agentic debugging](archive/reims-vgpu-agentic-debugging.md)
  - [black 3D scene investigation](archive/reims-vgpu-black-3d-scene.md)
  - [code assessment](archive/reims-vgpu-code-assessment.md)
  - [compute retire scope](archive/reims-vgpu-compute-retire-scope.md)
  - [compute tag 0x08](archive/reims-vgpu-compute-tag-0x08.md)
  - [sampler fallback](archive/reims-vgpu-sampler-fallback.md)
- [Metal-to-Vulkan scalar aggregate device store](archive/metal2vulkan-scalar-aggregate-device-store.md)

The Reims vGPU code itself is retained under
[`packages/reims-vgpu`](../packages/reims-vgpu).

## Component manuals

- [`hosts/nixos-gpu-host/vllm-manager/README.md`](../hosts/nixos-gpu-host/vllm-manager/README.md)
- [`hosts/nixos-gpu-host/vllm-qwen/README.md`](../hosts/nixos-gpu-host/vllm-qwen/README.md)
- [`packages/ysm-java/README.md`](../packages/ysm-java/README.md)
- [`scripts/attic/README.md`](../scripts/attic/README.md)
- [`vms/macos/README.md`](../vms/macos/README.md)
