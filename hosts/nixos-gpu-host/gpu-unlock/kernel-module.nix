# Kernel module half of zagitta/gpu-unlock, built for the gpu-host kernel.
{
  lib,
  stdenv,
  kernel,
  src,
}: let
  version = "2.0.0";
in
  stdenv.mkDerivation {
    pname = "gpu-unlock";
    inherit version src;

    hardeningDisable = ["pic"];
    nativeBuildInputs = kernel.moduleBuildDependencies;

    buildPhase = ''
      runHook preBuild
      make -C kernel/gpu_unlock KDIR=${kernel.dev}/lib/modules/${kernel.modDirVersion}/build
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      install -Dm644 kernel/gpu_unlock/gpu_unlock.ko $out/lib/modules/${kernel.modDirVersion}/misc/gpu_unlock.ko
      runHook postInstall
    '';

    meta = {
      description = "Pre-driver tensor-core unlock for RTX 20/30/40 series GPUs";
      homepage = "https://github.com/zagitta/gpu-unlock";
      license = lib.licenses.gpl2Only;
      platforms = lib.platforms.linux;
    };
  }
