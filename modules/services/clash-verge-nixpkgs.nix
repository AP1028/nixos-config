{pkgs, ...}: {
  imports = [./clash-verge-common.nix];

  # Nixpkgs-managed Clash Verge Rev. The macbook nixpkgs pin still ships
  # clash-verge-rev 2.5.2 (the version currently running) with its
  # programs.clash-verge module and binary-cache coverage; do not import the
  # clash-verge flake on this host.
  programs.clash-verge = {
    enable = true;
    package = pkgs.clash-verge-rev;
    group = "wheel";
    serviceMode = true; # run as systemd service, survives user logout
    tunMode = true; # virtual network device for system‑wide routing
  };
}
