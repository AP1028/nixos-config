{
  inputs,
  pkgs,
  ...
}: {
  # Flake-managed Clash Verge Rev for hosts that opt into the community flake
  # (asusg16). Macbook uses the nixpkgs-managed module instead.
  imports = [
    ./clash-verge-common.nix
    inputs.clash-verge.nixosModules.default
  ];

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
}
