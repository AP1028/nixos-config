{
  config,
  lib,
  pkgs,
  ...
}: let
  user = config.local.username;
  group = config.users.users.${user}.group;
in {
  # 2x Samsung PM9A1 1TB (nvme1n1 + nvme2n1) in a btrfs RAID0 pool.
  # Data is striped (raid0), metadata/system are mirrored (raid1).
  fileSystems."/data" = {
    device = "/dev/disk/by-uuid/df2e5f21-9b33-45a0-bc15-19aa85c50077";
    fsType = "btrfs";
    options = ["defaults" "noatime" "compress=zstd:3" "discard=async"];
  };

  # Periodic scrub to detect and repair corruption where possible.
  services.btrfs.autoScrub = {
    enable = true;
    interval = "weekly";
    fileSystems = ["/data"];
  };

  # Keep the mount point usable and owned by the main user.
  systemd.tmpfiles.rules = [
    "d /data 0775 ${user} ${group} -"
  ];
}
