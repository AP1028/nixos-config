# External TLS on nixos-webapp-vm

The public-facing webapp VM terminates TLS for
`homeserver040322.ddns.net:18081` with a self-signed certificate. Because the
hostname is under HSTS and clients have trusted this certificate before, a
changed certificate produces a hard browser error
(`NET::ERR_CERT_AUTHORITY_INVALID`) that cannot be bypassed.

## Stable certificate

The stable certificate/key pair lives on `nixos-webapp-vm` outside Nix and
outside git:

```text
/home/tianyixia/nixos-config/git-excluded/certs/homeserver040322.ddns.net.crt
/home/tianyixia/nixos-config/git-excluded/certs/homeserver040322.ddns.net.key
```

The directory is mode 700 and the key is mode 600. `git-excluded/` is
gitignored, so the private key is never committed. The public certificate is
also tracked as `modules/security/certs/webapp-vm.crt` (the public certificate
installed into trust stores by `modules/security/lan-vllm-certs.nix`) and
should match the runtime certificate.

`hosts/nixos-webapp-vm/services/nginx.nix` reads this persistent pair when both
files exist. Because the nginx service runs as the unprivileged `nginx` user
with `ProtectHome=yes`, it cannot read paths under `/home` directly. During
NixOS activation the module copies the pair to a stable runtime directory:

```text
/var/lib/webapp-tls/cert.pem   (nginx:nginx, 0644)
/var/lib/webapp-tls/key.pem    (nginx:nginx, 0600)
```

nixos then points `sslCertificate` / `sslCertificateKey` at those files. If
either source file is missing, the module falls back to a generated
self-signed certificate from the Nix store. The fallback certificate changes
whenever its derivation is rebuilt, so only use it for fresh
development/testing — not for the externally served VM.

## Fixing/renewing

On `nixos-webapp-vm`:

```bash
cd /home/tianyixia/nixos-config
sudo install -d -m 700 git-excluded/certs
sudo install -m 644 <new-cert.pem> git-excluded/certs/homeserver040322.ddns.net.crt
sudo install -m 600 <new-key.pem> git-excluded/certs/homeserver040322.ddns.net.key
./rebuild.sh nixos-webapp-vm
```

Update the tracked public certificate
(`modules/security/certs/webapp-vm.crt`) to the same certificate, commit and
push that public certificate update, and rebuild the machines that install the
trust store (currently `asusg16`). Never commit the private key.

## Verifying

From `nixos-webapp-vm`, with the public hostname so Authelia accepts the Host
header:

```bash
DOMAIN=homeserver040322.ddns.net
curl -skI --resolve "$DOMAIN:18081:127.0.0.1" \
  "https://$DOMAIN:18081/private/model-control/"
# expect: 302 to https://$DOMAIN:18081/private/?rd=...
curl -skI --resolve "$DOMAIN:18081:127.0.0.1" \
  "https://$DOMAIN:18081/private/vllm/control/"
# expect: 308 to /private/model-control/
```

From a client that trusts the certificate, opening
`https://homeserver040322.ddns.net:18081/private/model-control/` should show
the Authelia login gate and then the control panel. If the browser still
reports `NET::ERR_CERT_AUTHORITY_INVALID`, compare the served certificate's
SHA-256 fingerprint with the trusted `.crt` on that client and import the
matching public certificate; HSTS prevents a click-through exception.

## Node/Electron clients (DSH)

Node and Electron applications do not use the NixOS system CA store by
default, even when curl and browsers do. On `asusg16`,
`modules/security/lan-vllm-certs.nix` exports
`NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt` system-wide through
`environment.sessionVariables`, so DSH and other Node tools trust the
certificates in the system bundle after rebuilding and starting a new login
session. A running DSH Desktop process only reads this variable at startup;
quit it and reopen it after the environment is in place. For a one-off launch
without rebuilding:

```bash
NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt dsh-desktop
```
