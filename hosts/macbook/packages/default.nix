{
  lib,
  pkgs,
  inputs,
  ...
}: let
  wechat-uos-wrapped = pkgs.symlinkJoin {
    name = "wechat-uos-desktop-fix";
    paths = [pkgs.wechat-uos];
    postBuild = ''
      rm -f $out/share/applications/*.desktop
      cp ${pkgs.wechat-uos}/share/applications/*.desktop $out/share/applications/
      chmod +w $out/share/applications/*.desktop
      sed -i "s|^Exec=.*|Exec=$out/bin/wechat-uos %U|" $out/share/applications/*.desktop
    '';
  };

  # Pinned so LibreOffice comes from the binary cache instead of a multi-hour
  # aarch64 source build; see the nixpkgs-libreoffice comment in flake.nix.
  libreoffice = inputs.nixpkgs-libreoffice.legacyPackages.${pkgs.stdenv.hostPlatform.system}.libreoffice-qt-stable;

  # DeepSeek Harness (dsh CLI + Electron desktop). Native aarch64 build:
  # upstream ships linux-arm64 runtime and native-addon assets.
  dsh = pkgs.callPackage ../../../packages/deepseek-harness {
    deepseek-harness-master =
      inputs.nixpkgs-master.legacyPackages.${pkgs.stdenv.hostPlatform.system}.deepseek-harness;
    deepseek-harness-src = inputs.deepseek-harness-src;
  };
in {
  imports = [
    ../../../modules/packages/opencode.nix
    ../../../modules/packages/bottles-asahi.nix
    ../../../modules/packages/flatpak-netease.nix
    ../../../modules/packages/apfs.nix
  ];

  programs.nix-ld.enable = true;

  # Native ARM64 Steam from Aurora, plugged into the upstream NixOS
  # programs.steam module.  Aurora's package wraps Valve's ARM64 client in
  # its own 4 KiB/userpages launcher and bundles Aurora Proton/FEX, so the
  # old steam-asahi muvm stack is gone.  The upstream module assumes an x86
  # host and forces 32-bit graphics/audio; Aurora's own module turns those
  # off on aarch64 (see its modules/steam.nix).
  programs.steam = {
    enable = true;
    package = inputs.aurora.packages.${pkgs.stdenv.hostPlatform.system}.steam;
  };
  hardware.graphics.enable32Bit = lib.mkForce false;
  services.pipewire.alsa.support32Bit = lib.mkForce false;
  services.pulseaudio.support32Bit = lib.mkForce false;

  programs.bottles-asahi.enable = true;
  services.flatpak.enable = true;

  environment.systemPackages = with pkgs; [
    wget
    git
    fastfetch
    brave

    # Official Discord ships no Linux aarch64 build; vesktop is the native
    # Electron client around discord.com (Vencord built in).
    vesktop

    nmap
    zenmap

    vscode
    neovim
    nixd
    alejandra
    shellcheck

    tmux
    gcc
    clang
    gnumake
    universal-ctags
    distrobox
    libnotify

    aircrack-ng
    usbutils
    pciutils
    iw
    wirelesstools

    smartmontools
    powertop

    (python3.withPackages (ps:
      with ps; [
        tkinter
        dbus-python
        pygobject3
      ]))

    wechat-uos-wrapped
    go-musicfox
    libreoffice
    kdePackages.okular
    gimp3-with-plugins
    krita
    marktext
    moonlight-qt
    bilibili

    # Prism Launcher with the asusg16 multi-JDK set, adapted for aarch64:
    # graalvm-ce_21 has no aarch64 build on this nixpkgs, so it is replaced
    # by the default graalvm-ce; temurin and graalvm-oracle are native arm64.
    (prismlauncher.override {
      jdks = with pkgs; [
        temurin-bin-8
        temurin-bin-17
        temurin-bin-21
        temurin-bin-25
        graalvmPackages.graalvm-oracle_17
        graalvmPackages.graalvm-oracle_25
        graalvmPackages.graalvm-ce
      ];
    })

    htop
    killall
    mpv

    dsh

    openvpn
    tigervnc
    box64
    gamescope
    gdb
  ];
}
