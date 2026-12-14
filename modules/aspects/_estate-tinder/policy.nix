{
  restrictions = {
    LogNamespace = "estate-tinder";
    NoNewPrivileges = true;
    PrivateTmp = true;
    ProtectHome = true;
    ProtectSystem = "strict";
    UMask = "0077";
  };
  journal = ''
    [Journal]
    MaxRetentionSec=14day
    MaxFileSec=1day
    SystemMaxUse=128M
  '';
}
