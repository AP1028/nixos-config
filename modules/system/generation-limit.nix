{keep}: {
  config,
  lib,
  ...
}: {
  # configurationLimit only limits systemd-boot menu entries. Old
  # system-*-link generations would otherwise remain GC roots indefinitely.
  boot.loader.systemd-boot.configurationLimit = lib.mkForce keep;

  # Activation runs after the new generation has been created on a switch
  # (and again at boot), so trim the system profile back to the newest keep.
  system.activationScripts.prune-system-generations = {
    deps = ["users"];
    text = ''
      echo "pruning old NixOS system generations, keeping the ${toString keep} newest..."
      ${config.nix.package}/bin/nix-env --profile /nix/var/nix/profiles/system --delete-generations +${toString keep}
    '';
  };
}
