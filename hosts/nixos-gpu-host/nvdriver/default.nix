# nvdriver (nvidia_rs.ko) with the NixOS packaging from unmerged PR #113
# (nouritsu/nvdriver flake, pinned source in flake.nix). The source tree is
# nvdriver/nvdriver master; the packaging files under nix/ and
# tools/bind_dev_nodes.sh are copied from PR #113 so the module gets the
# /dev/nvidia* bind mounts, module aliases and container CDI refresh.
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: let
  inherit (inputs) nvdriver-src rust-overlay;
  # The flake input is a source tree (flake = false) with an outPath attrset.
  # mkDerivation accepts its store path string; the whole tree is fine here
  # (the upstream PR's fileset is only a rebuild optimisation).
  src = "${nvdriver-src}";
  version =
    lib.removePrefix "PROJECT_VERSION := " (
      lib.head (
        lib.filter (lib.hasPrefix "PROJECT_VERSION") (
          lib.splitString "\n" (lib.readFile "${src}/version.mk")
        )
      )
    );
  revision = "4b7278a59ec6c0260c93656e50ace534ba3fb3f6";
  rustChannel = (lib.importTOML "${nvdriver-src}/rust-toolchain.toml").toolchain.channel;
  rustBin = p: rust-overlay.lib.mkRustBin {} p;
  rustToolchainFor = kernel: let
    cpu = kernel.stdenv.hostPlatform.parsed.cpu.name;
  in
    (rustBin pkgs).stable.${rustChannel}.minimal.override {
      targets = ["${cpu}-unknown-none"];
    };
  nvidiaPackage = import ./nix/nvidia-package.nix {
    lib = pkgs.lib;
    inherit src version revision rustToolchainFor;
    extractor = ./tools/extract_gv100_firmware.py;
  };
in {
  imports = [./nix/module.nix];

  hardware.nvidia.open = true;
  hardware.nvidia.package = nvidiaPackage config.boot.kernelPackages {userspace = "580.178.04";};

  # On this 2080 Ti setup nvdriver's default force_p2p=0x11 advertises all-pair
  # PCIe P2P, but CUDA peer enable / IPC then fails with cudaErrorIllegalState
  # (401) in PyTorch copy_ and NCCL (cudaIpcOpenMemHandle). Disable the
  # capability so CUDA/NCCL fall back to host-staged SHM, as on the stock
  # cross-pair path, instead of failing at communication setup.
  hardware.nvdriver.moduleParams.force_p2p = 0;
}
