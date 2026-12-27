{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: {
  # Clash Verge Rev is no longer in nixpkgs (programs.clash-verge and
  # pkgs.clash-verge-rev were removed as unmaintained). The community flake
  # inputs.clash-verge provides both the package and its NixOS module.
  imports = [inputs.clash-verge.nixosModules.default];

  # Clash Verge (Mihomo) with TUN mode for transparent proxying
  programs.clash-verge-rev = {
    enable = true;
    # Use the package built from the flake's own nixpkgs, so it matches the
    # Cachix cache (the flake's module defaults to this too; explicit here).
    package = inputs.clash-verge.packages.${pkgs.stdenv.hostPlatform.system}.default;
    group = "wheel";
    serviceMode = true; # run as systemd service, survives user logout
    tunMode = true; # virtual network device for system‑wide routing
  };

  # The flake module adds its Cachix cache with mkDefault, but comfyui.nix
  # defines extra-substituters at normal priority, which would drop that
  # default on asusg16. Define the cache here so it merges with comfyui's list.
  nix.settings.extra-substituters = [
    "https://clash-verge-nix.cachix.org"
  ];
  nix.settings.extra-trusted-public-keys = [
    "clash-verge-nix.cachix.org-1:g+AqiCs2ufjhX/u3EH82Zwxt29ie3k5eWuep/LFN7qc="
  ];

  networking.firewall = {
    trustedInterfaces = ["Mihomo"]; # allow TUN traffic through firewall
    extraReversePathFilterRules = ''
      iifname { "Mihomo" } accept comment "allow clash tun"
    '';
    allowedUDPPorts = [53];
    allowedTCPPorts = [53];
  };

  # Point DNS to systemd-resolved stub, then resolve all domains via the proxy
  networking.nameservers = ["127.0.0.53"];
  services.resolved = {
    enable = true;
    settings.Resolve.Domains = lib.mkForce ["~."]; # resolver bypass, clash handles DNS
  };
}
