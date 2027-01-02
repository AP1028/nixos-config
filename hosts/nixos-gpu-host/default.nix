{
  config,
  lib,
  pkgs,
  ...
}: let
  # Stock NVIDIA 595 userspace with open kernel modules patched for PCIe BAR1
  # P2P using the nvidia-unlock (iosis3) combined 595.112.07 patch. The
  # userspace and firmware match the stock 595.112.07 package.
  stockDriver = config.boot.kernelPackages.nvidiaPackages.stable;
  stockP2pDriver = stockDriver.overrideAttrs (old: {
    passthru =
      (old.passthru or {})
      // {
        open = old.passthru.open.overrideAttrs (prev: {
          patches = (prev.patches or []) ++ [./stock-p2p/p2p-combined-595.112.07.patch];
        });
      };
  });
in {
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
    ./llama
    ./nvdriver
    ./ninfer
    ./strata
    ./model-control
    ./training
    ./storage.nix
  ];

  # Passwordless sudo for the wheel group: this host is administered over SSH
  # for unattended GPU work, where interactive sudo prompts block automation.
  security.sudo.wheelNeedsPassword = false;

  # Minimal GPU compute base: current NVIDIA driver and CUDA toolkit only.
  hardware.graphics.enable = true;
  services.xserver.videoDrivers = ["nvidia"];

  # The TU102 cards expose USB-C xHCI functions (86:00.2, 89:00.2, 8c:00.2,
  # 8d:00.2) under the same PEX880xx switch root port as the GPUs. If
  # xhci_pci binds them before geforce-bar1-resize runs, gbr_layout refuses
  # to re-lay out the switch port (a bound function below the port), so BAR1
  # stays at 256 MiB. Blacklist xhci_pci for this headless host so the USB-C
  # functions stay unbound while the early layout service runs. (Removing
  # xhci_pci from initrd availableKernelModules instead prevents the host
  # from completing boot, so leave the initrd module set alone.)
  # pcie_port_pm=off keeps the empty PEX880xx downstream/upstream bridge
  # ports runtime-active, so gbr_layout does not refuse the root port for
  # runtime-suspended / D3 switch ports.
  boot.kernelParams = ["module_blacklist=xhci_pci" "pcie_port_pm=off"];

  # Day-to-day/default driver: stock closed-source-NVIDIA userspace 595.112.07
  # with open kernel modules patched for PCIe BAR1 P2P (iosis3 combined
  # patch) plus the gpu_unlock tensor-core unlock. This is the fastest
  # combination; nvdriver is kept as explicit nvdriver-* systemd-boot
  # specialisations for bring-up and benchmarking.
  hardware.nvidia = {
    nvidiaSettings = false;
    package = stockP2pDriver;
    open = true;
  };

  # Keep the tensor-core unlock on by default.
  local.gpuUnlock.enable = true;

  # Keep the known-good stock NVIDIA 595 + gpu_unlock stack as an explicit
  # systemd-boot entry. The previous generation also remains in systemd-boot,
  # but this named entry survives generation pruning and is easy to pick
  # after a failed driver change.
  specialisation.stock-nvidia.configuration = {
    config,
    lib,
    ...
  }: {
    hardware.nvidia.package = lib.mkForce config.boot.kernelPackages.nvidiaPackages.stable;
    hardware.nvidia.open = lib.mkForce false;
    local.gpuUnlock.enable = lib.mkForce true;
  };

  # Benchmark / diagnostic driver configurations. These are explicit
  # systemd-boot entries so the six driver states (stock/nvdriver x P2P
  # on/off x gpu_unlock on/off) can be measured without rebuilding each time.
  specialisation.stock.configuration = {
    config,
    lib,
    ...
  }: {
    hardware.nvidia.package = lib.mkForce config.boot.kernelPackages.nvidiaPackages.stable;
    hardware.nvidia.open = lib.mkForce false;
    local.gpuUnlock.enable = lib.mkForce false;
  };

  # Stock NVIDIA 595 open kernel modules with the aikitoria/iosis3 BAR1 P2P
  # patch. BAR1 is already enlarged to 32 GiB by bar1-resize with the static
  # 32 GiB mapping; these specialisations do not load nvdriver.
  specialisation.stock-p2p.configuration = {
    config,
    lib,
    ...
  }: {
    hardware.nvidia.package = lib.mkForce stockP2pDriver;
    hardware.nvidia.open = lib.mkForce true;
    local.gpuUnlock.enable = lib.mkForce false;
  };

  specialisation.stock-p2p-gpu-unlock.configuration = {
    config,
    lib,
    ...
  }: {
    hardware.nvidia.package = lib.mkForce stockP2pDriver;
    hardware.nvidia.open = lib.mkForce true;
    local.gpuUnlock.enable = lib.mkForce true;
  };

  specialisation.nvdriver-p2p-off.configuration = {
    config,
    lib,
    ...
  }: {
    hardware.nvidia.package = lib.mkForce config.local.nvdriverPackage;
    hardware.nvidia.open = lib.mkForce true;
    hardware.nvdriver.moduleParams.force_p2p = lib.mkForce 0;
    local.gpuUnlock.enable = lib.mkForce false;
  };

  specialisation.nvdriver-p2p-off-gpu-unlock.configuration = {
    config,
    lib,
    ...
  }: {
    hardware.nvidia.package = lib.mkForce config.local.nvdriverPackage;
    hardware.nvidia.open = lib.mkForce true;
    hardware.nvdriver.moduleParams.force_p2p = lib.mkForce 0;
    local.gpuUnlock.enable = lib.mkForce true;
  };

  specialisation.nvdriver-p2p-on.configuration = {
    config,
    lib,
    ...
  }: {
    hardware.nvidia.package = lib.mkForce config.local.nvdriverPackage;
    hardware.nvidia.open = lib.mkForce true;
    local.gpuUnlock.enable = lib.mkForce false;
  };

  specialisation.nvdriver-p2p-on-gpu-unlock.configuration = {
    config,
    lib,
    ...
  }: {
    hardware.nvidia.package = lib.mkForce config.local.nvdriverPackage;
    hardware.nvidia.open = lib.mkForce true;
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
