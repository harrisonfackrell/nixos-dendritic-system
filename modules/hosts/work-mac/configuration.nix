{ inputs, ... }: {
    flake.darwinModules.workMacConfiguration = { pkgs, ... }: {
        imports = [
            inputs.home-manager.darwinModules.home-manager
            inputs.nix-homebrew.darwinModules.nix-homebrew
        ];

        nixpkgs.hostPlatform = "aarch64-darwin";
        nixpkgs.config.allowUnfreePredicate = pkg:
            builtins.elem (pkgs.lib.getName pkg) [ "lmstudio" "postman" ];

        nix.settings = {
            experimental-features = [ "nix-command" "flakes" ];
            always-allow-substitutes = true;
            bash-prompt-prefix = "(nix:$name)\\040";
            extra-nix-path = [ "nixpkgs=flake:nixpkgs" ];
        };

        # Keep the installer's system-wide shell files and existing user config.
        programs.bash.enable = false;
        programs.zsh.enable = false;

        # Leave macOS and work-managed SSH configuration untouched.
        services.openssh.hostKeys = [ ];
        environment.etc."ssh/ssh_config.d/100-nix-darwin.conf".enable = false;
        environment.etc."ssh/sshd_config.d/100-nix-darwin.conf".enable = false;
        environment.etc."ssh/sshd_config.d/101-authorized-keys.conf".enable = false;

        users.users."harrison.fackrell".home = "/Users/harrison.fackrell";
        system.primaryUser = "harrison.fackrell";
        system.stateVersion = 6;

        nix-homebrew = {
            enable = true;
            user = "harrison.fackrell";
        };

        homebrew = {
            enable = true;
            casks = [
                "wizcli"
                "insomnium"
            ];
        };

        home-manager = {
            useGlobalPkgs = true;
            useUserPackages = true;
            users."harrison.fackrell" = {
                home.packages = with pkgs; [
                    bashInteractive
                    caddy
                    coreutils
                    devenv
                    docker
                    insomnia
                    jellyfin-media-player
                    wget
                    git
                    nodejs
                ];
                home.stateVersion = "26.05";
            };
        };
    };
}
