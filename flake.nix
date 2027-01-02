{
    inputs = {
        nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
        flake-parts = {
            url = "github:hercules-ci/flake-parts";
        };
        apple-silicon = {
            url = "github:nix-community/nixos-apple-silicon";
            inputs.nixpkgs.follows = "nixpkgs";
        };
        import-tree = {
            url = "github:vic/import-tree";
        };
        wrapper-modules = {
            url = "github:BirdeeHub/nix-wrapper-modules";
            inputs.nixpkgs.follows = "nixpkgs";
        };
        home-manager = {
            url = "github:nix-community/home-manager";
            inputs.nixpkgs.follows = "nixpkgs";
        };
        nix-darwin = {
            url = "github:nix-darwin/nix-darwin";
            inputs.nixpkgs.follows = "nixpkgs";
        };
        nix-homebrew = {
            url = "github:zhaofengli/nix-homebrew";
        };
        noctalia = {
            url = "github:noctalia-dev/noctalia";
            inputs.nixpkgs.follows = "nixpkgs";
        };
        stylix = {
            url = "github:nix-community/stylix";
            inputs.nixpkgs.follows = "nixpkgs";
        };
        crustacean = {
            url = "github:harrisonfackrell/crustacean";
            inputs.nixpkgs.follows = "nixpkgs";
        };
        # Local development: point at the sibling checkout. Once the
        # repository is published, switch this to
        # "github:harrisonfackrell/obiwanshinobi-nixpkgs".
        obiwanshinobi-nixpkgs = {
            url = "path:/home/obiwanshinobi/Documents/obiwanshinobi-nixpkgs";
            inputs.nixpkgs.follows = "nixpkgs";
        };
        nix-minecraft = {
            url = "github:Infinidoge/nix-minecraft";
            inputs.nixpkgs.follows = "nixpkgs";
        };
    };

    outputs = inputs:
        inputs.flake-parts.lib.mkFlake { inherit inputs; } {
            systems = [ "aarch64-linux" "x86_64-linux" "aarch64-darwin" ];
            imports = [
                (inputs.import-tree ./modules)
                inputs.home-manager.flakeModules.home-manager
                # Apply the obiwanshinobi-nixpkgs overlay to every host
                # and re-export its modules as self.nixosModules.*.
                # Kept outside ./modules so import-tree does not pick
                # it up a second time.
                ./flake/obiwanshinobi-nixpkgs.nix
            ];
        };
}