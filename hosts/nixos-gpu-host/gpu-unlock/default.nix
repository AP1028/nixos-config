# Tensor-core unlock for the two RTX 2080 Ti cards (Turing / SM75).
#
# The upstream kernel module runs from the initramfs before the stock nvidia
# driver binds either card.  It unlocks the FP16/BF16/TF32 tensor-core rate and
# the IMLA speed selectors; no patched driver or VBIOS flash is involved.
# Loading the module after nvidia has bound a card is a no-op, so the module is
# loaded in stage 1 and the targets are opted in through the kernel command
# line.
{
  config,
  pkgs,
  inputs,
  ...
}: let
  src = inputs.gpu-unlock-src;
  firmware = pkgs.callPackage ./firmware.nix {inherit src;};
in {
  hardware.firmware = [firmware];

  boot.extraModulePackages = [
    (config.boot.kernelPackages.callPackage ./kernel-module.nix {inherit src;})
  ];
  boot.initrd.kernelModules = ["gpu_unlock"];
  boot.kernelParams = ["gpu_unlock.targets=all"];
}
