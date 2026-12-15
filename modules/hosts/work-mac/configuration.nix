{ inputs, ... }: {
    flake.darwinModules.workMacConfiguration = { pkgs, ... }: {
        imports = [
            inputs.home-manager.darwinModules.home-manager
            inputs.nix-homebrew.darwinModules.nix-homebrew
        ];

        nixpkgs.hostPlatform = "aarch64-darwin";
        environment.systemPath = [
            "/Users/harrison.fackrell/.nix-profile/bin"
            "/etc/profiles/per-user/harrison.fackrell/bin"
            "/run/current-system/sw/bin"
            "/nix/var/nix/profiles/default/bin"
            "/opt/homebrew/bin"
            "/opt/homebrew/sbin"
            "/usr/local/bin"
            "/usr/bin"
            "/bin"
            "/usr/sbin"
            "/sbin"
        ];

        nix.settings = {
            experimental-features = [ "nix-command" "flakes" ];
            always-allow-substitutes = true;
            bash-prompt-prefix = "(nix:$name)\\040";
            extra-nix-path = [ "nixpkgs=flake:nixpkgs" ];
        };

        # Keep the installer's system-wide shell files and existing user config.
        programs.bash.enable = true;
        programs.zsh.enable = true;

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
            mutableTaps = false;
            taps = {
                "yokomohoyo/homebrew-tap" = pkgs.fetchFromGitHub {
                    owner = "yokomohoyo";
                    repo = "homebrew-tap";
                    rev = "fb2bd5e2c16283594f307a566f5ad6c7e16cff63";
                    hash = "sha256-DolGC8VLf/ZUIwBYj8vfqnBdxrJDN6dpqVDei8N/CtE=";
                };
            };
            trust = {
                casks = [ "yokomohoyo/homebrew-tap/insomnium" ];
            };
        };

        homebrew = {
            enable = true;
            enableZshIntegration = true;
            enableBashIntegration = true;
            casks = [
                "wizcli"
                "yokomohoyo/homebrew-tap/insomnium"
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
