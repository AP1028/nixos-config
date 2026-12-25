{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: let
  # The 2019/2020-era Cadence tools need the pre-2026 package set (libpng12,
  # old SONAMEs, ...), so every FHS dependency comes from the frozen
  # nixpkgs-cadence pin instead of the rolling nixpkgs.
  cadencePkgs = inputs.nixpkgs-cadence.legacyPackages.${pkgs.stdenv.hostPlatform.system};

  # ── Helper derivations ──────────────────────────────────────────
  # Cadence's liblog4cxx (IC25.1) needs libapr-1.so.0. nixpkgs' apr has an
  # IFUNC relocation for `modf` (from libm) that crashes inside glibc 2.42's
  # eager-relocation path because libapr doesn't list libm in NEEDED.
  # Adding libm.so.6 to NEEDED fixes the crash (no LD_PRELOAD required —
  # Cadence's saSecurity rejects preloads).
  cds-apr = pkg:
    cadencePkgs.stdenv.mkDerivation {
      pname = "cds-apr-libm";
      version = pkg.version;
      src = pkg;
      nativeBuildInputs = [cadencePkgs.patchelf];
      unpackPhase = "true";
      buildPhase = ''
        mkdir -p $out/lib
        cp -a $src/lib/libapr-1.so.0* $out/lib/
        chmod +w $out/lib/libapr-1.so.0.*
        patchelf --add-needed libm.so.6 $out/lib/libapr-1.so.0.*
      '';
      installPhase = "true";
    };

  # Cadence installation root: the school's exact layout, /tools/cadence, on
  # the dedicated @tools btrfs subvolume — on both hosts, so paths match the
  # lab servers and any shared cds.lib / setup files.
  cdsBase = "/tools/cadence";

  # The viterbi lab servers keep the PDK / std-cell libs in the ee577 class
  # account; every viterbi cds.lib / script references it through
  # $CDS_GPDK45. Provide the exact same path locally (systemd tmpfiles below
  # create the dir and symlink it into the install tree) and point
  # CDS_GPDK45 at it, so ported projects and school setup files resolve
  # identically on both machines.
  viterbiPdkRoot = "/home/ee577@vlab.usc.edu/CDS_GPDK45";

  # x86_64 hosts run the Cadence tools natively inside a frozen FHS env.
  # ── Managed entry points ────────────────────────────────────────
  #
  # Replaced the hand-copied wrappers in /tools/cadence/bin (removed). The
  # profiles below put these bin dirs first on PATH inside the env, so
  # `virtuoso`/`iscape` resolve here.
  # x86_64: cd to the work area (cds.lib is found via cwd) and exec.
  #
  # These scripts run *inside* the env, where the profile prepends the pinned
  # /usr/lib64 to LD_LIBRARY_PATH. Build them with cadencePkgs: a rolling
  # bash (linked against glibc 2.44) loading the pinned glibc 2.42 aborts with
  # "*** stack smashing detected ***". Same for any Nix-generated script that
  # executes in the env.
  cadence-virtuoso = cadencePkgs.writeShellScriptBin "virtuoso" ''
    cd "$HOME/work_gpdk045" || exit 1
    exec "$CDSBASE/IC251/tools/dfII/bin/virtuoso" "$@"
  '';

  # InstallScape launcher. iscape's bundled 32-bit JVM cannot run in the env,
  # so iscape.sh falls back to the system JVM without -Djava.library.path;
  # the LD_LIBRARY_PATH + LD_PRELOAD fix the native-lib lookup (the 2016-built
  # libnativemethods has no PT_GNU_STACK and must be mapped at process startup
  # under glibc >= 2.41).
  cadence-iscape = cadencePkgs.writeShellScriptBin "iscape" ''
    ISCAPE_ROOT="$CDSBASE/iscape"
    ISLIB="$(ls -d "$ISCAPE_ROOT"/iscape.*/lib 2>/dev/null | sort -V | tail -1)"
    if [ -n "$ISLIB" ] && [ -f "$ISLIB/libnativemethods_lnx_64.so" ]; then
      export LD_PRELOAD="$ISLIB/libnativemethods_lnx_64.so''${LD_PRELOAD:+:$LD_PRELOAD}"
      export LD_LIBRARY_PATH="$ISLIB''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    fi
    exec "$ISCAPE_ROOT/iscape/bin/iscape.sh" "$@"
  '';

  # ── FHS environment ─────────────────────────────────────────────

  # buildFHSEnv always injects its own base packages (glibc, coreutils, bash,
  # ...) from the pkgs set it is called on — NOT from targetPkgs. Call it on
  # cadencePkgs so that base matches the pinned glibc 2.42 the rest of the env
  # uses; calling rolling pkgs.buildFHSEnv here mixes a glibc 2.44 base with
  # the pinned glibc 2.42 copied over /usr/lib64/libc.so.6 (coreutils then
  # fails with "version GLIBC_2.43 not found").
  cadence-env-raw = cadencePkgs.buildFHSEnv {
    name = "cadence-env";
    targetPkgs = _: (
      with cadencePkgs; [
        glibc
        zlib
        zstd
        systemd
        pcre2
        nss
        nspr
        gcc-unwrapped.lib
        stdenv.cc.cc.lib
        bash
        tcsh
        ksh
        coreutils
        procps
        xvfb
        gawk
        perl
        python3
        libX11
        libXext
        libXrender
        libXtst
        libXi
        libXrandr
        libXcursor
        libXScrnSaver
        libXcomposite
        libXdamage
        libXfixes
        libxcb
        libxshmfence
        libpciaccess
        pciutils
        libusb1
        motif
        fontconfig
        freetype
        libGLU
        libglvnd
        glib
        pango
        gtk2
        gtk3
        alsa-lib
        xwayland
        nettools
        iproute2
        libnsl
        ncurses5
        libxcrypt-legacy
        expat
        libpng
        libjpeg
        krb5
        e2fsprogs
        numactl # libnuma.so.1 — Spectre 25.1 links it, not bundled with the tool
        psmisc # pstree/killall — Spectre APS supervisor shells out to pstree
        glibc.dev # glibc C headers (/usr/include/math.h ...) — needed by Spectre's
        # bundled cdsgcc when compiling Verilog-A ahdlcmi modules
        libICE
        libSM
        libXmu
        libXt
        libelf
        elfutils
        libpng12
        libXft
        libXinerama
        libuuid
        qt5.qtx11extras
        qt5.qtbase
        libxkbcommon
        dbus
        xcbutilwm
        xcbutilimage
        xcbutilkeysyms
        xcbutilrenderutil
        libxml2
        libXaw
        libtool
        xdpyinfo
        mesa-demos
        openjdk11
        libidn2
        libssh
        openssl # libcrypto.so/libssl.so for ccpDFIIChecker and ccp
        curl # libcurl.so.4 — Quantus (quantus extraction bin) links it
        zeromq # libzmq.so.5 — qrcToOA (extracted-view writer) links it; present
        # as a system lib on the viterbi RHEL servers, so the crash only shows
        # up locally ("runUserCmd", status 139, empty av_extracted)
        apr
        aprutil
        cyrus_sasl
        openldap
        file
        sqlite
        xkeyboard_config # Provides the layout data for XKB
        lsb-release
      ]
    );
    multiPkgs = _: (with cadencePkgs; [
      libxml2
      zlib
      glibc
      libglvnd
      gcc-unwrapped.lib
      libXext
      libX11
      libXtst
      libXi
      libXp
      libpciaccess
      sqlite
    ]);

    extraBuildCommands = ''
      # Cadence's saSecurity parses /proc/self/maps and requires the libc
      # mapping to live under /usr/lib64/libc-* or /lib64/libc-* (nix-store
      # paths are treated as tampering). Place a real libc file at the
      # standard path so the kernel records /usr/lib64/libc.so.6 in the maps.
      rm -f $out/usr/lib64/libc.so.6
      cp ${cadencePkgs.glibc.out}/lib/libc.so.6 $out/usr/lib64/libc.so.6
      chmod 755 $out/usr/lib64/libc.so.6
      mkdir -p $out/usr/lib64
      # ccpDFIIChecker dlopen()s the unversioned libcrypto.so, while the
      # Nix openssl output ships the versioned libcrypto.so.3/libssl.so.3.
      # Provide the unversioned names in the FHS environment's lib dir.
      ln -sf ${cadencePkgs.openssl.out}/lib/libcrypto.so.3 $out/usr/lib64/libcrypto.so
      ln -sf ${cadencePkgs.openssl.out}/lib/libssl.so.3 $out/usr/lib64/libssl.so
      # patched apr under the name Cadence's SuSE/SLES12 symlink expects
      ln -sf ${cds-apr cadencePkgs.apr}/lib/libapr-1.so.0.7.6 $out/usr/lib64/libapr-1.so.0.5.1
      ln -sf ${cds-apr cadencePkgs.apr}/lib/libapr-1.so.0.7.6 $out/usr/lib64/libapr-1.so.0
      # old-SONAME OpenLDAP compat for Cadence's liblog4cxx
      ln -sf ${cadencePkgs.openldap}/lib/libldap.so.2 $out/usr/lib64/libldap_r-2.4.so.2
      ln -sf ${cadencePkgs.openldap}/lib/liblber.so.2 $out/usr/lib64/liblber-2.4.so.2
      # Virtuoso ADE simulation looks for Xvfb at /usr/bin (EXPLORER-9512).
      # xvfb is already in targetPkgs; pin the exact path so the check can
      # never regress.
      ln -sf ${cadencePkgs.xvfb}/bin/Xvfb $out/usr/bin/Xvfb
      # Cadence launcher wrappers (.cdnWrapperIndep) run cds_plat, a csh
      # script with a #!/bin/csh shebang. tcsh is csh-compatible; provide the
      # name in the env's bin dir (in the FHS sandbox /bin -> /usr/bin).
      ln -sf ${cadencePkgs.tcsh}/bin/tcsh $out/usr/bin/csh
    '';
    profile = ''
        export XKB_CONFIG_ROOT=/usr/share/X11/xkb
        export IN_FHS_ENV="cadence-env"
        unset http_proxy https_proxy ftp_proxy rsync_proxy all_proxy HTTP_PROXY HTTPS_PROXY FTP_PROXY RSYNC_PROXY ALL_PROXY no_proxy NO_PROXY
        # C.UTF-8 (not plain C): a POSIX-locale JVM maps filenames as ASCII and
        # blows up on any non-ASCII path (InstallScape file chooser, Java NIO).
        export LANG=C.UTF-8 LC_ALL=C.UTF-8
        export __GLX_VENDOR_LIBRARY_NAME=mesa
        export LIBGL_DRIVERS_PATH="/run/opengl-driver/lib/dri:/run/opengl-driver-32/lib/dri"
        if [ -d /run/opengl-driver/share/glvnd/egl_vendor.d ]; then
          export __EGL_VENDOR_LIBRARY_DIRS="/run/opengl-driver/share/glvnd/egl_vendor.d"
          export __GLX_VENDOR_LIBRARY_DIRS="/run/opengl-driver/share/glvnd/glx_vendor.d"
        fi
        export XLIB_SKIP_ARGB_VISUALS="1"
        # HiDPI: the Cadence tools are X11 apps shown through Xwayland; scale the
        # Qt UI by 1.25 (the asusg16 panel DPI) instead of the default 1x. The
        # FHS env inherits the host's Plasma session env, which may carry
        # per-screen/auto-scale Qt vars that override QT_SCALE_FACTOR. Clear them
        # so the explicit factor wins.
        unset QT_AUTO_SCREEN_SCALE_FACTOR
        unset QT_SCREEN_SCALE_FACTORS
        unset QT_DEVICE_PIXEL_RATIO
        export QT_ENABLE_HIGHDPI_SCALING=1
        export QT_SCALE_FACTOR=1.25
        export QT_SCALE_FACTOR_ROUNDING_POLICY=PassThrough
        # Cadence's bundled Qt5 exports every window menubar to the Plasma
        # global-menu widget: upstream Qt5 creates a QDBusMenuBar whenever the
        # com.canonical.AppMenu.Registrar service is on the session bus
        # (code inside libcdsQt5XcbQpa; there is no env kill-switch in Qt5),
        # and the export breaks when new windows open, leaving no menu
        # anywhere. Point the session bus at a dead address so Qt's DBus
        # connection fails: no registrar → menubars stay attached to the app
        # windows. Cadence tools don't use the session bus for anything else.
        export DBUS_SESSION_BUS_ADDRESS="unix:path=/nonexistent-cadence-env-no-dbus"
        # saSecurity requires the licensing-agent mode disabled and the VSM
        # framework vars set before it will attempt the license checkout.
        export CDS_LIC_USE_AGENT=0
        export VSM_FWK=VSM95011
        export VSM_ITK=VSM12141
        # Licensing + host checks (previously supplied by ~/.cshrc — now here).
        export CDS_LIC_FILE="${cdsBase}/license/license.dat"
        export CDS_LIC_ONLY=1
        export W3264_NO_HOST_CHECK=1
        export CDS_SKIP_OS_CHECK_ON_STARTUP=1
        export LD_LIBRARY_PATH="/usr/lib64:/usr/lib:/run/opengl-driver/lib:/run/opengl-driver-32/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
        # EE477 environment (equivalent of sourcing setup_ee477_ee577a_v2602.csh)
        export CDSBASE="${cdsBase}"
        export CDS_INST_DIR="$CDSBASE/IC251"
        export IC_HOME="$CDS_INST_DIR"
        export CDSHOME="$CDS_INST_DIR"
        export SPECTRE_HOME="$CDSBASE/SPECTRE251"
      export OA_HOME="$CDS_INST_DIR/share/oa"
      # Pin the OA platform name to the x86_64 RHEL80 one expected by the
      # installed OA libraries.
      export OA_SYSNAME=linux_rhel80
        export CDS_AUTO_64BIT=ALL
        export CDS_Netlisting_Mode=Analog
        export SPECTRE_DEFAULTS=-E
      # IC paths BEFORE $SPECTRE_HOME/bin: the spectre tree ships generic
      # utilities (cds_root, cdspython, cdslmd, ...) that would otherwise shadow
      # the IC25.1 versions. spectre/aps themselves only exist in SPECTRE's bin,
      # so putting it last loses nothing.
      for p in "$IC_HOME/bin" "$IC_HOME/tools/bin" "$IC_HOME/tools/dfII/bin" "$SPECTRE_HOME/bin"; do
          case ":$PATH:" in
            *":$p:"*) ;;
            *) PATH="$p:$PATH" ;;
          esac
        done
        # EE477 extras previously duplicated in ~/.cshrc (removed from there):
        # the PDK root ($CDS_GPDK45 — cds.lib and maestro modelFiles reference
        # it so the same files work on the lab machines, which use ~ee577),
        # school-layout compat aliases, and the Incisive/Quantus/Pegasus tools.
        export CDS_GPDK45="${viterbiPdkRoot}"
        export CADHOME="$CDSBASE"
        export CDS="$CDS_INST_DIR" CDSDIR="$CDS_INST_DIR" CADENCE_DIR="$CDS_INST_DIR"
        export CDS_ROOT="$CDS_INST_DIR" CDSROOT="$CDS_INST_DIR"
        export CDS_SPECTRERF_FBENABLE=1
        export CDS_SPECTRE_FBENABLE=1
        export INC_HOME="$CDSBASE/INCISIVE152"
        export QRC_HOME="$CDSBASE/QUANTUS251"
        export PEGASUS_HOME="$CDSBASE/PEGASUS251"
        # Managed virtuoso/iscape entry points first; $CDSBASE/bin stays as the
        # scratch spot for temporary unmanaged scripts; then the 64-bit
        # launchers for the extra tools (tools/bin/irun is a 32-bit ELF).
        export PATH="${cadence-virtuoso}/bin:${cadence-iscape}/bin:${cdsBase}/bin:$PATH"
        for p in "$INC_HOME/tools.lnx86/inca/bin/64bit" "$QRC_HOME/bin" "$PEGASUS_HOME/tools/bin"; do
          case ":$PATH:" in *":$p:"*) ;; *) [ -d "$p" ] && PATH="$p:$PATH" ;; esac
        done
        export PATH
    '';
    runScript = "tcsh";
  };

  # ── Wrapper ─────────────────────────────────────────────────────

  # x86_64: run as the main user in the no-internet group (license
  # daemon / firewall isolation).
  cadence-env = pkgs.writeShellScriptBin "cadence-env" ''
    /run/wrappers/bin/sudo -E -u ${config.local.username} -g no-internet ${cadence-env-raw}/bin/cadence-env "$@"
  '';
in {
  environment.systemPackages = [cadence-env];

  # The ee577-style PDK path (viterbiPdkRoot) exists locally as a symlink into
  # the install tree, so $CDS_GPDK45 resolves identically here and on the
  # viterbi lab servers.
  systemd.tmpfiles.rules = [
    "d /home/ee577@vlab.usc.edu 0755 root root -"
    "L+ /home/ee577@vlab.usc.edu/CDS_GPDK45 - - - - ${cdsBase}/IC251/CDS_GPDK45"
  ];

  # Allow passwordless sudo for the cadence-env wrapper (needed for the
  # no-internet group switch to run the FHS env).
  security.sudo.extraRules = [
    {
      users = [config.local.username];
      runAs = "ALL";
      commands = [
        {
          command = "${cadence-env-raw}/bin/cadence-env";
          options = ["NOPASSWD" "SETENV"];
        }
      ];
    }
  ];
}
