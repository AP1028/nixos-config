{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: {
  # Cap parallel build cores: heavy derivations (torch) would
  # otherwise peg every core while gaming. 8 cores max.
  nix.settings.cores = 8;

  imports = [
    ./hardware-configuration.nix
    ./kernel
    ./networking
    ./packages
    ./system

    ../../modules/system/local.nix
    (import ../../modules/system/generation-limit.nix {keep = 10;})
    (import ../../modules/system/rebuild-scripts.nix {host = "asusg16";})

    ./hardware/nvme-vfio.nix
    ./hardware/scripts.nix

    ./comfyui.nix

    ../../modules/hardware/nvidia.nix
    ../../modules/hardware/cardwire.nix
    ../../modules/hardware/i915-sriov.nix
    ../../modules/hardware/secureboot.nix
    ../../modules/hardware/asusctl.nix
    ../../modules/hardware/virtualization.nix
    ../../modules/hardware/bridge.nix
    ../../modules/hardware/common.nix
    ../../modules/hardware/flydigi.nix
    ../../modules/hardware/tools.nix

    ../../modules/desktop
    (import ../../modules/system/i18n.nix {timezone = null;})
    ../../modules/system/substituters.nix

    ../../modules/services/audio.nix
    ../../modules/services/pwsp.nix
    ../../modules/services/clash-verge.nix
    ../../modules/services/sunshine.nix
    ../../modules/services/upnp-port-forward.nix
    ../../modules/services/openssh.nix
    ../../modules/services/firewall-open.nix
    (import ../../modules/services/iptables-clash-openwrt.nix {interface = "wlan0";})
    ../../modules/services/iptables-parsec-vm.nix
    ../../modules/services/vscode-server.nix
    ../../modules/services/strongswan.nix
    ../../modules/services/samba.nix
    ../../modules/services/uudeck.nix

    ../../modules/packages/plasma-nm-sso-fix.nix
    ../../modules/packages/inline-snapshot-fix.nix
    ../../modules/packages/riscv-pk-fix.nix
    ../../modules/packages/ltrace-fix.nix

    ./users

    ../../modules/env/xilinx-env.nix
    ../../modules/env/synopsys-env.nix
    ../../modules/env/cadence-env.nix
    ../../modules/env/matlab-env.nix
    ../../modules/env/game-env.nix
    ../../modules/env/common.nix
    ../../modules/env/no-internet.nix
    ../../modules/system/sudo-env.nix
    ../../modules/system/session-scripts.nix
  ];

  # nixpkgs added its own `services.comfyui` module (2026-08); the comfyui-nix
  # flake module declares the same option, so keep only comfyui-nix's.
  disabledModules = ["services/misc/comfyui.nix"];
}
