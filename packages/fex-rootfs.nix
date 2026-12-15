# The FEX project's Fedora x86-64 root filesystem, unpacked into the store.
#
# Shared by programs.steam-asahi and programs.bottles-asahi so both resolve to
# the same store path: the source image is 1.29 GiB and neither stack should
# download or unpack it twice.
#
# FEX is not told about a RootFS here; muvm composes the merged rootfs from
# this tree in the guest (see the bottles/steam modules).
{
  lib,
  pkgs,
  stdenvNoCC,
  fetchurl,
  erofs-utils,
  # Fonts copied into the image's /usr/share/fonts.  Fedora ships Latin fonts
  # only; Steam's pressure-vessel and Wine read fonts from there.  The default
  # is the set the macbook's Steam wrapper passes, so both callers share one
  # output.
  fonts ?
    with pkgs; [
      corefonts
      vista-fonts
      noto-fonts
      noto-fonts-cjk-sans
      noto-fonts-cjk-serif
      sarasa-gothic
      wqy_zenhei
      (pkgs.callPackage ./harmonyos-sans-font.nix {})
    ],
}: let
  # The FEX project's official Fedora 44 EROFS image.  Fedora's
  # fex-emu-rootfs-fedora RPM wraps this exact image.
  fexRootfsImage = fetchurl {
    url = "https://rootfs.fex-emu.gg/Fedora_44/2026-08-11/Fedora_44.ero";
    hash = "sha256-2yUDxP8kouDTmrFp0FoTqRICsm0uhzI0AMxRtGpuHFg=";
  };
in
  stdenvNoCC.mkDerivation {
    pname = "fex-fedora-rootfs";
    version = "44-2026-08-11";
    src = fexRootfsImage;
    nativeBuildInputs = [erofs-utils];
    dontUnpack = true;
    buildCommand = ''
      mkdir -p $out
      fsck.erofs --extract=$out --no-preserve-owner $src
      test -x $out/usr/bin/bash
      test -f $out/etc/host.conf

      # Steam's UI runs inside a pressure-vessel container that only gets
      # fonts from the guest's /usr/share/fonts (bound as /run/host/fonts),
      # so CJK fonts must physically live there.  The Fedora rootfs ships
      # Latin fonts only.
      mkdir -p $out/usr/share/fonts
      ${lib.concatMapStrings (font: ''
          if [ -d ${font}/share/fonts ]; then
            cp -r --no-preserve=mode ${font}/share/fonts/. $out/usr/share/fonts/
          fi
        '')
        fonts}
    '';
    meta = {
      description = "Fedora x86_64 root filesystem used by FEX-Emu (Asahi/Fedora)";
      homepage = "https://rootfs.fex-emu.gg/";
      platforms = ["aarch64-linux"];
    };
  }
