# lib.nvidiaPackage: a hardware.nvidia.package whose kernel modules are nvdriver's.
#
#   hardware.nvidia.package = inputs.nvdriver.lib.nvidiaPackage config.boot.kernelPackages { };
#
# The userspace (libcuda, libnvidia-ml, GL/Vulkan, nvidia-smi, GSP firmware) stays the stock
# nixpkgs driver, so NixOS's hardware.nvidia module runs unchanged; only `open`/`mod` (the
# kernel modules it installs) are swapped. nixosModules.default supplies the rest of the wiring
# (module aliases and parameters, /dev/nvidia* nodes, the pre-GSP firmware packs) when it sees
# `passthru.nvdriver`.
{
  lib,
  src,
  version,
  revision,
  rustToolchainFor,
  # tools/extract_gv100_firmware.py
  extractor,
}: kernelPackages: {
  # "580.178.04" (built here; nixpkgs does not carry it), an attribute of
  # kernelPackages.nvidiaPackages ("stable", "production", ...), or an NVIDIA driver package for
  # this kernel. 580.178.04 is what nvidia_rs's default GSP-RM path (ga10x_gsp=1) boots on
  # Turing through Blackwell; a 620 userspace moves those GPUs to the gsp_abi=620 path instead.
  userspace ? "580.178.04",
}: let
  inherit (kernelPackages) kernel;

  driver580 = kernelPackages.nvidiaPackages.mkDriver (import ./nvidia-580.nix);

  stock =
    if lib.isDerivation userspace
    then userspace
    else if userspace == driver580.version
    then driver580
    else kernelPackages.nvidiaPackages.${userspace}
      or (throw "nvdriver: kernelPackages.nvidiaPackages has no \"${userspace}\"");

  # GSP-RM wire ABI of each userspace the flake pairs nvidia_rs with (src/nvidia/src/gpu/gsp_image.rs
  # also has 580.196.07 and 620.85.02, not tried through the flake)
  gspAbis = {
    "580.178.04" = 580;
    "620.70.06" = 620;
    "620.73.04" = 620;
  };
  gspAbi =
    gspAbis.${
      stock.version
    }
    or (throw ''
      nvdriver: NVIDIA userspace ${stock.version} is not one nvidia_rs implements (${lib.concatStringsSep ", " (lib.attrNames gspAbis)}).
      Pass `userspace = "580.178.04"`, or a driver package of a supported version.'');

  kmod = kernelPackages.callPackage ./kmod.nix {
    inherit src version revision;
    rustToolchain = rustToolchainFor kernel;
  };

  # from the 580.178.04 installer whatever the userspace; nixosModules.default adds it to
  # hardware.firmware next to the stock GSP firmware
  firmware = kernelPackages.callPackage ./firmware.nix {
    installer = driver580.src;
    inherit extractor;
  };
in
  # an unsupported userspace fails here, not only where gspAbi is read
  builtins.seq gspAbi (stock.overrideAttrs (old: {
    passthru =
      old.passthru
      // {
        # nvidia_rs stands in for nvidia.ko and nvidia-uvm.ko; there is no nvidia-modeset/nvidia-drm
        open = kmod;
        mod = kmod;
        # nvidia_rs is built with -Z cf-protection=branch when the kernel has CONFIG_X86_KERNEL_IBT
        ibtSupport = true;
        nvdriver = {
          inherit kmod firmware gspAbi;
          driverVersion = stock.version;
          # ga10x_gsp=1 boots GSP-RM 580.178.04 whatever the userspace, so only a 580 userspace
          # may use it (README, "Install & Useful Module Options")
          ga10xGsp = gspAbi == 580;
        };
      };
  }))
