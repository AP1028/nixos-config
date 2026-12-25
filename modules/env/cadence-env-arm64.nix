# Cadence IC25 on aarch64 (Aurora): native FEX with per-process 4 KiB user
# pages, no muvm microVM and no box64.
#
# Aurora's FEX requests 4 KiB pages for itself through the kernel's
# PR_AURORA_SET_DEFAULT_PAGE_SIZE/EXEC_PAGE_SIZE interface (PageSizeExec), so
# FEX runs directly on the 16 KiB kernel.  FEX still needs an x86-64 rootfs;
# we build a minimal directory rootfs from the pinned nixpkgs-cadence x86
# libraries plus native x86-64 userland tools, with real files (FEX confines
# symlinks to the rootfs).  The x86 tools run inside FEX, so `uname -m` is
# overridden by a tiny rootfs script to report x86_64 just like the old guest.
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: let
  cadencePkgs = inputs.nixpkgs-cadence.legacyPackages.${pkgs.stdenv.hostPlatform.system};
  # Same nixpkgs revision, native x86_64 packages (substituted from
  # cache.nixos.org) for the small userland inside the FEX rootfs.
  cadenceX86 = inputs.nixpkgs-cadence.legacyPackages.x86_64-linux;
  # FEX binaries come from Aurora's fork: it requests 4 KiB pages itself.
  # The pinned testing FEX still misses the segment-base fix for vector
  # non-temporal/GPR-FPR stores that Cadence's saSecurity/VSM TLS triggers, so
  # apply the same fix the old FEX 2610 package carried.
  fex = inputs.aurora.packages.${pkgs.stdenv.hostPlatform.system}.fex.overrideAttrs (old: {
    patches = (old.patches or []) ++ [./fex-fs-segment-store-fix.patch];
  });

  cdsBase = "/tools/cadence";
  viterbiPdkRoot = "/home/ee577@vlab.usc.edu/CDS_GPDK45";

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

  x86 = cadencePkgs.pkgsCross.gnu64;

  x86LibPkgs = [
    x86.glibc
    x86.zlib
    x86.zstd
    x86.pcre2
    x86.nss
    x86.nspr
    x86.gcc-unwrapped.lib
    x86.openssl
    x86.expat
    x86.ncurses
    x86.sqlite
    x86.libffi
    x86.readline
    x86.bzip2
    x86.xz
    x86.krb5.lib
    x86.e2fsprogs.out
    x86.alsa-lib
    x86.libusb1
    x86.dbus
    x86.cyrus_sasl
    x86.openldap
    x86.file
    x86.libpciaccess
    (cds-apr x86.apr)
    x86.aprutil
    x86.libX11
    x86.libXext
    x86.libXrender
    x86.libXtst
    x86.libXi
    x86.libXrandr
    x86.libXcursor
    x86.libXcomposite
    x86.libXdamage
    x86.libXfixes
    x86.libXp
    x86.libXau
    x86.libXdmcp
    x86.libXScrnSaver
    x86.libxcb
    x86.libxshmfence
    x86.libICE
    x86.libSM
    x86.libXmu
    x86.libXt
    x86.libXft
    x86.libXinerama
    x86.libXaw
    x86.fontconfig
    x86.freetype
    x86.libGLU
    x86.libglvnd
    x86.motif
    x86.libpng
    x86.libjpeg
    x86.libxml2
    x86.elfutils.out
    x86.glib
    x86.pango
    x86.gtk2
    x86.gtk3
  ];

  fexExtraX86LibPkgs = [
    x86.openblas
    x86.gfortran.cc.lib
    x86.libxcrypt-legacy
    x86.libnsl
    x86.libuuid
    x86.libelf
    x86.numactl
    x86.systemd
    x86.libxkbcommon
    x86.xcbutilwm
    x86.xcbutilimage
    x86.xcbutilkeysyms
    x86.xcbutilrenderutil
    x86.pciutils
    x86.libidn2
    x86.libssh
    x86.curl.out
    x86.xcbutil
  ];

  x86Coreutils = cadenceX86.coreutils;
  x86Tools = with cadenceX86; [
    bashInteractive
    gawk
    gnugrep
    gnused
    gnumake
    hostname
    ksh
    psmisc
    procps
    tcsh
  ];

  # x86_64 scripts that run inside the FEX rootfs.  They use /bin/sh, which
  # is the x86_64 bash in the rootfs, so everything stays inside FEX.
  virtuosoWrapper = pkgs.writeText "cadence-virtuoso-arm64" ''
    #!/bin/sh
    IC="$CDSBASE/IC251"
    export LD_LIBRARY_PATH="$IC/share/oa/lib/lnx86/opt:$IC/tools.lnx86/lib/64bit:$IC/tools.lnx86/lib:$IC/tools.lnx86/sev/lib/64bit:$IC/tools.lnx86/hdf5/lib/64bit:$IC/tools.lnx86/lz4/lib/64bit:$IC/tools.lnx86/python/64bit/lib:$IC/tools.lnx86/TPtools/grpc/lib64:$IC/tools.lnx86/TPtools/boost/lib/64bit:$IC/tools.lnx86/extraction/lib/64bit:$IC/tools.lnx86/leveldb/lib/64bit:$IC/tools.lnx86/Qt/v5/64bit/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    export PATH="$IC/bin:$IC/tools/bin/64bit:$IC/tools/bin:$IC/tools/dfII/bin:$PATH"
    cd "$HOME/work_gpdk045" || exit 1
    "$IC/tools.lnx86/dfII/bin/64bit/virtuoso" "$@"
    rc=$?
    /bin/cadence-env-cleanup 1 2>/dev/null
    exit $rc
  '';

  iscapeWrapper = pkgs.writeText "cadence-iscape-arm64" ''
    #!/bin/sh
    ISCAPE_ROOT="$CDSBASE/iscape"
    ISLIB="$(ls -d "$ISCAPE_ROOT"/iscape.*/lib 2>/dev/null | sort -V | tail -1)"
    if [ -n "$ISLIB" ] && [ -f "$ISLIB/libnativemethods_lnx_64.so" ]; then
      export LD_PRELOAD="$ISLIB/libnativemethods_lnx_64.so''${LD_PRELOAD:+:$LD_PRELOAD}"
      export LD_LIBRARY_PATH="$ISLIB''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    fi
    exec "$ISCAPE_ROOT/iscape/bin/iscape.sh" "$@"
  '';

  unameWrapper = pkgs.writeText "cadence-uname-arm64" ''
    #!/bin/sh
    if [ "$#" -eq 1 ] && [ "$1" = "-m" ]; then
      echo x86_64
      exit 0
    fi
    exec /usr/libexec/uname "$@"
  '';

  # Kill Cadence's per-session daemons only when the last tcsh session ends.
  # Runs inside FEX; /proc is the host procfs through FEX's fallback open.
  cleanupScript = pkgs.writeText "cadence-env-cleanup-arm64" ''
    #!/bin/sh
    MAX="''${1:-0}"
    [ "$(/bin/pgrep -cx tcsh 2>/dev/null)" -le "$MAX" ] || exit 0
    for p in dashboard cdsNameServer cdsMsgServer cdsServIpc clsbd progressWidget cdsVncserver oaFSLockD perfUtilExtCtrl libManager libSelect; do
      /bin/pkill -9 -f "/tools/cadence.*$p" 2>/dev/null
      /bin/pkill -9 -f "$p" 2>/dev/null
    done
    exit 0
  '';

  # Directory rootfs for FEX: real copies of the x86 libraries (FEX confines
  # absolute symlinks to the rootfs) and x86 userland binaries.  Xvfb is the
  # host aarch64 binary copied in; FEX hands it to the host kernel.
  fex-cadence-rootfs = pkgs.runCommand "fex-cadence-rootfs" {} ''
    set -eu
    mkdir -p $out/usr/lib64 $out/usr/include $out/lib64 $out/bin $out/usr/local/bin
    for p in ${lib.concatMapStringsSep " " (p: "${lib.getLib p}") (x86LibPkgs ++ fexExtraX86LibPkgs)}; do
      if [ -d "$p/lib" ]; then
        for f in "$p"/lib/*; do
          [ -f "$f" ] || continue
          case "''${f##*/}" in
            *.a|*.la|*.o|*.py|*gconv*) continue ;;
          esac
          if [ -L "$f" ] && [ "''${f}" != "$(readlink -f "$f")" ]; then
            target=$(readlink "$f")
            case "$target" in
              /*) cp -fL "$f" $out/usr/lib64/ ;;
              *) ln -sf "$target" "$out/usr/lib64/''${f##*/}" ;;
            esac
          else
            cp -fL "$f" $out/usr/lib64/
          fi
        done
      fi
    done
    cp -rL ${x86.glibc.dev}/include/. $out/usr/include/
    for f in ${x86.glibc}/lib/*.o; do
      [ -e "$f" ] && cp -fL "$f" $out/usr/lib64/
    done
    cp -fL ${x86.glibc}/lib/libc.so.6 $out/usr/lib64/libc.so.6
    cp -fL ${x86.glibc}/lib/ld-linux-x86-64.so.2 $out/usr/lib64/ld-linux-x86-64.so.2
    chmod 755 $out/usr/lib64/libc.so.6 $out/usr/lib64/ld-linux-x86-64.so.2
    ln -s ../usr/lib64/ld-linux-x86-64.so.2 $out/lib64/ld-linux-x86-64.so.2
    ln -s libldap.so.2 $out/usr/lib64/libldap_r-2.4.so.2
    ln -s liblber.so.2 $out/usr/lib64/liblber-2.4.so.2
    ln -s libapr-1.so.0.7.6 $out/usr/lib64/libapr-1.so.0.5.1

    cp -fL ${x86Coreutils}/bin/coreutils $out/bin/coreutils
    for f in ${x86Coreutils}/bin/*; do
      name=''${f##*/}
      [ "$name" = coreutils ] && continue
      ln -sf coreutils $out/bin/$name
    done
    for p in ${lib.concatMapStringsSep " " (p: "${p}") x86Tools}; do
      if [ -d "$p/bin" ]; then
        for f in "$p"/bin/*; do
          [ -f "$f" ] || continue
          cp -fL "$f" $out/bin/
        done
      fi
    done
    rm -f $out/bin/sh $out/bin/awk $out/bin/csh $out/bin/uname
    ln -s bash $out/bin/sh
    ln -s gawk $out/bin/awk
    ln -s tcsh $out/bin/csh
    mkdir -p $out/usr/libexec
    cp -fL ${x86Coreutils}/bin/coreutils $out/usr/libexec/uname
    cp ${unameWrapper} $out/bin/uname
    chmod 755 $out/bin/uname $out/usr/libexec/uname
    cp -fL ${pkgs.xvfb}/bin/Xvfb $out/bin/Xvfb
    cp ${virtuosoWrapper} $out/usr/local/bin/virtuoso
    cp ${iscapeWrapper} $out/usr/local/bin/iscape
    cp ${cleanupScript} $out/bin/cadence-env-cleanup
    chmod 755 $out/usr/local/bin/virtuoso $out/usr/local/bin/iscape $out/bin/cadence-env-cleanup
    ln -s ../bin $out/usr/bin
  '';

  cadence-env = pkgs.writeShellScriptBin "cadence-env" ''
    set -eu
    export FEX_ROOTFS=${fex-cadence-rootfs}
    export IN_FHS_ENV="cadence-env"
    unset http_proxy https_proxy ftp_proxy rsync_proxy all_proxy HTTP_PROXY HTTPS_PROXY FTP_PROXY RSYNC_PROXY ALL_PROXY no_proxy NO_PROXY
    export LANG=C.UTF-8 LC_ALL=C.UTF-8
    export __GLX_VENDOR_LIBRARY_NAME=mesa
    export QT_ENABLE_HIGHDPI_SCALING=1
    export QT_SCALE_FACTOR=1.3
    export QT_SCALE_FACTOR_ROUNDING_POLICY=PassThrough
    export CDS_LIC_USE_AGENT=0
    export VSM_FWK=VSM95011
    export VSM_ITK=VSM12141
    export CDS_SKIP_OS_CHECK_ON_STARTUP=1
    export LD_LIBRARY_PATH="/usr/lib64:/lib64''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    export LIBRARY_PATH="/usr/lib64''${LIBRARY_PATH:+:$LIBRARY_PATH}"
    export CDSBASE="${cdsBase}"
    export CDS_INST_DIR="$CDSBASE/IC251"
    export IC_HOME="$CDS_INST_DIR"
    export CDSHOME="$CDS_INST_DIR"
    export SPECTRE_HOME="$CDSBASE/SPECTRE251"
    export OA_HOME="$CDS_INST_DIR/share/oa"
    export OA_SYSNAME=linux_rhel80
    export CDS_AUTO_64BIT=ALL
    export CDS_Netlisting_Mode=Analog
    export CDS_LIC_FILE="$CDSBASE/license/license.dat"
    export CDS_LIC_ONLY=1
    export W3264_NO_HOST_CHECK=1
    export OA_UNSUPPORTED_PLAT=linux_rhel80
    export CDS_ENABLE_VMS=1
    export CDS_LOAD_ENV=CWD
    export AHDLCMI_MAKEPROGRAM=/bin/make
    export CDS_GPDK45="${viterbiPdkRoot}"
    export CADHOME="$CDSBASE"
    export CDS="$CDS_INST_DIR" CDSDIR="$CDS_INST_DIR" CADENCE_DIR="$CDS_INST_DIR"
    export CDS_ROOT="$CDS_INST_DIR" CDSROOT="$CDS_INST_DIR"
    export CDS_SPECTRERF_FBENABLE=1
    export CDS_SPECTRE_FBENABLE=1
    export INC_HOME="$CDSBASE/INCISIVE152"
    export QRC_HOME="$CDSBASE/QUANTUS251"
    export PEGASUS_HOME="$CDSBASE/PEGASUS251"
    export PATH="/usr/local/bin:/bin:/usr/bin"
    for p in "$CDSBASE/bin" "$IC_HOME/bin" "$IC_HOME/tools/bin/64bit" "$IC_HOME/tools/bin" "$IC_HOME/tools/dfII/bin" "$SPECTRE_HOME/bin"; do
      [ -d "$p" ] && PATH="$PATH:$p"
    done
    for p in "$INC_HOME/tools.lnx86/inca/bin/64bit" "$QRC_HOME/bin" "$PEGASUS_HOME/tools/bin"; do
      [ -d "$p" ] && PATH="$PATH:$p"
    done
    export PATH

    case "''${1:-}" in
      --help|-h)
        echo "usage: cadence-env [--help] [tcsh args...]"
        echo "  runs tcsh under Aurora FEX with the Cadence environment."
        exit 0
        ;;
    esac

    /run/wrappers/bin/sudo -n -E -u ${config.local.username} -g no-internet ${fex}/bin/FEX /bin/tcsh "$@"
    rc=$?
    /run/wrappers/bin/sudo -n -E -u ${config.local.username} -g no-internet ${fex}/bin/FEX /bin/cadence-env-cleanup 0 >/dev/null 2>&1 || true
    exit $rc
  '';
in {
  environment.systemPackages = [cadence-env];

  systemd.tmpfiles.rules = [
    "d /home/ee577@vlab.usc.edu 0755 root root -"
    "L+ /home/ee577@vlab.usc.edu/CDS_GPDK45 - - - - ${cdsBase}/IC251/CDS_GPDK45"
  ];

  # Passwordless sudo for the no-internet group switch around FEX.
  security.sudo.extraRules = [
    {
      users = [config.local.username];
      runAs = "ALL";
      commands = [
        {
          command = "${fex}/bin/FEX";
          options = ["NOPASSWD" "SETENV"];
        }
      ];
    }
  ];
}
