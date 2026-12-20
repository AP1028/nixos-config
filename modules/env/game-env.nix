{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: let
  gconf = pkgs.callPackage ./gconf.nix {};

  isAarch64 = pkgs.stdenv.hostPlatform.isAarch64;

  # x86_64 library tree for box64 on aarch64 hosts. Use the native
  # x86_64-linux package set from the frozen box64 pin: its outputs are
  # prebuilt on cache.nixos.org (pkgsCross.gnu64 outputs are not cached), and
  # its older glib/glibc match box64's wrapped library tables.
  x86 = inputs.nixpkgs-box64.legacyPackages.x86_64-linux;

  # x86_64 counterparts of the libraries game launchers / WebKit apps need
  # under box64, plus base runtime libs from box64-env.
  x86LibPkgs = [
    x86.glibc
    x86.gcc-unwrapped
    x86.zlib
    x86.openssl
    x86.expat
    x86.libffi
    x86.xz
    x86.bzip2
    x86.glib
    x86.gdk-pixbuf
    x86.librsvg
    x86.cairo
    x86.dbus
    x86.gtk3
    x86.libsoup_3
    x86.webkitgtk_4_1
  ];

  x86GdkPixbuf = lib.getLib x86.gdk-pixbuf;
  x86Librsvg = lib.getLib x86.librsvg;

  # Copy the whole runtime closure, not just direct /lib dirs, so transitive
  # NEEDED libraries (libsoup, gstreamer, ...) resolve under box64 too.
  x86LibClosure = pkgs.closureInfo {
    rootPaths = map lib.getLib x86LibPkgs;
  };

  # The pinned nixpkgs-box64 systemd (261) references glibc's sigqueue, which
  # box64's libc wrapper does not implement. The NixOS 23.11 systemd libs
  # avoid sigqueue and still provide udev's LIBUDEV_247 tags symbol.
  oldX86SystemdLibs = lib.getLib inputs.nixos-23-11.legacyPackages.x86_64-linux.udev;

  game-env = pkgs.buildFHSEnv {
    name = "game-env";
    targetPkgs = pkgs:
      with pkgs;
        [
          # ── Core system ──
          bash
          coreutils
          glibc
          zlib
          stdenv.cc.cc.lib
          util-linux

          # ── Graphics ──
          libglvnd
          mesa
          libdrm
          vulkan-loader
          vulkan-validation-layers
          libGL
          libGLU
          libgbm
          egl-wayland

          # ── X11 ──
          libICE
          libSM
          libX11
          libXext
          libXrender
          libXrandr
          libXcursor
          libXfixes
          libXxf86vm
          libXi
          libXinerama
          libXcomposite
          libXdamage
          libXScrnSaver
          libXtst
          libnotify
          libxcb
          libxshmfence
          xcbutilkeysyms
          xcbutilimage
          xcbutilwm
          xcbutilrenderutil

          # ── Wayland ──
          wayland
          wayland-protocols
          libxkbcommon

          # ── Audio ──
          alsa-lib
          pulseaudio
          pipewire
          libpulseaudio
          openal
          libsndfile

          # ── GStreamer (needed by WebKit in webview-based games; without these
          #    WebKitWebProcess crashes in MediaPlayerPrivateGStreamer::createAudioSink) ──
          gst_all_1.gstreamer
          gst_all_1.gst-plugins-base
          gst_all_1.gst-plugins-good
          gst_all_1.gst-plugins-bad
          gst_all_1.gst-plugins-ugly

          # ── Input ──
          libinput
          udev
          libusb1

          # ── Fonts & text ──
          fontconfig
          freetype
          pango
          cairo
          harfbuzz
          fribidi

          # ── UI toolkits ──
          gtk2
          gtk3
          glib
          gdk-pixbuf
          atk
          qt5.qtbase
          qt5.qtx11extras

          # ── Game runtimes & helpers ──
          SDL2
          SDL2_image
          SDL2_mixer
          SDL2_ttf
          SDL2_net
          libogg
          libvorbis
          flac
          libpng
          libjpeg
          libwebp
          giflib
          libGLU

          # ── Networking ──
          openssl
          curl
          glib-networking
          gnutls

          # ── Accessibility (CEF/chromium) ──
          at-spi2-core
          at-spi2-atk
          atk
          webkitgtk_4_1
          libavif
          dav1d
          gconf
          dbus-glib

          # ── Runtimes ──
          dotnet-runtime_9

          # ── Misc ──
          dbus
          expat
          nss
          nspr
          cups
          libsecret
          bzip2
          xz
          libgcrypt
          libgpg-error
          systemd
          libcap
          lz4
          libunwind
          elfutils
          xdg-utils
          xscreensaver
          libkrb5
          keyutils
          libbsd
          libmd
          libuuid
          icu
          openldap
          avahi
          libepoxy
          graphene
          json-glib
          libpsl
          libsoup_3
          re2
          snappy
          minizip
          brotli
          libffi
          libtasn1
          p11-kit
          sqlite
          libdecor
        ]
        ++ lib.optionals pkgs.stdenv.hostPlatform.isx86_64 [
          # NVIDIA user-space tools (nvidia-smi etc.) so launchers can probe the
          # dGPU for DLSS/frame-gen gating; the driver itself lives in
          # /run/opengl-driver (bind-mounted below). x86_64 only — aarch64 hosts
          # (macbook/Asahi) have no NVIDIA GPU.
          pkgs.linuxKernel.packages.linux_6_18.nvidiaPackages.stable
        ];

    multiPkgs = pkgs:
      with pkgs; [
        glibc
        zlib
        libglvnd
        libGL
        stdenv.cc.cc.lib
        libX11
        libXext
        libXrender
        libXcursor
        libXfixes
        libXi
        libxcb
        alsa-lib
        libpulseaudio
        pipewire
        openal
        SDL2
        cups
        nss
        nspr
        fontconfig
        freetype
        expat
        systemd
      ];

    extraBuildCommands = lib.optionalString isAarch64 ''
      # x86_64 multiarch lib tree for box64 (x86_64 games/apps run under
      # box64 on aarch64). NOTE: $out/lib is a usrmerge symlink (-> /usr/lib
      # -> /usr/lib64 on aarch64), so create the tree under the real dir.
      mkdir -p $out/usr/lib64/x86_64-linux-gnu
      while IFS= read -r p; do
        for d in "$p/lib" "$p/lib64"; do
          if [ -d "$d" ]; then
            for f in "$d"/*.so "$d"/*.so.*; do
              [ -e "$f" ] || [ -L "$f" ] || continue
              # Keep GL/EGL/GLX native-wrapped: x86 libglvnd would otherwise
              # dlopen an x86 Mesa vendor lib (libGLX_mesa.so.0) that is not
              # part of the library tree.
              case "''${f##*/}" in
                libEGL.so*|libGLX.so*|libGLdispatch.so*|libGLESv*.so*|libOpenGL.so*|libGL.so*) continue ;;
              esac
              cp -af "$f" $out/usr/lib64/x86_64-linux-gnu/
            done
            chmod -R u+w $out/usr/lib64/x86_64-linux-gnu
          fi
        done
      done < ${x86LibClosure}/store-paths
      rm -f $out/usr/lib64/x86_64-linux-gnu/libsystemd.so* \
            $out/usr/lib64/x86_64-linux-gnu/libudev.so*
      cp -af ${oldX86SystemdLibs}/lib/libsystemd.so* \
              ${oldX86SystemdLibs}/lib/libudev.so* \
              $out/usr/lib64/x86_64-linux-gnu/

      # x86_64 gdk-pixbuf loaders (including librsvg's SVG loader) and a
      # combined loaders cache for box64 processes. Native GTK apps in the
      # env keep using the host/aarch64 cache.
      mkdir -p $out/usr/lib64/x86_64-linux-gnu/gdk-pixbuf-2.0/2.10.0/loaders
      cp -af ${x86GdkPixbuf}/lib/gdk-pixbuf-2.0/2.10.0/loaders/. \
              $out/usr/lib64/x86_64-linux-gnu/gdk-pixbuf-2.0/2.10.0/loaders/
      chmod -R u+w $out/usr/lib64/x86_64-linux-gnu/gdk-pixbuf-2.0/2.10.0/loaders
      cp -af ${x86Librsvg}/lib/gdk-pixbuf-2.0/2.10.0/loaders/. \
              $out/usr/lib64/x86_64-linux-gnu/gdk-pixbuf-2.0/2.10.0/loaders/
      {
        ${pkgs.gnused}/bin/sed \
          -e "s|${x86GdkPixbuf}/lib|/usr/lib/x86_64-linux-gnu|g" \
          ${x86GdkPixbuf}/lib/gdk-pixbuf-2.0/2.10.0/loaders.cache
        ${pkgs.gnused}/bin/sed \
          -e "s|${x86Librsvg}/lib|/usr/lib/x86_64-linux-gnu|g" \
          ${x86Librsvg}/lib/gdk-pixbuf-2.0/2.10.0/loaders.cache
      } > $out/usr/lib64/x86_64-linux-gnu/gdk-pixbuf-loaders.cache

      # Drop Nix RPATHs from the copied x86_64 libraries so box64 resolves
      # their NEEDED libs from the multiarch tree (not directly from the
      # original store paths, which would bypass the systemd swap above).
      chmod -R u+w $out/usr/lib64/x86_64-linux-gnu
      for f in $out/usr/lib64/x86_64-linux-gnu/* \
               $out/usr/lib64/x86_64-linux-gnu/gdk-pixbuf-2.0/2.10.0/loaders/*; do
        if [ -f "$f" ] && [ ! -L "$f" ]; then
          ${pkgs.patchelf}/bin/patchelf --remove-rpath "$f" 2>/dev/null || true
        fi
      done
    '';

    extraBindMounts = {
      "/run/opengl-driver" = "/run/opengl-driver";
      "/run/opengl-driver-32" = "/run/opengl-driver-32";
    };

    profile = ''
      export IN_FHS_ENV="game-env"
      export __GLX_VENDOR_LIBRARY_NAME=mesa
      export LIBGL_DRIVERS_PATH="/run/opengl-driver/lib/dri:/run/opengl-driver-32/lib/dri"
      if [ -d /run/opengl-driver/share/glvnd/egl_vendor.d ]; then
        export __EGL_VENDOR_LIBRARY_DIRS="/run/opengl-driver/share/glvnd/egl_vendor.d"
        export __GLX_VENDOR_LIBRARY_DIRS="/run/opengl-driver/share/glvnd/glx_vendor.d"
      fi
      export LD_LIBRARY_PATH="/run/opengl-driver/lib:/run/opengl-driver-32/lib:/lib:/usr/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
      ${lib.optionalString isAarch64 ''
        # Point box64 at the emulated x86_64 library tree. Prefer the x86_64
        # copies when present so the GTK/WebKit stack stays consistent (box64
        # falls back to wrapped native libs for anything not in the tree).
        export BOX64_LD_LIBRARY_PATH="/lib/x86_64-linux-gnu''${BOX64_LD_LIBRARY_PATH:+:$BOX64_LD_LIBRARY_PATH}"
        export BOX64_PREFER_EMULATED=1
        # The host session exports an aarch64 GDK_PIXBUF_MODULE_FILE and
        # GTK_PATH; point x86_64 processes at the x86_64 loaders cache and
        # keep them from trying to dlopen aarch64 GTK modules.
        export BOX64_ENV1="GDK_PIXBUF_MODULE_FILE=/usr/lib/x86_64-linux-gnu/gdk-pixbuf-loaders.cache"
        export BOX64_ENV2="GTK_PATH="
      ''}
    '';

    runScript = "zsh";
  };
in {
  # nixpkgs 27.05 marks gtk2 broken ahead of its removal; old games and the
  # bundled gconf (which depends on gtk2) still link it.
  nixpkgs.config.problems.handlers."gtk+".broken = "ignore";

  environment.systemPackages = [game-env];
}
