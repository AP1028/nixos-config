{
  config,
  lib,
  ...
}: {
  # configurationLimit only limits systemd-boot menu entries. Old
  # system-*-link generations would otherwise remain GC roots indefinitely.
  boot.loader.systemd-boot.configurationLimit = lib.mkForce 5;

  # Activation runs after the new generation has been created on a switch
  # (and again at boot), so trim the system profile back to the newest 5.
  system.activationScripts.prune-system-generations = {
    deps = ["users"];
    text = ''
      echo "pruning old NixOS system generations, keeping the 5 newest..."
      ${config.nix.package}/bin/nix-env --profile /nix/var/nix/profiles/system --delete-generations +5
    '';
  };
}
