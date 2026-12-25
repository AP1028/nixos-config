{...}: {
  imports = [./boot.nix];

  # Aurora's hardware-only NixOS module (inputs.macbook-aurora.nixosModules.hardware)
  # supplies the kernel (16 KiB base pages + per-process 4 KiB user pages via
  # user4k=on), Mesa/AVD graphics, firmware handoff from the ESP, speaker stack,
  # platform tools and the Aurora binary cache.  It replaces the old
  # nixos-apple-silicon hardware.asahi.* setup.  Unlike the old module it does
  # not provide the ESP Stage 2, so ./boot.nix keeps m1n1/boot.bin managed.
  #
  # Keep the NVMe flush-coalescing workaround the Apple Silicon module used to
  # set (Apple SSDs are slow at processing flush requests).
  boot.kernelParams = ["nvme_apple.flush_interval=0"];

  hardware.bluetooth.enable = true;
  hardware.bluetooth.powerOnBoot = true;

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = false;
  boot.loader.efi.efiSysMountPoint = "/efi";
}
