{
  config,
  lib,
  pkgs,
  ...
}: let
  publicHost = "homeserver040322.ddns.net";
  proxyPort = 22443;
  # Must match wsSettings.path in git-excluded/xray/config.json.
  wsPath = "/ws-61147918d2c1";
  xrayConfig = "${config.local.configDir}/git-excluded/xray/config.json";
  certSource = "${config.local.configDir}/git-excluded/certs/${publicHost}.crt";
  keySource = "${config.local.configDir}/git-excluded/certs/${publicHost}.key";
  runtimeCertDir = "/var/lib/xray-vless-tls";
in {
  assertions = [
    {
      assertion = builtins.pathExists xrayConfig;
      message = "xray-vless: missing runtime config ${xrayConfig}";
    }
    {
      assertion = builtins.pathExists certSource && builtins.pathExists keySource;
      message = "xray-vless: missing TLS cert/key in ${config.local.configDir}/git-excluded/certs";
    }
  ];

  # nginx runs unprivileged with ProtectHome; copy the cert out of the home
  # directory, mirroring the webapp VM's /var/lib/webapp-tls approach.
  system.activationScripts.xray-vless-tls = {
    deps = ["users"];
    text = ''
      ${pkgs.coreutils}/bin/install -d -m 700 -o nginx -g nginx ${runtimeCertDir}
      ${pkgs.coreutils}/bin/install -m 644 -o nginx -g nginx ${certSource} ${runtimeCertDir}/cert.pem
      ${pkgs.coreutils}/bin/install -m 600 -o nginx -g nginx ${keySource} ${runtimeCertDir}/key.pem
    '';
  };

  # VLESS+WS backend: localhost only, TLS is terminated by nginx. The config
  # (and UUID) lives outside the Nix store in git-excluded; all traffic from
  # this inbound is restricted to the home LAN in its routing rules.
  services.xray = {
    enable = true;
    settingsFile = xrayConfig;
  };

  # Front it with a normal HTTPS endpoint on 22443, just like the article's
  # Lucky reverse proxy. Only the WebSocket path reaches Xray; everything else
  # is a plain 404.
  services.nginx = {
    enable = true;
    recommendedProxySettings = true;
    recommendedTlsSettings = true;

    virtualHosts."xray-vless-home" = {
      default = true;
      serverName = publicHost;
      addSSL = true;
      listen = [
        {
          addr = "0.0.0.0";
          port = proxyPort;
          ssl = true;
        }
      ];
      sslCertificate = "${runtimeCertDir}/cert.pem";
      sslCertificateKey = "${runtimeCertDir}/key.pem";
      locations = {
        "= ${wsPath}" = {
          proxyPass = "http://127.0.0.1:10080";
          proxyWebsockets = true;
          extraConfig = ''
            proxy_read_timeout 3600s;
            proxy_send_timeout 3600s;
            proxy_buffering off;
          '';
        };
        "/" = {
          return = "404";
        };
      };
    };
  };

  networking.firewall.allowedTCPPorts = [proxyPort];
}
