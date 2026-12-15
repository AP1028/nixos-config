# Generated gpu-unlock firmware for the pinned NVIDIA 610.43.03 package.
#
# The upstream packaging downloads the NVIDIA kernel-module source and the
# no-compat32 installer, then extracts the exact booter/GSP images this module
# loads.  Both inputs are pinned by hash here so the Nix build stays offline and
# reproducible.
{
  lib,
  stdenvNoCC,
  fetchurl,
  python3,
  zstd,
  src,
}: let
  version = "610.43.03";
  nvidiaInstaller = fetchurl {
    name = "NVIDIA-Linux-x86_64-${version}-no-compat32.run";
    url = "https://download.nvidia.com/XFree86/Linux-x86_64/${version}/NVIDIA-Linux-x86_64-${version}-no-compat32.run";
    hash = "sha256-4IRFHbcwpt8p09dPZVdJxNI248lF99lLUgXoQxj+L5A=";
  };
  nvidiaSource = fetchurl {
    name = "NVIDIA-kernel-module-source-${version}.tar.xz";
    url = "https://download.nvidia.com/XFree86/NVIDIA-kernel-module-source/NVIDIA-kernel-module-source-${version}.tar.xz";
    hash = "sha256-fhGJI8eiPtw2EU1jJzpG4+BOmvmGlaQiA+esLf6fwdw=";
  };
in
  stdenvNoCC.mkDerivation {
    pname = "gpu-unlock-firmware";
    inherit version;

    dontUnpack = true;
    # Keep the extracted NVIDIA bytes untouched (some are ELF images).
    dontFixup = true;
    nativeBuildInputs = [python3 zstd];

    buildPhase = ''
      runHook preBuild
      mkdir -p assets nvsrc
      python3 ${src}/firmware/extract_gsp.py ${nvidiaInstaller} assets
      tar -xf ${nvidiaSource} --strip-components=1 -C nvsrc
      python3 ${src}/firmware/extract_boot_assets.py nvsrc assets
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      mkdir -p $out/lib/firmware/gpu-unlock/${version}
      install -m644 assets/*.bin $out/lib/firmware/gpu-unlock/${version}/
      install -Dm644 assets/NVIDIA-LICENSE $out/share/licenses/gpu-unlock-firmware/NVIDIA-LICENSE
      install -Dm644 ${src}/firmware/NOTICE.md $out/share/licenses/gpu-unlock-firmware/NOTICE.md
      runHook postInstall
    '';

    meta = {
      description = "Generated NVIDIA 610.43.03 firmware for the gpu-unlock kernel module";
      license = lib.licenses.gpl2Only;
      platforms = lib.platforms.linux;
      # This package installs NVIDIA firmware and is only built for the local
      # gpu-host; see firmware/NOTICE.md in the upstream source.
      sourceProvenance = [lib.sourceTypes.binaryFirmware];
    };
  }
