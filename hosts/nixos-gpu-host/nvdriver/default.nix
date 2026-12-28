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
  version = lib.removePrefix "PROJECT_VERSION := " (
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

  options.local.nvdriverPackage = lib.mkOption {
    type = lib.types.package;
    readOnly = true;
    description = "The nvdriver (nvidia_rs.ko) driver package for explicit nvdriver specialisations.";
  };

  config = {
    # The host default is the stock open 595 driver with the P2P patch and
    # gpu_unlock (see hosts/nixos-gpu-host/default.nix). nvdriver stays
    # available through the nvdriver-* systemd-boot specialisations, which
    # select this package.
    local.nvdriverPackage = nvidiaPackage config.boot.kernelPackages {userspace = "580.178.04";};
  };
}
