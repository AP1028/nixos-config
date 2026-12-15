{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: {
  programs.screen.enable = true;

  imports = [
    ./hardware-configuration.nix
    ./networking
    ./packages

    ../../modules/system/vm-base.nix
    (import ../../modules/system/generation-limit.nix {keep = 5;})
    (import ../../modules/system/i18n.nix {})
    ../../modules/system/substituters.nix

    ../../modules/system/local.nix
    (import ../../modules/system/rebuild-scripts.nix {host = "nixos-service-vm";})

    ../../modules/users/main-user.nix

    ../../modules/hardware/common.nix
    ../../modules/packages/common/vm-common.nix

    ../../modules/users/service.nix

    ../../modules/services/vscode-server.nix
    ../../modules/services/openssh.nix
    ../../modules/services/firewall-open.nix
    (import ../../modules/services/iptables-clash-openwrt.nix {interface = "ens18";})

    ./services/helloneojournautics.nix
    ./services/factorio.nix
    ./services/jzmf-vanilla.nix
    ./services/jzmf-construction.nix
    ./services/jzmf-construction-backup.nix
  ];
}
