# Bottles on aarch64 (Aurora) — thin wrapper around upstream's ARM64 cpak
# package.  Modern Bottles cpak images bundle the ARM64 Soda runner and FEX
# themselves, so on Aurora's 4 KiB user pages no muvm microVM, custom FEX
# rootfs, or Proton shim is needed.  cpak runs natively on the host.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.programs.bottles-asahi;

  origin = "github.com/bottlesdevs/bottles";
  home = config.users.users.${config.local.username}.home;
  stateDir = "${home}/.local/share/bottles-asahi";
  bottlesData = "${home}/.local/share/bottles";
  iconsData = "${home}/.local/share/icons";

  # Keep the sandbox's Bottles data, host media and host files readable,
  # matching the old module's file access, and expose the GPU render node.
  cpakFilesystem = builtins.toJSON [
    {
      path = "home";
      access = "read-write";
    }
    {
      path = "/run/media";
      access = "read-write";
    }
    {
      path = "/mnt";
      access = "read-write";
    }
    {
      path = "host";
      access = "read-only";
    }
    {
      path = "/nix/store";
      access = "read-only";
    }
  ];

  # The cpak image ships DejaVu only; point fontconfig at the host's CJK fonts
  # and alias the Windows font names applications ask for.
  fontPackages = with pkgs; [
    dejavu_fonts
    noto-fonts-cjk-sans
    noto-fonts-cjk-serif
    sarasa-gothic
    wqy_zenhei
    unifont
    (pkgs.callPackage ../../packages/harmonyos-sans-font.nix {})
  ];

  cjkFontAliases = {
    "Microsoft YaHei" = "Noto Sans CJK SC";
    "Microsoft YaHei UI" = "Noto Sans CJK SC";
    "微软雅黑" = "Noto Sans CJK SC";
    "SimSun" = "Noto Sans CJK SC";
    "宋体" = "Noto Sans CJK SC";
    "NSimSun" = "Noto Sans CJK SC";
    "SimHei" = "Noto Sans CJK SC";
    "黑体" = "Noto Sans CJK SC";
    "FangSong" = "Noto Sans CJK SC";
    "仿宋" = "Noto Sans CJK SC";
    "KaiTi" = "Noto Sans CJK SC";
    "楷体" = "Noto Sans CJK SC";
    "Microsoft JhengHei" = "Noto Sans CJK TC";
    "微軟正黑體" = "Noto Sans CJK TC";
    "PMingLiU" = "Noto Sans CJK TC";
    "MingLiU" = "Noto Sans CJK TC";
    "MS Gothic" = "Noto Sans CJK JP";
    "MS PGothic" = "Noto Sans CJK JP";
    "MS UI Gothic" = "Noto Sans CJK JP";
    "MS Mincho" = "Noto Sans CJK JP";
    "MS PMincho" = "Noto Sans CJK JP";
    "Meiryo" = "Noto Sans CJK JP";
    "Meiryo UI" = "Noto Sans CJK JP";
    "Yu Gothic" = "Noto Sans CJK JP";
    "Yu Gothic UI" = "Noto Sans CJK JP";
    "Yu Mincho" = "Noto Sans CJK JP";
    "ＭＳ ゴシック" = "Noto Sans CJK JP";
    "ＭＳ 明朝" = "Noto Sans CJK JP";
  };

  cjkAliasRules = lib.concatStrings (lib.mapAttrsToList (from: to: ''
      <match target="pattern">
        <test qual="any" name="family"><string>${from}</string></test>
        <edit name="family" mode="assign" binding="strong"><string>${to}</string></edit>
      </match>
    '')
    cjkFontAliases);

  fontsConf = pkgs.writeText "bottles-asahi-fonts.conf" ''
    <?xml version="1.0"?>
    <!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
    <fontconfig>
      <include ignore_missing="yes">/etc/fonts/fonts.conf</include>
    ${lib.concatMapStrings (font: "  <dir>${font}/share/fonts</dir>\n") fontPackages}
      <dir>${home}/.local/share/fonts</dir>
      <cachedir>${home}/.cache/fontconfig-bottles</cachedir>
    ${cjkAliasRules}
      <match target="pattern">
        <test name="lang" compare="contains"><string>zh</string></test>
        <edit name="family" mode="prepend" binding="strong"><string>Noto Sans CJK SC</string></edit>
      </match>
      <match target="pattern">
        <test name="lang" compare="contains"><string>ja</string></test>
        <edit name="family" mode="prepend" binding="strong"><string>Noto Sans CJK JP</string></edit>
      </match>
    </fontconfig>
  '';

  localesArchive = "${config.i18n.glibcLocales}/lib/locale/locale-archive";

  cpak = config.services.cpak.package;

  applyOverride = pkgs.writeShellApplication {
    name = "bottles-asahi-apply-override";
    runtimeInputs = [pkgs.coreutils];
    text = ''
      ${cpak}/bin/cpak override ${origin} --key filesystem --value '${cpakFilesystem}'
      ${cpak}/bin/cpak override ${origin} --key deviceDri --value true
      mkdir -p ${stateDir}
      touch ${stateDir}/.override-v3
    '';
  };

  wrapper = pkgs.writeShellScriptBin "bottles-asahi" ''
    set -eu
    action=run
    debug=0
    while [ $# -gt 0 ]; do
      case "$1" in
        --install) action=install; shift ;;
        --debug) debug=1; shift ;;
        *) break ;;
      esac
    done

    mkdir -p ${bottlesData} ${iconsData}

    redirect_desktop_entry() {
      entry="$HOME/.local/share/applications/com.usebottles.bottles.desktop"
      [ -f "$entry" ] || return 0
      ${pkgs.gnused}/bin/sed -i \
        -e "s|^Exec=.*|Exec=/run/current-system/sw/bin/bottles-asahi %U|" \
        -e "s|^TryExec=.*|TryExec=/run/current-system/sw/bin/bottles-asahi|" \
        "$entry"
    }

    if [ "$action" = install ]; then
      ${cpak}/bin/cpak install -y -r ${cfg.release} ${origin} "$@"
      redirect_desktop_entry
      ${applyOverride}/bin/bottles-asahi-apply-override
      exit 0
    fi

    redirect_desktop_entry
    if [ ! -e ${stateDir}/.override-v3 ]; then
      ${applyOverride}/bin/bottles-asahi-apply-override || true
    fi

    renderer="''${BOTTLES_GSK_RENDERER:-${cfg.gskRenderer}}"
    set -- ${origin} bottles "$@"
    if [ "$debug" = 1 ]; then
      exec ${cpak}/bin/cpak run \
        --env "GSK_RENDERER=$renderer" \
        --env "GSK_DEBUG=renderer" \
        --env "GDK_DEBUG=gl-debug" \
        --env "FONTCONFIG_FILE=${fontsConf}" \
        --env "LOCALE_ARCHIVE=${localesArchive}" \
        "$@"
    fi
    exec ${cpak}/bin/cpak run \
      --env "GSK_RENDERER=$renderer" \
      --env "FONTCONFIG_FILE=${fontsConf}" \
      --env "LOCALE_ARCHIVE=${localesArchive}" \
      "$@"
  '';

  installWrapper = pkgs.writeShellScriptBin "bottles-asahi-install" ''
    exec ${wrapper}/bin/bottles-asahi --install "$@"
  '';

  desktopItem = pkgs.runCommand "bottles-asahi-desktop" {} ''
    mkdir -p $out/share/applications
    cat > $out/share/applications/com.usebottles.bottles.desktop <<EOF
    [Desktop Entry]
    Type=Application
    Name=Bottles
    Comment=Run Windows software
    Exec=${wrapper}/bin/bottles-asahi %U
    TryExec=${wrapper}/bin/bottles-asahi
    Terminal=false
    Categories=Utility;Game;Graphics;3DGraphics;Emulator;GNOME;GTK;
    Icon=com.usebottles.bottles
    StartupNotify=true
    StartupWMClass=bottles
    Keywords=wine;windows;gaming;emulate;emulator;game;
    X-GNOME-UsesNotifications=true
    EOF
  '';

  bottles = pkgs.symlinkJoin {
    name = "bottles-asahi";
    paths = [
      wrapper
      installWrapper
      desktopItem
    ];
    meta = {
      description = "Bottles on aarch64-linux via upstream ARM64 cpak package (Aurora)";
      homepage = "https://usebottles.com/";
      license = lib.licenses.gpl3Only;
      platforms = ["aarch64-linux"];
      mainProgram = "bottles-asahi";
    };
  };
in {
  options.programs.bottles-asahi = {
    enable = lib.mkEnableOption ''
      Bottles for aarch64-linux via upstream's ARM64 cpak package. Only
      meaningful on aarch64-linux.
    '';

    release = lib.mkOption {
      type = lib.types.str;
      default = "67.13";
      description = "Bottles release tag passed to cpak install -r.";
    };

    gskRenderer = lib.mkOption {
      type = lib.types.str;
      default = "gl";
      description = "GSK renderer for Bottles' own GTK4 window.";
    };
  };

  config = lib.mkIf cfg.enable {
    # cpak system authority/broker (package, D-Bus, polkit, systemd units).
    services.cpak.enable = true;
    hardware.graphics.enable = true;
    environment.systemPackages = [bottles];
  };
}
