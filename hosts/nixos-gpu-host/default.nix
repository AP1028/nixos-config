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
    package = config.boot.kernelPackages.nvidiaPackages.stable;
    open = false;
    nvidiaSettings = false;
  };

  environment.systemPackages = with pkgs; [
    config.boot.kernelPackages.nvidiaPackages.stable
    cudaPackages.cudatoolkit
    git
    git-lfs
    nvtopPackages.nvidia
    alejandra
    shellcheck
    pciutils
  ];
}
