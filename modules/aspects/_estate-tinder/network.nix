{
  domain = "estate-tinder-backend.ridewithmin.com";
  edge = "100.121.86.93";
  host = "100.109.5.100";
  port = "18080";
  vault = "100.80.43.107";
  ledgerPort = "5549";

  # Separate approvals for provisioning, publication and daily transfers.
  provisionVault = false;
  publishLedger = false;
  sendBackups = false;
}
