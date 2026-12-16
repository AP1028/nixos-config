# LAN stack self-signed PUBLIC certificates, installed into the system trust
# store so browsers, curl, and NixOS tools that read the system CA bundle
# accept the endpoints without warnings:
#   * nixos-webapp-vm  (homeserver040322.ddns.net:18081, 192.168.3.152)
#
# These are public certificates only - no private keys. Node-based tools
# (DSH, SillyTavern, etc.) do not consult the system store by default, so
# point NODE_EXTRA_CA_CERTS at the system bundle for every login session.
# A running Node/Electron process only reads it at startup and must be
# restarted.
{...}: {
  security.pki.certificates = [
    (builtins.readFile ./certs/webapp-vm.crt)
  ];

  environment.sessionVariables.NODE_EXTRA_CA_CERTS = "/etc/ssl/certs/ca-certificates.crt";
}
