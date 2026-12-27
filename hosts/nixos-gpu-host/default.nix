{
  config,
  lib,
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
    ./bar1-resize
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

  # The TU102 cards expose USB-C xHCI functions (86:00.2, 89:00.2, 8c:00.2,
  # 8d:00.2) under the same PEX880xx switch root port as the GPUs. If
  # xhci_pci binds them from the initrd, gbr_layout refuses to re-lay out
  # the switch port (a bound function below the port), so BAR1 stays at
  # 256 MiB. Keep xhci_pci out of the initrd; system udev can load it after
  # geforce-bar1-resize has run.
  boot.initrd.availableKernelModules = lib.mkForce [
    "ahci"
    "nvme"
    "usbhid"
    "usb_storage"
    "sr_mod"
  ];

  hardware.nvidia = {
    nvidiaSettings = false;
  };

  # Keep the tensor-core unlock on in the default nvdriver entry again after
  # the mode D (nvdriver without unlock) baseline run.
  local.gpuUnlock.enable = true;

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
