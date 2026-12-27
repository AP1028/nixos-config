{
  config,
  lib,
  pkgs,
  ...
}: let
  # DaVinci Resolve 21.2.2's source archive is ~2.4GB and downloads at roughly
  # 120 KiB/s here; the store already has this fully wrapped 21.2 package from
  # the previous system generation. Reuse it rather than re-downloading the
  # upstream archive. Restore the nixpkgs package + Cardwire wrapper once a
  # fast source or binary cache is available.
  davinci-resolve-wrapped =
    builtins.storePath "/nix/store/j290wvphz95pzmzfczxdi2barp1r6zw5-davinci-resolve-wrapped";
in {
  environment.systemPackages = with pkgs; [
    davinci-resolve-wrapped
  ];
}
