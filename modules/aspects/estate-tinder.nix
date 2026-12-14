{
  den.aspects.estate-tinder.nixos = {
    config,
    pkgs,
    ...
  }: let
    backend = import ./_estate-tinder {inherit pkgs;};
    command = "${backend}/bin/estate-tinder";
    pg = pkgs.postgresql_17;
    db = "estate-tinder-db";
    user = "estate-tinder";
    worker = "estate-tinder-worker";
    inherit (import ./_estate-tinder/network.nix) domain edge host port;
    hba = pkgs.writeText "pg_hba.conf" "local all all peer map=estate\n";
    ident = pkgs.writeText "pg_ident.conf" ''
      estate ${db} ${db}
      estate ${user} ${user}
      estate ${worker} ${user}
    '';
    socket = "/run/${db}";
    env = {
      ESTATE_DATABASE_URL = "postgresql+psycopg://estate-tinder@localhost/estate?host=${socket}";
      ESTATE_DEVELOPMENT_FIXTURES = "0";
    };
    restrictions = {
      LogNamespace = "estate-tinder";
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      UMask = "0077";
    };
    app =
      restrictions
      // {
        User = user;
        Group = user;
      };
    timer = {
      wantedBy = ["timers.target"];
      timerConfig = {
        OnBootSec = "30s";
        OnUnitActiveSec = "50s";
        AccuracySec = "5s";
      };
    };
    secretFile = ../../secrets/estate-tinder.yaml;
  in {
    users.groups.${user} = {};
    users.users.${user} = {
      isSystemUser = true;
      group = user;
    };
    users.users.${worker} = {
      isSystemUser = true;
      group = user;
    };
    users.users.${db} = {
      isSystemUser = true;
      group = user;
    };

    environment.etc."systemd/journald@estate-tinder.conf".text = ''
      [Journal]
      MaxRetentionSec=14day
      MaxFileSec=1day
      SystemMaxUse=128M
    '';

    sops.secrets."estate/api" = {
      sopsFile = secretFile;
      restartUnits = ["estate-tinder-api.service"];
    };
    sops.secrets."estate/collector" = {
      sopsFile = secretFile;
    };

    # Separate cluster and peer authentication, no shared Jamye role or TCP listener.
    systemd.services.estate-tinder-db = {
      wantedBy = ["multi-user.target"];
      environment = {
        PGDATA = "/var/lib/${db}/data";
        PGHOST = socket;
        PGDATABASE = "postgres";
      };
      path = [pg];
      preStart = ''
        if [[ ! -e "$PGDATA/PG_VERSION" ]]; then
          initdb --auth-local=peer --auth-host=reject --locale=C --encoding=UTF8
        fi
      '';
      serviceConfig =
        restrictions
        // {
          User = db;
          Group = user;
          Type = "notify";
          StateDirectory = db;
          StateDirectoryMode = "0700";
          RuntimeDirectory = db;
          RuntimeDirectoryMode = "0750";
          ExecStart = "${pg}/bin/postgres -c hba_file=${hba} -c ident_file=${ident} -c listen_addresses= -k ${socket} -c unix_socket_permissions=0770 -c log_min_error_statement=panic -c log_parameter_max_length_on_error=0";
          KillSignal = "SIGINT";
          Restart = "on-failure";
        };
      postStart = ''
        if [[ $(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT 1 FROM pg_roles WHERE rolname='${user}'") != 1 ]]; then
          createuser --no-superuser --no-createdb --no-createrole ${user}
        fi
        if [[ $(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT 1 FROM pg_database WHERE datname='estate'") != 1 ]]; then
          createdb --owner=${user} estate
        fi
      '';
    };

    systemd.services.estate-tinder-migrate = {
      after = ["estate-tinder-db.service"];
      requires = ["estate-tinder-db.service"];
      environment = env;
      serviceConfig =
        app
        // {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${command} alembic upgrade head";
        };
    };

    systemd.services.estate-tinder-api = {
      wantedBy = ["multi-user.target"];
      after = ["estate-tinder-migrate.service"];
      requires = ["estate-tinder-migrate.service"];
      environment = env // {ESTATE_DELETION_WEB_ORIGIN = "https://${domain}";};
      serviceConfig =
        app
        // {
          EnvironmentFile = config.sops.secrets."estate/api".path;
          ExecStart = "${command} uvicorn estate_api.app:create_app --factory --host 127.0.0.1 --port ${port} --no-access-log --no-proxy-headers";
          Restart = "on-failure";
          RestartSec = "5s";
        };
    };

    # A slow provider must not delay the next schedule check.
    systemd.timers.estate-tinder-schedule = timer;
    systemd.services.estate-tinder-schedule = {
      after = ["estate-tinder-migrate.service"];
      requires = ["estate-tinder-migrate.service"];
      environment = env;
      serviceConfig =
        app
        // {
          Type = "oneshot";
          ExecStart = "${command} estate_api.collector schedule-refreshes";
          StandardOutput = "null";
        };
    };

    systemd.timers.estate-tinder-collector = timer;
    systemd.services.estate-tinder-collector = {
      wants = ["network-online.target"];
      after = ["estate-tinder-migrate.service" "network-online.target"];
      requires = ["estate-tinder-migrate.service"];
      environment = env;
      serviceConfig =
        app
        // {
          Type = "oneshot";
          User = worker;
          EnvironmentFile = config.sops.secrets."estate/collector".path;
          ExecStart = "${command} estate_api.collector run --max-jobs 4 --max-requests-per-job 10";
          StandardOutput = "null";
        };
    };

    systemd.services.estate-tinder-monitor = {
      wantedBy = ["multi-user.target"];
      after = ["estate-tinder-api.service"];
      # Restart on missing output as well as process exit. Samples are 300s apart.
      script = ''
        while IFS= read -r -t 360 report; do
          printf '%s\n' "$report"
        done < <(${command} estate_api.health_monitor --api-origin http://127.0.0.1:${port})
        echo "Health monitor stopped reporting" >&2
        exit 1
      '';
      serviceConfig =
        restrictions
        // {
          DynamicUser = true;
          Restart = "always";
          RestartSec = "10s";
        };
    };

    # Only yggdrasil can reach the loopback API over the tailnet.
    systemd.sockets.estate-tinder-ingress = {
      wantedBy = ["sockets.target"];
      listenStreams = ["${host}:${port}"];
      socketConfig = {
        FreeBind = true;
        IPAddressDeny = "any";
        IPAddressAllow = "${edge}/32";
      };
    };
    systemd.services.estate-tinder-ingress = {
      after = ["estate-tinder-api.service"];
      requires = ["estate-tinder-api.service"];
      serviceConfig =
        restrictions
        // {
          DynamicUser = true;
          ExecStart = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd 127.0.0.1:${port}";
        };
    };
  };
}
