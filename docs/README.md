# Documentation

Runbooks and archived reports for this configuration. For installation, checks, and
input updates, start with the [root README](../README.md).

## Current guides

> The MacBook migrated from `nixos-apple-silicon` to Aurora NixOS (Aurora
> kernel with per-process 4 KiB user pages via `user4k=on`). The old
> muvm-based Steam/Bottles/Cadence stack is no longer included on the MacBook;
> those guides are kept for reference and for the x86_64 host where relevant.

- [Bottles on Asahi](bottles-asahi.md) — Bottles/Wine setup on the MacBook
  (currently not included; muvm-based).
- [Steam on Asahi](steam-asahi.md) — Steam through a Bottles bottle
  (currently not included; muvm-based).
- [Waydroid on Asahi](waydroid-asahi.md) — Android apps on the MacBook
  (still enabled; Aurora kernel requires the binder config patch in
  `hosts/macbook/waydroid.nix`).
- [Cadence via FEX/muvm](cadence-fex.md) — running Cadence tools through
  FEX/muvm (currently not included on the MacBook; x86_64 host unaffected).
- [Cadence Xwayland freeze](cadence-freeze.md) — root cause and fix notes.
- [Cadence porting notes](cadence-porting.md) — library/packaging details.
- [USC VPN with OpenConnect SSO](usc-vpn-openconnect-sso.md) — VPN login
  setup.
- [VPN split-tunnel setup](vpn-split-tunnel.md) — routing and DNS layout.
- [Qwen4-35B-A3B on nixos-gpu-host](qwen4-gpu-host.md) — Turing tensor
  unlock, Docker vLLM runtime, model weights, launch, and benchmark.
- [Strata and Qwen3.8-Flash-Next on nixos-gpu-host](strata-gpu-host.md) —
  upstream Turing engine, NVFP4 model weights, 1M-context Docker runtime, API,
  and benchmark.
- [Model Control on nixos-gpu-host](model-control-gpu-host.md) — universal
  model-control web UI and unified OpenAI-compatible API fronting vLLM and
  Strata, including profile/runtime extension notes.
- [nvdriver, CUDA P2P, and driver benchmarks on nixos-gpu-host](nvdriver-gpu-host.md) —
  nvdriver 580.178.04 + gpu_unlock stack, 32 GiB BAR1 resize, all-pair PCIe
  P2P through the PEX880xx switch, stock systemd-boot fallback, and the
  mode A–E vLLM/Strata benchmark results.
- [External TLS on nixos-webapp-vm](webapp-external-tls.md) — stable
  self-signed certificate/key pair, HSTS behavior, renewal, and verification.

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

- [`packages/ysm-java/README.md`](../packages/ysm-java/README.md)
- [`scripts/attic/README.md`](../scripts/attic/README.md)
- [`vms/macos/README.md`](../vms/macos/README.md)
