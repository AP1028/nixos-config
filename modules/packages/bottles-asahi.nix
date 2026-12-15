# Bottles on aarch64 (Asahi) — one self-contained module.
#
# ## Why this exists
#
# There is no upstream-supported way to run Bottles on Apple Silicon Linux.
# Fedora Asahi Remix only supports Steam/Proton: "we do not support running
# Windows apps outside of Steam as non-proton Wine not yet work on Fedora"
# (docs.fedoraproject.org/en-US/fedora-asahi-remix/x86-support). Flathub's
# com.usebottles.bottles is x86_64-only, nixpkgs' `bottles` cannot evaluate on
# aarch64-linux (multiArch FHS env needs pkgsi686Linux), and Bottles' own arm64
# delivery is the cpak (OCI) package. This module builds the missing stack:
#
#   Bottles (arm64, cpak image)
#     -> cpak sandbox (private rootfs, own IPC/mount/user namespaces)
#       -> muvm microVM (4 KiB pages, because FEX needs them)
#         -> host Mesa through muvm's DRM-native-context virtio-gpu
#
# ## What the module has to work around
#
# 1. A nested X server. cpak's `displayX11` starts Xephyr for the app. Xephyr
#    has no DRI3, and cpak runs the app in a private IPC namespace, so the X
#    shared memory GTK's GL renderer needs cannot work across the two; the
#    window stays black. This module patches cpak (packages/cpak-host-display
#    .patch) so the app keeps muvm's own display (:1) instead. muvm's X11
#    bridge is already the host boundary, DRI3 works there, and the app gets
#    the real asahi GL driver. This also removes the second window.
#
# 2. FEX has no rootfs. x86-64 Windows programs run through FEX, and FEX needs
#    an x86-64 userland (glibc, libX11, ...). Fedora passes erofs images to
#    muvm, which composes a *merged* rootfs in the guest (host root + image).
#    This module builds the erofs from the Fedora rootfs shared with
#    programs.steam-asahi, passes it with `-f`, and enables merged mode (-m).
#    muvm's merge used to panic on NixOS (host /lib64 is a directory, Fedora's
#    is a symlink), hence packages/muvm-merged-rootfs.patch.
#
# 3. cpak cannot see that rootfs or FEX itself. Its sandbox masks /nix/store
#    and /run, so the FEX interpreter's libraries and /run/fex-emu/rootfs are
#    invisible. The module adds read-only cpak filesystem grants for exactly
#    those two paths (see the override in `runtime`).
#
# 4. Bottles' data landed in an ephemeral layer. cpak launches the app with
#    XDG_DATA_HOME pointing at its own store; the design intent is the
#    manifest's $HOME/.local/share/bottles mount, so the module points the app
#    back there and creates the mount point. Without that every launch was a
#    fresh install ("Library file not found").
#
# ## Which runner
#
# Bottles' Soda ARM64 runner is the one that works here: it is a native
# aarch64 Wine and runs x86 Windows programs through FEX. The x86_64 Wine
# runners (kron4ek, caffe, vaniglia, ...) install but cannot initialise a
# prefix: plain Wine under FEX needs the FEX work tracked in FEX-Emu/FEX#4225,
# which Fedora describes as the reason Wine outside Steam is unsupported.
# Pick "Soda" in Bottles' runner list.
#
# Usage:
#   bottles-asahi-install     # first run: fetch Bottles into the guest store
#   bottles-asahi             # launch (GUI + Windows apps in the microVM)
#   bottles-asahi --install   # later: update Bottles
#   bottles-asahi --debug     # same, with GSK/GDK renderer tracing
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.programs.bottles-asahi;

  # GE-Proton pinned in the store. Bottles sees it through a symlink in the
  # runners dir, and FEX gets wine's runtime trees symlinked next to the
  # interpreter: inside cpak's sandbox x86 Wine derives its prefix from the
  # FEX path, so it looks for lib/wine and share/wine there.
  protonRunner =
    pkgs.runCommand "ge-proton11-11" {
      nativeBuildInputs = [pkgs.gnutar pkgs.gzip];
    } ''
      mkdir -p $out
      tar -xzf ${pkgs.fetchurl {
        url = "https://github.com/GloriousEggroll/proton-ge-custom/releases/download/GE-Proton11-11/GE-Proton11-11-x86_64.tar.gz";
        sha256 = "1hd35kzhilwqb2crh33i2nz5r4pv7dzxv2pspfl9lw55mmn9i1da";
      }} -C $out --strip-components=1
    '';

  fexWine = cfg.fex.overrideAttrs (old: {
    postInstall =
      (old.postInstall or "")
      + ''
        ln -sfn ${protonRunner}/files/lib/wine $out/lib/wine
        ln -sfn ${protonRunner}/files/share/wine $out/share/wine
      '';
  });

  origin = "github.com/bottlesdevs/bottles";

  home = config.users.users.${config.local.username}.home;

  # Persisted across VM runs; the ext4 filesystem inside is what cpak's
  # overlay mounts actually use.
  stateDir = "${home}/.local/share/bottles-asahi";
  storeImage = "${stateDir}/store.img";

  # Guest-private paths; the persistence lives in storeImage.
  storeMount = "/run/bottles-asahi/store";
  cpakRoot = "${storeMount}/cpak";

  # XDG_RUNTIME_DIR subdirectory for this microVM's sockets, so it cannot
  # collide with steam-asahi's or cadence-env's.
  muvmRuntimeDir = "bottles-asahi-muvm";

  # Bottles' own data; the cpak manifest bind-mounts exactly these paths.
  bottlesData = "${home}/.local/share/bottles";
  iconsData = "${home}/.local/share/icons";

  # The Fedora x86-64 rootfs FEX needs, shared with programs.steam-asahi so
  # the 1.29 GiB source image is unpacked once.
  fexRootfs = import ../../packages/fex-rootfs.nix {
    inherit lib pkgs;
    inherit (pkgs) stdenvNoCC fetchurl erofs-utils;
  };

  # muvm takes rootfs images as erofs (-f). Building one from the unpacked
  # tree avoids a second download and is a single deterministic step.
  fexErofs =
    pkgs.runCommand "bottles-asahi-fex-rootfs.erofs" {
      nativeBuildInputs = [pkgs.erofs-utils];
    } ''
      mkfs.erofs -zlz4hc --all-root "$out" ${fexRootfs}
    '';

  # The cpak image ships DejaVu only, so CJK text in the Bottles UI and in
  # Wine windows renders as boxes. Point fontconfig at the host's CJK fonts
  # (already visible under the /nix/store grant) while keeping the image's
  # own configuration.
  fontPackages = with pkgs; [
    dejavu_fonts
    noto-fonts-cjk-sans
    noto-fonts-cjk-serif
    sarasa-gothic
    wqy_zenhei
    unifont
    (pkgs.callPackage ../../packages/harmonyos-sans-font.nix {})
  ];

  # Windows applications ask for these names; without the alias fontconfig
  # answers with a Latin-only font and the glyphs come out as boxes.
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

  cjkAliasRules = lib.concatStrings (
    lib.mapAttrsToList (from: to: ''
      <match target="pattern">
        <test qual="any" name="family"><string>${from}</string></test>
        <edit name="family" mode="assign" binding="strong"><string>${to}</string></edit>
      </match>
    '')
    cjkFontAliases
  );

  fontsConf = pkgs.writeText "bottles-asahi-fonts.conf" ''
    <?xml version="1.0"?>
    <!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
    <fontconfig>
      <include ignore_missing="yes">/etc/fonts/fonts.conf</include>
    ${lib.concatMapStrings (font: "  <dir>${font}/share/fonts</dir>\n") fontPackages}
      <dir>/home/tianyixia/.local/share/fonts</dir>
      <cachedir>/home/tianyixia/.cache/fontconfig-bottles</cachedir>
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

  # The image has en_US and zh_CN but no ja_JP. NixOS builds the full archive
  # (en, zh, ja, ...) and it is visible under the /nix/store grant.
  localesArchive = "${config.i18n.glibcLocales}/lib/locale/locale-archive";

  # The guest command's PATH has to expose FEXInterpreter: muvm registers the
  # x86 binfmt handlers from it at boot.
  guestPath = "${fexWine}/bin:/run/current-system/sw/bin:/run/wrappers/bin:/usr/local/bin:/usr/bin:/bin";

  # cpak filesystem grants: the manifest's two paths (so streams survive the
  # container) plus the FEX interpreter's store and the merged FEX rootfs.
  # The whole host home read-write, removable media and /mnt read-write, and
  # the rest of the host read-only at /run/host. "home" already covers the
  # manifest's two paths. cpak masks its own state inside the grant.

  cpakFilesystem = builtins.toJSON [
    {
      path = "home";
      access = "read-write";
    }
    # FEX redirects every x86 path through its merged rootfs. x86 Wine must be
    # able to write there (prefix, temp files) or wineserver cannot start.
    {
      path = "/run/fex-emu";
      access = "read-write";
    }
    {
      path = "/run/user/1000";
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

  # Runs as root inside the freshly booted muvm guest (muvm -x), before the
  # user server starts. loop/mkfs work here: the libkrunfw kernel is built
  # with CONFIG_BLK_DEV_LOOP=y and CONFIG_EXT4_FS=y, /dev is devtmpfs and
  # /dev/loop-control exists.
  guestSetup = pkgs.writeShellScript "bottles-asahi-guest-setup" ''
    set -eu
    MNT=${storeMount}
    IMG=${storeImage}

    ${pkgs.coreutils}/bin/mkdir -p "$MNT"
    if ! ${pkgs.util-linux}/bin/mountpoint -q "$MNT"; then
      # Reuse an existing attachment if the image is already bound.
      loop=$(${pkgs.util-linux}/bin/losetup -j "$IMG" | ${pkgs.coreutils}/bin/cut -d: -f1 | ${pkgs.coreutils}/bin/head -1)
      if [ -z "$loop" ]; then
        loop=$(${pkgs.util-linux}/bin/losetup -f --show "$IMG")
      fi
      if ! ${pkgs.util-linux}/bin/blkid "$loop" >/dev/null 2>&1; then
        # No filesystem signature yet: first run, format it.
        ${pkgs.e2fsprogs}/bin/mkfs.ext4 -q -F "$loop"
      fi
      ${pkgs.util-linux}/bin/mount "$loop" "$MNT"
    fi

    # The wrapper creates the image as the invoking user, so its owner is the
    # uid/gid the guest user has (muvm keeps the host ids).
    owner=$(${pkgs.coreutils}/bin/stat -c '%u:%g' "$IMG")
    ${pkgs.coreutils}/bin/chown "$owner" "$MNT"
    ${pkgs.coreutils}/bin/chmod 755 "$MNT"

    # Give the merged FEX rootfs a /tmp: FEX redirects x86 paths through it
    # and wineserver expects to create its socket directory there.
    ${pkgs.coreutils}/bin/mkdir -p /run/fex-emu/rootfs/tmp 2>/dev/null || true
    ${pkgs.coreutils}/bin/chmod 1777 /run/fex-emu/rootfs/tmp 2>/dev/null || true

    # Bottles is inotify hungry; the libkrun guest defaults are much lower.
    echo 8192 > /proc/sys/fs/inotify/max_user_instances 2>/dev/null || true
    echo 1048576 > /proc/sys/fs/inotify/max_user_watches 2>/dev/null || true
  '';

  # Runs as the invoking user inside the guest. Prepares the guest session,
  # keeps cpak's filesystem grants current, and runs the requested cpak
  # subcommand.
  runtime = pkgs.writeShellScript "bottles-asahi-runtime" ''
    set -eu

    # cpak's whole installation must sit on the ext4 image, or its rootless
    # OverlayFS mount fails against the guest's virtiofs root.
    export CPAK_INSTALLATION_PATH=${cpakRoot}
    export XDG_DATA_HOME=${cpakRoot}/xdg-data
    export XDG_CACHE_HOME=${cpakRoot}/xdg-cache
    export XDG_STATE_HOME=${cpakRoot}/xdg-state
    ${pkgs.coreutils}/bin/mkdir -p "$XDG_DATA_HOME" "$XDG_CACHE_HOME" "$XDG_STATE_HOME"

    export XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(${pkgs.coreutils}/bin/id -u)}"

    # cpak's "containers" WAL is not crash-safe across an abrupt microVM stop
    # (the ext4 image is never unmounted, so the last record can be torn and
    # every later command fails with `wal: corrupt entry ... unexpected EOF`).
    # Container records are per-run state, so drop the segment instead of
    # refusing to start.
    ${pkgs.coreutils}/bin/rm -f ${cpakRoot}/store/db/containers/*.log

    # muvm exposes X11 (its bridge to the host's XWayland) only. The app runs
    # on that display directly: cpak's nested Xephyr has no DRI3 and cannot
    # share memory with the sandboxed app, which is what produced the black
    # window. See packages/cpak-host-display.patch.
    unset WAYLAND_DISPLAY
    export GDK_BACKEND=x11
    export CPAK_X11_HOST_DISPLAY=1

    # FEX: muvm composed the merged x86-64 rootfs at /run/fex-emu/rootfs from
    # the erofs passed with -f. The app needs to be told where it is.
    export FEX_ROOTFS=/run/fex-emu/rootfs
    export FEX_MERGEDROOTFS=1

    # A session bus is expected by GTK/GApplication and by cpak's
    # desktop-bus-proxy (it waits 3s for its upstream before giving up).
    addr=$(${pkgs.dbus}/bin/dbus-daemon --session --fork --print-address 2>/dev/null || true)
    if [ -n "$addr" ]; then
      export DBUS_SESSION_BUS_ADDRESS="$addr"
    fi

    # Bottles must offer the store-pinned Proton runner; a symlink keeps it
    # read-only (Bottles only reads the runner, the prefix lives in the bottle).
    ${pkgs.coreutils}/bin/mkdir -p "$HOME/.local/share/bottles/runners"
    ${pkgs.coreutils}/bin/ln -sfn ${protonRunner} "$HOME/.local/share/bottles/runners/${cfg.wineRunner}"

    export PATH=${guestPath}

    # The guest's /run is private, so the host's removable media is not at
    # /run/media here. /run is world-writable in the guest: point /run/media
    # at muvm's view of the host so the read-write grant lands on the drives.
    if [ -d /run/muvm-host/run/media ] && [ ! -e /run/media ]; then
      ${pkgs.coreutils}/bin/ln -s /run/muvm-host/run/media /run/media
    fi

    # The app runs in cpak's sandbox, which has a private /run and only a
    # handful of store paths, so it cannot see the FEX interpreter's
    # libraries or the merged rootfs. Grant exactly those read-only.
    apply_override() {
      ${cfg.cpak}/bin/cpak override ${origin} \
        --key filesystem \
        --value '${cpakFilesystem}' >/dev/null 2>&1 || true
      ${pkgs.coreutils}/bin/touch "${cpakRoot}/.bottles-fs-override-v2" 2>/dev/null || true
    }

    if [ "''${1:-}" = run ] && [ ! -e "${cpakRoot}/.bottles-fs-override-v2" ]; then
      apply_override
    fi

    ${cfg.cpak}/bin/cpak "$@"
    rc=$?

    # An install/update re-enrols the application, which can drop user
    # overrides; re-apply them and refresh the desktop entry afterwards.
    if [ "''${1:-}" = install ] && [ "$rc" -eq 0 ]; then
      ${pkgs.coreutils}/bin/rm -f "${cpakRoot}/.bottles-fs-override-v2"
      apply_override
    fi

    exit "$rc"
  '';

  # The user-facing entry point on the host.
  wrapper = pkgs.writeShellScriptBin "bottles-asahi" ''
    set -eu

    if [ -z "''${XDG_RUNTIME_DIR:-}" ]; then
      echo "bottles-asahi: XDG_RUNTIME_DIR is not set (run from a graphical session)" >&2
      exit 1
    fi

    action=run
    debug=0
    while [ $# -gt 0 ]; do
      case "$1" in
        --install) action=install; shift ;;
        --debug) debug=1; shift ;;
        *) break ;;
      esac
    done

    # cpak's manifest bind-mounts these two host paths into the sandbox; they
    # must exist or the mount is skipped and Bottles writes its library into
    # the ephemeral container layer.
    ${pkgs.coreutils}/bin/mkdir -p ${bottlesData} ${iconsData}

    # Create the store image as the invoking user so the guest can hand the
    # mount back to the right uid/gid. truncate makes it sparse.
    ${pkgs.coreutils}/bin/mkdir -p ${stateDir}
    if [ ! -f ${storeImage} ]; then
      ${pkgs.coreutils}/bin/truncate -s ${cfg.storeSize} ${storeImage}
    fi

    # Keep this guest out of the way of steam-asahi/cadence-env microVMs.
    iso="$XDG_RUNTIME_DIR/${muvmRuntimeDir}"
    ${pkgs.coreutils}/bin/mkdir -p "$iso"
    ${pkgs.coreutils}/bin/chmod 700 "$iso"
    export XDG_RUNTIME_DIR="$iso"

    # Point cpak's exported desktop entry at this wrapper. cpak writes
    # ~/.local/share/applications/com.usebottles.bottles.desktop on install
    # with Exec set to its own launcher, which would start Bottles outside
    # muvm (no FEX, no 4 KiB pages).
    redirect_desktop_entry() {
      entry="$HOME/.local/share/applications/com.usebottles.bottles.desktop"
      [ -f "$entry" ] || return 0
      ${pkgs.gnused}/bin/sed -i \
        -e "s|^Exec=.*|Exec=/run/current-system/sw/bin/bottles-asahi %U|" \
        -e "s|^TryExec=.*|TryExec=/run/current-system/sw/bin/bottles-asahi|" \
        "$entry"
    }

    if [ "$action" = install ]; then
      ${pkgs.util-linux}/bin/flock -n -E 42 ${stateDir}/.lock \
        ${cfg.muvm}/bin/muvm \
        -x ${guestSetup} \
        -f ${fexErofs} \
        -m \
        -e "HOME=$HOME" \
        -e "PATH=${guestPath}" \
        -- ${runtime} install -y -r ${cfg.release} ${origin} "$@"
      redirect_desktop_entry
      exit 0
    fi



    redirect_desktop_entry

    # Bottles-side glue (sitecustomize): seeds Proton bottle prefixes from the
    # runner's default_pfx (Bottles' own wineboot leaves C: incomplete here)
    # and injects the FEX environment into every command.
    ${pkgs.coreutils}/bin/mkdir -p ${stateDir}/shim
    ${pkgs.coreutils}/bin/install -m 444 ${./bottles-proton-shim.py} ${stateDir}/shim/sitecustomize.py

    renderer="''${BOTTLES_GSK_RENDERER:-${cfg.gskRenderer}}"

    exec ${pkgs.util-linux}/bin/flock -n -E 42 ${stateDir}/.lock \
      ${cfg.muvm}/bin/muvm \
      -x ${guestSetup} \
      -f ${fexErofs} \
      -m \
      -e "HOME=$HOME" \
      -e "PATH=${guestPath}" \
      -- ${runtime} run \
         --env "GSK_RENDERER=$renderer" \
         --env "XDG_DATA_HOME=$HOME/.local/share" \
         --env "PYTHONPATH=${stateDir}/shim" \
         --env "FONTCONFIG_FILE=${fontsConf}" \
         --env "LOCALE_ARCHIVE=${localesArchive}" \
         ''${debug:+--env GSK_DEBUG=renderer --env GDK_DEBUG=gl-debug} \
         ${origin} bottles "$@"
  '';

  installWrapper = pkgs.writeShellScriptBin "bottles-asahi-install" ''
    exec ${wrapper}/bin/bottles-asahi --install "$@"
  '';

  # Same entry name as the upstream .desktop file, so a cpak-exported copy in
  # ~/.local/share/applications (which takes precedence) is the same item
  # after redirect_desktop_entry rewrites it.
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
      description = "Bottles on aarch64-linux via cpak + FEX inside muvm (Asahi)";
      homepage = "https://usebottles.com/";
      license = lib.licenses.gpl3Only;
      platforms = ["aarch64-linux"];
      mainProgram = "bottles-asahi";
    };
  };
in {
  options.programs.bottles-asahi = {
    enable = lib.mkEnableOption ''
      Bottles for aarch64-linux (Asahi): the upstream arm64 cpak package run
      under FEX in a muvm microVM. Only meaningful on aarch64-linux.
    '';

    cpak = lib.mkOption {
      type = lib.types.package;
      default = config.services.cpak.package.overrideAttrs (old: {
        patches =
          (old.patches or [])
          ++ [
            ./cpak-host-display.patch
            # Wineserver keeps its socket in /tmp/.wine-<uid>; create it in the
            # sandbox tmpfs so x86 Wine's server starts (FEX routes the client's
            # mkdir through the merged rootfs, which wineserver does not see).
            ./cpak-wine-tmp.patch
          ];
      });
      defaultText = lib.literalExpression "config.services.cpak.package + host-display patch";
      description = ''
        The cpak runtime used inside the guest, with the patch that keeps the
        application on muvm's display instead of starting Xephyr.
      '';
    };

    muvm = lib.mkOption {
      type = lib.types.package;
      default = pkgs.muvm.overrideAttrs (old: {
        patches = (old.patches or []) ++ [./muvm-merged-rootfs.patch];
      });
      defaultText = lib.literalExpression "pkgs.muvm + merged-rootfs patch";
      description = ''
        The muvm microVM runner. The patch makes its merged FEX rootfs accept
        the top-level type clashes between NixOS's host root and Fedora's
        image (e.g. /lib64).
      '';
    };

    fex = lib.mkOption {
      type = lib.types.package;
      default = pkgs.fex;
      defaultText = lib.literalExpression "pkgs.fex";
      description = "The FEX x86/x86-64 interpreter registered in the guest.";
    };

    release = lib.mkOption {
      type = lib.types.str;
      default = "67.5";
      description = ''
        Bottles release pinned for reproducible installs (the cpak image is
        fetched from the upstream GitHub release tag).
      '';
    };

    storeSize = lib.mkOption {
      type = lib.types.str;
      default = "64G";
      description = ''
        Maximum size of the sparse ext4 image holding the cpak store (Bottles,
        its Wine runner, FEX and the composed roots).
      '';
    };

    wineRunner = lib.mkOption {
      type = lib.types.str;
      default = "ge-proton11-11";
      description = ''
        Bottles runner (directory name under the runners dir) whose wine tree
        is exposed at the FEX prefix, for x86 Wine inside cpak's sandbox.
      '';
    };

    gskRenderer = lib.mkOption {
      type = lib.types.str;
      default = "gl";
      description = ''
        GSK renderer for Bottles' own window. GL is the default because the app
        now runs directly on muvm's display, where DRI3 and the asahi driver
        work; `cairo` is a fallback if a window ever comes up blank.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # The cpak runtime: the it.cpak.SystemAuthority1 D-Bus/polkit service and
    # its systemd units.
    services.cpak.enable = true;

    # Asahi Mesa must be present in the guest (muvm passes the native context
    # through; the guest uses the host's /run/opengl-driver).
    hardware.graphics.enable = true;

    environment.systemPackages = [bottles];
  };
}
