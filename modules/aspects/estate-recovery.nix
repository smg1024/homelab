{
  den.aspects.estate-recovery.nixos = {
    lib,
    pkgs,
    ...
  }: let
    inherit (import ./_estate-tinder/network.nix) host vault ledgerPort provisionVault;
    authorizedKey =
      if provisionVault
      then "/run/secrets/recovery/authorized-key"
      else "none";
    secrets = ../../secrets + "/estate-recovery-midgard.yaml";
    db = "estate-tinder-ledger";
    inbox = "estate-inbox";
    directory = "/var/lib/estate-tinder-backups";
    socket = "/run/${db}";
    pg = pkgs.postgresql_17;
    hba = pkgs.writeText "pg_hba.conf" ''
      local all ${db} peer
      local estate_ledger estate_setup,estate_reader peer map=operator
      host estate_ledger estate_writer 127.0.0.1/32 scram-sha-256
    '';
    ident = pkgs.writeText "pg_ident.conf" ''
      operator poby estate_setup
      operator poby estate_reader
    '';
    archive = "${pkgs.python3}/bin/python3 -I ${./_estate-tinder/archive.py}";
    receive = pkgs.writeShellScript "receive-estate-backup" ''
      set -eu
      [[ "''${SSH_CONNECTION%% *}" == "${host}" ]] || exit 1
      umask 077
      cd ${directory}
      exec ${pkgs.coreutils}/bin/timeout 15m ${archive} receive
    '';
    restrictions = {
      LogNamespace = "estate-tinder";
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      UMask = "0077";
    };
  in {
    assertions = [
      {
        assertion = !provisionVault || builtins.pathExists secrets;
        message = "Prepare the encrypted Midgard recovery credentials before provisioning";
      }
    ];
    sops.secrets = lib.optionalAttrs provisionVault {
      "recovery/verifier" = {
        sopsFile = secrets;
        restartUnits = ["${db}.service"];
      };
      "recovery/authorized-key" = {
        sopsFile = secrets;
        owner = inbox;
      };
    };
    users.groups.${db}.members = ["poby"];
    users.users.${db} = {
      isSystemUser = true;
      group = db;
    };
    users.groups.${inbox} = {};
    users.users.${inbox} = {
      isSystemUser = true;
      group = inbox;
      shell = pkgs.bashInteractive;
    };
    services.openssh.extraConfig = ''
      Match User ${inbox}
        AuthorizedKeysFile ${authorizedKey}
        AuthenticationMethods publickey
        DisableForwarding yes
        PermitTTY no
        PermitUserRC no
        ForceCommand ${receive}
      Match all
    '';
    systemd.tmpfiles.rules = lib.optional provisionVault "d ${directory} 0700 ${inbox} ${inbox} -";
    environment.etc."systemd/journald@estate-tinder.conf".text = ''
      [Journal]
      MaxRetentionSec=14day
      MaxFileSec=1day
      SystemMaxUse=128M
    '';
    systemd.timers.estate-backup-sweep = {
      wantedBy = lib.optional provisionVault "timers.target";
      timerConfig = {
        OnCalendar = "minutely";
        AccuracySec = "5s";
        Persistent = true;
      };
    };
    systemd.services.estate-backup-sweep.serviceConfig =
      restrictions
      // {
        Type = "oneshot";
        User = inbox;
        WorkingDirectory = directory;
        ReadWritePaths = [directory];
        ExecStart = "${archive} sweep --monitor";
      };

    systemd.services.${db} = {
      wantedBy = lib.optional provisionVault "multi-user.target";
      environment = {
        PGDATA = "/var/lib/${db}/data";
        PGHOST = socket;
        PGPORT = ledgerPort;
        PGDATABASE = "postgres";
      };
      path = [pg pkgs.coreutils];
      preStart = ''
        if [[ ! -e "$PGDATA" ]]; then
          initdb --auth-local=peer --auth-host=reject --locale=C --encoding=UTF8
        fi
      '';
      serviceConfig =
        restrictions
        // {
          User = db;
          Group = db;
          Type = "notify";
          LoadCredential = ["verifier:/run/secrets/recovery/verifier"];
          StateDirectory = db;
          StateDirectoryMode = "0700";
          RuntimeDirectory = db;
          RuntimeDirectoryMode = "0750";
          ExecStart = "${pg}/bin/postgres -p ${ledgerPort} -c hba_file=${hba} -c ident_file=${ident} -c listen_addresses=127.0.0.1 -k ${socket} -c unix_socket_permissions=0770 -c log_min_error_statement=panic -c log_parameter_max_length_on_error=0";
          KillSignal = "SIGINT";
          Restart = "on-failure";
        };
      postStart = builtins.readFile ./_estate-tinder/ledger.sh;
    };
    systemd.sockets.estate-ledger-ingress = {
      wantedBy = lib.optional provisionVault "sockets.target";
      listenStreams = ["${vault}:${ledgerPort}"];
      socketConfig = {
        FreeBind = true;
        IPAddressDeny = "any";
        IPAddressAllow = "${host}/32";
      };
    };
    systemd.services.estate-ledger-ingress = {
      after = ["${db}.service"];
      requires = ["${db}.service"];
      serviceConfig =
        restrictions
        // {
          DynamicUser = true;
          ExecStart = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd 127.0.0.1:${ledgerPort}";
        };
    };
  };
}
