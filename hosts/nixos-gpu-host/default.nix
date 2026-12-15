{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: {
  imports = [
    ./hardware-configuration.nix
    ./networking

    ../../modules/system/vm-base.nix
    (import ../../modules/system/i18n.nix {})
    ../../modules/system/substituters.nix

    ../../modules/system/local.nix
    (import ../../modules/system/generation-limit.nix {keep = 25;})
    (import ../../modules/system/rebuild-scripts.nix {host = "nixos-gpu-host";})

    ../../modules/users/main-user.nix

    ../../modules/hardware/common.nix
    ../../modules/packages/common/vm-common.nix

    ../../modules/services/vscode-server.nix
    ../../modules/services/openssh.nix
    ../../modules/services/firewall-open.nix
    (import ../../modules/services/iptables-clash-openwrt.nix {interface = "eno1";})

    ./gpu.nix
    ./comfyui.nix
    ./vllm-qwen
    ./vllm-manager

    ./packages
  ];

  # mstflint_access = the mst kernel module (provides /dev/mst, needed for
  # NVIDIA/Mellanox firmware updates via mstflint). nixpkgs-built for this
  # host's exact kernel; no manual install required.
  boot.extraModulePackages = [config.boot.kernelPackages.mstflint_access];

  # Passwordless sudo for the wheel group on this host: it is administered
  # over SSH for unattended GPU/vLLM/ComfyUI work, where interactive sudo
  # prompts block automation.
  security.sudo.wheelNeedsPassword = false;

  # nixpkgs added its own `services.comfyui` module (2026-08); the comfyui-nix
  # flake module declares the same option, so keep only comfyui-nix's.
  disabledModules = ["services/misc/comfyui.nix"];
}
