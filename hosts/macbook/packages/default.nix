{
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
    ../../../modules/packages/flatpak-netease.nix
    ../../../modules/packages/apfs.nix
  ];

  programs.nix-ld.enable = true;
  # steam-asahi and bottles-asahi are intentionally not included on the
  # macbook: both boot a 4K-page muvm microVM because the old FEX stack could
  # not run on the 16K kernel.  Aurora runs FEX natively with per-process 4K
  # user pages (user4k=on / userpages), so this stack can be replaced later
  # with Aurora's native Steam/FEX instead of muvm.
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
