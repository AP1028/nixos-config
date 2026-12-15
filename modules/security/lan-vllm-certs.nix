# LAN vLLM stack self-signed PUBLIC certificates, installed into the system
# trust store so browsers, curl, and NixOS tools that read the system CA
# bundle accept the endpoints without warnings:
#   * nixos-webapp-vm  (homeserver040322.ddns.net:18081, 192.168.3.152)
#
# nixos-gpu-host's vllm-manager generates its own self-signed certificate at
# build time and serves the public cert at https://nixos-gpu-host:8000/ca.crt;
# install that certificate on clients that need to trust ports 8000/8001.
#
# These are public certificates only - no private keys. Node-based tools
# (DSH, SillyTavern) additionally need NODE_EXTRA_CA_CERTS because Node
# ignores the system store; see modules/home/zsh and the host service
# definitions for those.
{config, ...}: {
  security.pki.certificates = [
    (builtins.readFile ./certs/webapp-vm.crt)
  ];
}
