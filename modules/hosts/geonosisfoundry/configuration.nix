{ self, inputs, ... }: {
    flake.nixosModules.geonosisfoundryConfiguration = { config, lib, pkgs, modulesPath, ... }: {
        imports = [
            self.nixosModules.geonosisfoundryHardware
            self.nixosModules.obiwanshinobi-nixpkgs
            self.nixosModules.llamaswap
        ];

        environment.variables = {
            ROCR_VISIBLE_DEVICES = "GPU-3ed350fda515baee";
        };

        nix.settings = {
            experimental-features = [ "nix-command" "flakes" ];
        };

        nixpkgs.config.allowUnfree = true;

        networking = {
            nftables.enable = true;
        };

        users.users.obiwanshinobi = {
            isNormalUser = true;
            description = "ObiwanShinobi";
            extraGroups = [ "networkmanager" "wheel" "video" "render" "root" ];
        };

        time.timeZone = "America/Denver";

        environment.systemPackages = with pkgs; [
            neovim
            wget
            git
            htop
            pciutils
            vulkan-tools
        ];

        system.stateVersion = "25.05";
    };
}
