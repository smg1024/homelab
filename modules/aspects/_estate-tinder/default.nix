{pkgs}: let
  pin = builtins.fromJSON (builtins.readFile ./source.json);
in
  pkgs.callPackage ./package.nix {
    # The authenticated prefetch step populates this fixed-output path.
    src = builtins.fetchTarball {
      url = "https://api.github.com/repos/smg1024/estate-tinder/tarball/${pin.rev}";
      inherit (pin) sha256;
    };
  }
