# Enlarge BAR1 to at least VRAM on the four 2080 Ti 22 GB cards at early
# boot, before nvdriver binds. The PEX880xx switch needs gbr_layout to
# re-lay out its 64-bit prefetchable windows; on boot failure gbr_layout
# rolls back and the cards stay at hardware power-on BAR1 (safe recovery).
#
# Why: nvdriver's Turing/GA10x UVM peer mapping (ga10x_peer_bar1) only maps
# a peer's VRAM through the peer's static 1:1 BAR1 window. With the stock
# 256 MiB BAR1, CUDA peer/IPC mappings for normal allocations fail with
# CUDA error 401 even though p2p capability is advertised. A 32 GiB BAR1
# makes the whole 22 GiB VRAM peer-mappable, so the PEX switch can carry
# real CUDA/NCCL P2P traffic.
{
  config,
  lib,
  pkgs,
  ...
}: let
  gbrLayout = config.boot.kernelPackages.callPackage ./gbr-layout.nix {};

  geforceBar1Resize =
    pkgs.runCommand "geforce-bar1-resize" {
      nativeBuildInputs = [pkgs.makeWrapper];
    } ''
      install -Dm755 ${./geforce-bar1-resize} $out/libexec/geforce-bar1-resize
      substituteInPlace $out/libexec/geforce-bar1-resize \
        --replace-fail '#!/bin/bash' '#!${pkgs.bash}/bin/bash'
      makeWrapper $out/libexec/geforce-bar1-resize $out/bin/geforce-bar1-resize \
        --prefix PATH : ${lib.makeBinPath [
        pkgs.bash
        pkgs.coreutils
        pkgs.gnused
        pkgs.gawk
        pkgs.gnugrep
        pkgs.pciutils
        pkgs.kmod
        pkgs.util-linux
        pkgs.findutils
      ]}
    '';
in {
  boot.extraModulePackages = [gbrLayout];

  environment.etc."geforce-bar1-resize.conf".text = ''
    CARDS="0000:86:00.0 0000:89:00.0 0000:8c:00.0 0000:8d:00.0"
    EXCLUDE=""
    SIZE=32G
    ROUTE=auto
    LAYOUT=auto
    DRIVER_OPTION=off
    CONSOLE=skip
    LOG=/var/log/geforce-bar1-resize.log
  '';

  # Same ordering as upstream systemd/geforce-bar1-resize.service: run before
  # systemd-modules-load and udev coldplug can bind nvidia_rs or stock nvidia.
  systemd.services.geforce-bar1-resize = {
    description = "Enlarge GeForce BAR1 to at least VRAM before the GPU driver binds";
    unitConfig.DefaultDependencies = false;
    after = ["systemd-journald.socket"];
    before = ["systemd-modules-load.service" "systemd-udev-trigger.service"];
    wantedBy = ["sysinit.target"];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${geforceBar1Resize}/bin/geforce-bar1-resize boot";
      RemainAfterExit = true;
      TimeoutStartSec = 60;
      KillMode = "mixed";
      StandardOutput = "journal";
      StandardError = "journal";
    };
  };
}
