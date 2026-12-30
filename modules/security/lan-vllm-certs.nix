# LAN stack self-signed PUBLIC certificates, installed into the system trust
# store so browsers, curl, and NixOS tools that read the system CA bundle
# accept the endpoints without warnings:
#   * nixos-webapp-vm  (homeserver040322.ddns.net:18081, 192.168.3.152)
#   * nixos-gpu-host   (nixos-gpu-host:8001, 192.168.3.200:8001)
#
# These are public certificates only - no private keys. Node-based tools
# (DSH, SillyTavern, etc.) do not consult the system store by default, so
# point NODE_EXTRA_CA_CERTS at the system bundle for every login session.
# A running Node/Electron process only reads it at startup and must be
# restarted.
#
# Also keeps ~/.dsh/certs/{webapp-vm.crt,gpu-host.crt,vllm-ca-bundle.crt} in
# sync from nixos-config on every NixOS activation so they cannot drift.
{
  config,
  pkgs,
  lib,
  ...
}: let
  webappCert = ./certs/webapp-vm.crt;
  gpuHostCert = ./certs/gpu-host.crt;
  caBundle = pkgs.runCommand "vllm-ca-bundle.crt" {} ''
    cat ${webappCert} ${gpuHostCert} > $out
  '';
  user = config.local.username;
  userHome = config.users.users.${user}.home;
  userGroup = config.users.users.${user}.group;
in {
  security.pki.certificates = [
    (builtins.readFile webappCert)
    (builtins.readFile gpuHostCert)
  ];

  environment.sessionVariables.NODE_EXTRA_CA_CERTS = "/etc/ssl/certs/ca-certificates.crt";

  system.activationScripts.dsh-lan-certs = lib.stringAfter ["etc"] ''
    ${pkgs.coreutils}/bin/install -d -m 0755 -o ${user} -g ${userGroup} ${userHome}/.dsh/certs
    ${pkgs.coreutils}/bin/install -m 0600 -o ${user} -g ${userGroup} ${webappCert} ${userHome}/.dsh/certs/webapp-vm.crt
    ${pkgs.coreutils}/bin/install -m 0600 -o ${user} -g ${userGroup} ${gpuHostCert} ${userHome}/.dsh/certs/gpu-host.crt
    ${pkgs.coreutils}/bin/install -m 0600 -o ${user} -g ${userGroup} ${caBundle} ${userHome}/.dsh/certs/vllm-ca-bundle.crt
  '';
}
