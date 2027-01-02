{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: {
  programs.screen.enable = true;

  # fastapi-dls (the internal vGPU license server) still depends on
  # python-jose 3.5.0, which nixpkgs marks insecure (CVE-2026-120459) and has
  # no fixed release. It is only used on this internal host for license JWTs,
  # so allow exactly that package here and replace the dependency when
  # upstream provides a fixed release.
  nixpkgs.config.permittedInsecurePackages = [
    "python3.13-python-jose-3.5.0"
  ];

  imports = [
    ./hardware-configuration.nix
    ./networking
    ./packages

    ../../modules/system/vm-base.nix
    (import ../../modules/system/generation-limit.nix {keep = 5;})
    (import ../../modules/system/i18n.nix {})
    ../../modules/system/substituters.nix

    ../../modules/system/local.nix
    (import ../../modules/system/rebuild-scripts.nix {host = "nixos-essential-vm";})

    ../../modules/users/main-user.nix

    ../../modules/hardware/common.nix
    ../../modules/packages/common/vm-common.nix

    ../../modules/services/openssh.nix
    ../../modules/services/firewall-open.nix
    (import ../../modules/services/iptables-clash-openwrt.nix {interface = "ens18";})

    ./services/openvpn.nix
    ./services/wireguard.nix
    ./services/xray-vless.nix
    ./services/noip-duc.nix
    ./services/fastapi-dls.nix
  ];
}
