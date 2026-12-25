{
  config,
  lib,
  pkgs,
  ...
}: {
  imports = [
    ./hardware-configuration.nix
    ./hardware

    # /tools: dedicated btrfs subvolume (module shared with asusg16)
    ../../modules/hardware/tools.nix

    ./networking
    ./packages
    ./system
    ./services/sillytavern.nix

    # Android (LineageOS 23.0) in an LXC container, on 16 KiB-page images.
    ./waydroid.nix

    ../../modules/system/local.nix
    (import ../../modules/system/generation-limit.nix {keep = 10;})
    (import ../../modules/system/rebuild-scripts.nix {host = "macbook";})

    ../../modules/users/main-user.nix

    ../../modules/desktop
    (import ../../modules/system/i18n.nix {timezone = null;})
    ../../modules/system/substituters.nix

    ../../modules/services/audio.nix
    ../../modules/services/openssh.nix
    ../../modules/services/strongswan.nix
    ../../modules/services/clash-verge.nix
    (import ../../modules/services/iptables-clash-openwrt.nix {interface = "wlan0";})

    ../../modules/packages/plasma-nm-sso-fix.nix
    ../../modules/packages/inline-snapshot-fix.nix

    ../../modules/env/common.nix
    ../../modules/env/box64-env.nix
    # cadence-env is not included on the macbook: its aarch64 runtime runs
    # FEX inside muvm (the 16K-page workaround).  It remains available for
    # x86_64 hosts (asusg16), and can be re-enabled once migrated to Aurora's
    # native FEX + user4k path.
    ../../modules/env/game-env.nix
    ../../modules/env/no-internet.nix
    ../../modules/system/sudo-env.nix
  ];

  home-manager.backupFileExtension = "hm-backup";
  home-manager.users.${config.local.username} = {
    imports = [../../modules/home ../../modules/home/dsh.nix];
    local.home.fastfetch.enable = false;
  };
}
