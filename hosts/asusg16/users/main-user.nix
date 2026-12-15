{
  config,
  lib,
  pkgs,
  ...
}: {
  imports = [
    ../../../modules/users/main-user.nix
  ];

  users.users.${config.local.username}.extraGroups = [
    "libvirtd"
    "kvm"
    "asusd"
    "uinput"
    "video"
    "input"
  ];

  # Passwordless sudo for the wheel group on this host.
  #
  # This machine is driven over SSH for hackintosh work (EFI/OC kext swaps, ESP
  # repairs, reboots). Each fresh boot otherwise leaves sudo prompting for a
  # password over a non-interactive channel, which blocks unattended work until
  # a human intervenes.
  #
  # Trade-off: anyone holding the account SSH key gets root here. Accepted
  # deliberately for this workstation.
  security.sudo.wheelNeedsPassword = false;

  users.groups.qemu-libvirtd = {};

  users.users.qemu-libvirtd = {
    isSystemUser = true;
    group = "qemu-libvirtd";
    extraGroups = ["kvm"];
  };

  # Baloo content-indexing ~/Projects while agents churn build trees saturated
  # nvme1 (2 TB written, 22 GB index, KWin frozen for seconds). Index names
  # only, skip the agent worktrees, and hard-cap baloo's disk bandwidth so it
  # can never starve the UI again. 100M/20M are per-device cgroup io.max caps.
  home-manager.users.${config.local.username} = {lib, ...}: let
    baloofilerc = pkgs.writeText "baloofilerc" ''
      [Basic Settings]
      Indexing-Enabled=true

      [General]
      dbVersion=2
      only basic indexing=true
      exclude folders[$e]=$HOME/Projects
    '';
  in {
    # DSH's superagent profile is a desktop-only addition; server hosts import
    # modules/home without pulling in the DSH package graph.
    imports = [../../../modules/home/dsh.nix];

    home.activation.balooTuning = lib.hm.dag.entryAfter ["writeBoundary"] ''
      install -Dm600 ${baloofilerc} "$HOME/.config/baloofilerc"
    '';

    xdg.configFile."systemd/user/kde-baloo.service.d/50-io.conf".text = ''
      [Service]
      IOAccounting=true
      IOReadBandwidthMax=/dev/nvme1n1p2 100M
      IOWriteBandwidthMax=/dev/nvme1n1p2 20M
    '';
  };
}
