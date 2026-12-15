{
  config,
  lib,
  ...
}: let
  cfg = config.local.home.fastfetch;
in {
  options.local.home.fastfetch.enable = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "Whether to enable fastfetch.";
  };

  config = lib.mkIf cfg.enable {
    programs.fastfetch.enable = true;
  };
}
