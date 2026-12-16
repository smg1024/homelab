{self, ...}: {
  perSystem = {
    pkgs,
    system,
    ...
  }: let
    onArm = pkgs.lib.optionalAttrs (system == "aarch64-linux" || system == "aarch64-darwin");
    estate = import ./aspects/_estate-tinder {inherit pkgs;};
  in {
    packages =
      {docs = pkgs.callPackage ../docs/package.nix {};}
      // onArm {
        estate-tinder = estate;
      };
    devShells =
      {docs = pkgs.callPackage ../docs/shell.nix {};}
      // onArm {
        estate-tinder-test = pkgs.mkShellNoCC {
          packages = [estate (pkgs.lib.getBin pkgs.postgresql_17) pkgs.curl pkgs.jq pkgs.age pkgs.python3 pkgs.coreutils];
        };
      };
    checks.minio-compat = import ../tests/minio-compat.nix {
      inherit pkgs;
      hosts = self.nixosConfigurations;
    };
    formatter = pkgs.alejandra;
  };
}
