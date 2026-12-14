{inputs, ...}: {
  den.aspects.ingress.nixos = {
    config,
    pkgs,
    ...
  }: let
    estate = import ./_estate-tinder/network.nix;
    blog = inputs.blog.packages.${pkgs.stdenv.hostPlatform.system}.default;
    docs = inputs.self.packages.${pkgs.stdenv.hostPlatform.system}.docs;
  in {
    sops.secrets."cloudflare/caddy_env" = {
      owner = config.services.caddy.user;
      group = config.services.caddy.group;
      mode = "0400";
      restartUnits = [
        "caddy.service"
      ];
    };

    services.caddy = {
      enable = true;
      enableReload = true;

      package = pkgs.caddy.withPlugins {
        plugins = [
          "github.com/caddy-dns/cloudflare@v0.2.4"
        ];
        hash = "sha256-QSiwKqKvSxhksWBF4/MlBOpyXba5xOQ2sRwA0R7399E=";
      };

      environmentFile = config.sops.secrets."cloudflare/caddy_env".path;

      globalConfig = ''
        email smg981024@gmail.com
        acme_dns cloudflare {env.CLOUDFLARE_API_TOKEN}
        servers {
          trusted_proxies static 127.0.0.1/8 ::1/128
          client_ip_headers CF-Connecting-IP
        }
      '';

      virtualHosts."home.ridewithmin.com".extraConfig = ''
        reverse_proxy http://midgard.tail6fc192.ts.net:8082
      '';

      virtualHosts."blog.ridewithmin.com".extraConfig = ''
        root * ${blog}/${blog.passthru.sitePath}
        encode zstd gzip
        file_server

        handle_errors {
          rewrite * /404.html
          file_server
        }
      '';

      virtualHosts."git.ridewithmin.com".extraConfig = ''
        reverse_proxy http://midgard.tail6fc192.ts.net:3000
      '';

      virtualHosts."vault.ridewithmin.com".extraConfig = ''
        reverse_proxy http://midgard.tail6fc192.ts.net:8222
      '';

      virtualHosts."docs.ridewithmin.com".extraConfig = ''
        root * ${docs}
        encode zstd gzip
        file_server

        handle_errors {
          rewrite * /404.html
          file_server
        }
      '';

      virtualHosts."jamye-plz.ridewithmin.com".extraConfig = ''
        respond "jamye-plz is temporarily unavailable" 503
      '';

      virtualHosts."minio.ridewithmin.com".extraConfig = ''
        respond "jamye-plz object storage is temporarily unavailable" 503
      '';

      virtualHosts."status.ridewithmin.com".extraConfig = ''
        redir / /status 302

        @publicStatus {
          path /status* /api/status-page* /api/entry-page /assets/* /icon.svg /favicon.ico /apple-touch-icon.png /manifest.json /upload/*
        }

        handle @publicStatus {
          reverse_proxy http://127.0.0.1:3001
        }

        respond 404
      '';

      virtualHosts."logs.ridewithmin.com".extraConfig = ''
        @tailnet remote_ip 100.64.0.0/10 fd7a:115c:a1e0::/48

        handle @tailnet {
          redir / /select/vmui/ 302
          reverse_proxy http://127.0.0.1:9428
        }

        respond 404
      '';

      virtualHosts."beszel.ridewithmin.com".extraConfig = ''
        @tailnet remote_ip 100.64.0.0/10 fd7a:115c:a1e0::/48

        handle @tailnet {
          reverse_proxy http://127.0.0.1:8090
        }

        respond 404
      '';

      virtualHosts."http://yggdrasil.tail6fc192.ts.net:3002".extraConfig = ''
        reverse_proxy http://127.0.0.1:3001
      '';

      virtualHosts.${estate.domain} = {
        logFormat = null;
        extraConfig = ''
          @tailnet remote_ip 100.64.0.0/10 fd7a:115c:a1e0::/48
          handle @tailnet {
            reverse_proxy http://${estate.host}:${estate.port}
          }
          respond 404
        '';
      };

      virtualHosts."jamye-api.ridewithmin.com".extraConfig = ''
        reverse_proxy http://alfheim.tail6fc192.ts.net:8080 {
          header_up X-Forwarded-For {client_ip}
        }
      '';

      virtualHosts."jamye-media.ridewithmin.com".extraConfig = ''
        reverse_proxy http://alfheim.tail6fc192.ts.net:9000
      '';
    };
  };
}
