# Tensor-core unlock for the RTX 2080 Ti cards (Turing / SM75).
#
# The upstream kernel module runs from the initramfs before the stock nvidia
# driver binds either card.  It unlocks the FP16/BF16/TF32 tensor-core rate and
# the IMLA speed selectors; no patched driver or VBIOS flash is involved.
# Loading the module after nvidia has bound a card is a no-op, so the module is
# loaded in stage 1 and the targets are opted in through the kernel command
# line.
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: let
  src = inputs.gpu-unlock-src;
  firmware = pkgs.callPackage ./firmware.nix {inherit src;};
in {
  options.local.gpuUnlock.enable = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "Load the gpu_unlock initrd module to unlock Turing tensor-core rates.";
  };

  config = lib.mkMerge [
    {
      boot.kernelParams = [
        # nvdriver gates PCIe P2P on the GPU not sitting behind a translating
        # IOMMU (nv_rs_dev_has_translating_iommu). Identity/passthrough DMA lets
        # its default force_p2p=0x11 enable cross-pair P2P through the PEX880xx
        # switch; stock 595 still keeps NVLink-only peer access with this.
        "iommu=pt"
        # Allow PCIe P2P through the external PEX880xx switch. Its downstream
        # ports enable ACS P2P redirect by default, which sends cross-pair TLPs
        # upstream to the root complex (NVIDIA reports those pairs as CNS) and
        # limits cross-pair traffic to the shared host-memory path.
        "pci=disable_acs_redir=0000:82:00.0;0000:82:04.0;0000:82:08.0;0000:82:0c.0;0000:84:00.0;0000:84:10.0;0000:88:00.0;0000:8b:00.0;0000:8b:10.0;0000:8f:14.0;0000:8f:15.0"
      ];
    }
    (lib.mkIf config.local.gpuUnlock.enable {
      hardware.firmware = [firmware];

      boot.extraModulePackages = [
        (config.boot.kernelPackages.callPackage ./kernel-module.nix {inherit src;})
      ];
      boot.initrd.kernelModules = ["gpu_unlock"];
      boot.kernelParams = ["gpu_unlock.targets=all"];
    })
  ];
}
