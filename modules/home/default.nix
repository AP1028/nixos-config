{
  config,
  pkgs,
  ...
}: {
  imports = [ ./fastfetch ./zsh ./dsh.nix ];

  home = {
    stateVersion = "25.05";
    packages = [
    ];
  };

  programs = {
    home-manager.enable = true;
  };
}
