{
  pkgs,
  lib,
  ...
}: {
  nix.settings.experimental-features = ["nix-command" "flakes"];
  nixpkgs.config.allowUnfree = true;

  system.stateVersion = "25.11";

  # box64 0.4.4: newer than nixpkgs' 0.4.2 — DynaCache fixes, deferred signal
  # support, reworked Alt Address handling.  This is only the userspace box64
  # stack (box64-env/game-env); the old FEX/muvm overlay used by
  # steam-asahi/bottles-asahi/cadence-env has been removed with the Aurora
  # migration (Aurora's FEX is packaged by the Aurora flake and requests 4K
  # pages itself on the 16K kernel).
  nixpkgs.overlays = [
    (final: prev: {
      box64 = prev.box64.overrideAttrs (old: {
        version = "0.4.4";
        src = prev.fetchFromGitHub {
          owner = "ptitSeb";
          repo = "box64";
          tag = "v0.4.4";
          hash = "sha256-vcF3zYONE1P3DcXoo9PEETMDTA08QQi042SHt+hAT+Q=";
        };
      });
    })
  ];

  # Transparent x86_64 execution via box64.  Used by box64-env/game-env on
  # aarch64: x86_64 binaries in those environments exec the kernel binfmt
  # handler (box64 itself cannot run scripts mid-chain).
  boot.binfmt.registrations.box64 = {
    interpreter = "${pkgs.box64}/bin/box64";
    recognitionType = "magic";
    offset = 0;
    magicOrExtension = "\\x7fELF\\x02\\x01\\x01\\x00\\x00\\x00\\x00\\x00\\x00\\x00\\x00\\x00\\x02\\x00\\x3e\\x00";
    mask = "\\xff\\xff\\xff\\xff\\xff\\xfe\\xfe\\x00\\xff\\xff\\xff\\xff\\xff\\xff\\xff\\xff\\xfe\\xff\\xff\\xff";
  };

  # Bound the time spent waiting for user-session processes that ignore
  # SIGTERM (Electron/Flatpak apps, e.g. io.github.yucling.open-orpheus, and
  # waydroid's session/portal): user@.service otherwise keeps deactivating for
  # its 120s timeout, /run/user/1000 and /home stay busy, and the shutdown
  # looks hung until the power button is held.  10s here, 10s in the user
  # manager for the stuck unit itself; after that both are SIGKILLed.
  systemd.user.settings.Manager.DefaultTimeoutStopSec = "10s";
  systemd.services."user@".serviceConfig.TimeoutStopSec = "10s";
}
