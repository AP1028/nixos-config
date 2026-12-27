{
  config,
  pkgs,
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

    ../../modules/packages/common/vm-common.nix

    ../../modules/services/openssh.nix
    ../../modules/services/firewall-open.nix
    (import ../../modules/services/iptables-clash-openwrt.nix {interface = "eno1";})

    ./gpu-unlock
    ./vllm
    ./nvdriver
    ./strata
    ./model-control
    ./training
  ];

  # Passwordless sudo for the wheel group: this host is administered over SSH
  # for unattended GPU work, where interactive sudo prompts block automation.
  security.sudo.wheelNeedsPassword = false;

  # Minimal GPU compute base: current NVIDIA driver and CUDA toolkit only.
  hardware.graphics.enable = true;
  services.xserver.videoDrivers = ["nvidia"];
  hardware.nvidia = {
    nvidiaSettings = false;
  };

  # Mode D baseline: nvdriver without gpu_unlock. The stock fallback entry
  # below explicitly re-enables gpu_unlock, so stock+boot stays the known-good
  # state with tensor unlock.
  local.gpuUnlock.enable = false;

  # Keep the known-good stock NVIDIA 595 + gpu_unlock stack as an explicit
  # systemd-boot entry next to the default nvdriver entry. The previous
  # generation also remains in systemd-boot, but this named entry survives
  # generation pruning and is easy to pick after a failed nvdriver bring-up.
  specialisation.stock-nvidia.configuration = {config, lib, ...}: {
    hardware.nvidia.package = lib.mkForce config.boot.kernelPackages.nvidiaPackages.stable;
    hardware.nvidia.open = lib.mkForce false;
    local.gpuUnlock.enable = lib.mkForce true;
  };

  environment.systemPackages = with pkgs; [
    config.hardware.nvidia.package
    cudaPackages.cudatoolkit
    git
    git-lfs
    nvtopPackages.nvidia
    alejandra
    shellcheck
    pciutils
  ];
}
