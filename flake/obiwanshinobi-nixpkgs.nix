{ inputs, ... }: {
    # Shared wiring for the obiwanshinobi-nixpkgs input. This file is
    # imported once from flake.nix's imports (not import-tree: it
    # defines flake attributes, not a module body).
    #
    # `flake.nixosModules.obiwanshinobi-nixpkgs` applies the input's
    # overlay to every host; the three service modules are re-exported
    # verbatim under their own names so hosts keep using
    # `self.nixosModules.azerothcore` etc. without naming the input
    # everywhere.
    flake.nixosModules.obiwanshinobi-nixpkgs = { lib, ... }: {
        nixpkgs.overlays = [ inputs.obiwanshinobi-nixpkgs.overlays.default ];
    };

    flake.nixosModules.azerothcore = inputs.obiwanshinobi-nixpkgs.nixosModules.azerothcore;
    flake.nixosModules.isowind = inputs.obiwanshinobi-nixpkgs.nixosModules.isowind;
    flake.nixosModules.szurubooru-tagger = inputs.obiwanshinobi-nixpkgs.nixosModules.szurubooru-tagger;
}