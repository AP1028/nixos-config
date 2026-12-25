{
  config,
  pkgs,
  ...
}: let
  # Aurora's default (installer) systems import nixosModules.installed, which
  # builds the ESP Stage 2 from these same packages and installs it on every
  # bootloader install. The hardware-only module exposes them as
  # config.aurora.hardware.packages, so rebuild the combined payload here.
  aura = config.aurora.hardware.packages.aura;
  uboot = config.aurora.hardware.packages.uboot;
  kernel = config.boot.kernelPackages.kernel;
  dtbs = "${kernel}/dtbs/apple";

  # Same construction as Aurora's modules/installed.nix `combined` (and the
  # former nixos-apple-silicon boot-m1n1 module): aura, the kernel's t6*/t81*
  # Apple device trees with /__symbols__ emptied (headroom under the 16 MiB
  # slot), then Aurora's compressed U-Boot. The Asahi-installer Stage 1 in the
  # stub macOS chainloads this from /m1n1/boot.bin on the ESP.
  bootBin =
    pkgs.runCommand "aurora-boot.bin" {
      nativeBuildInputs = [pkgs.dtc];
    } ''
      cat ${aura}/lib/m1n1/m1n1.bin > $out
      tmp=$(mktemp)
      for dtb in ${dtbs}/t6*.dtb ${dtbs}/t81*.dtb; do
        subnodes=$(fdtget -l "$dtb" /)
        if printf '%s\n' "$subnodes" | grep -qx '__symbols__'; then
          cat "$dtb" > "$tmp"
          fdtput -r "$tmp" /__symbols__
          fdtput -c "$tmp" /__symbols__
          dtc -q -a 8 -I dtb -O dtb "$tmp" >> $out
        else
          cat "$dtb" >> $out
        fi
      done
      rm -f -- "''${tmp:?}"
      cat ${uboot}/u-boot-nodtb.bin.gz >> $out
    '';
in {
  # Managed systemd-boot extra file: every bootloader install copies this to
  # /efi/m1n1/boot.bin and records it in EFI/nixos/.extra-files, so it is
  # refreshed with the generation and never mistaken for a stale extra file.
  # Omitting "m1n1/boot.bin" is what let the 2026-12-25 Aurora migration's
  # rebuild delete the previously tracked Stage 2 and hang Stage 1.
  boot.loader.systemd-boot.extraFiles."m1n1/boot.bin" = bootBin;

  # Keep the payload and the pieces it is built from in the system closure:
  # nix-collect-garbage cannot remove them while a generation is installed,
  # and reinstalling the bootloader does not need a rebuild or re-download.
  system.extraDependencies = [bootBin aura uboot];
}
