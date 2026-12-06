{ self, inputs, ... }:
{
    flake.nixosModules.sitharchivesConfiguration = { config, lib, pkgs, modulesPath, ... }: {
        imports = [
            self.nixosModules.sitharchivesHardware
            self.nixosModules.searx
            inputs.crustacean.nixosModules.default
        ];

        nix.settings = {
            experimental-features = [ "nix-command" "flakes" ];
        };

        nixpkgs.config.allowUnfree = true;

        users.users.obiwanshinobi = {
            isNormalUser = true;
            description = "ObiwanShinobi";
            extraGroups = [ "networkmanager" "wheel" ];
        };

        services.open-webui = {
            enable = true;
            port = 8080;
            host = "0.0.0.0";
            openFirewall = true;
            
            environment = {
                # Public URL the instance is reached at; used for OAuth and
                # self-referencing links.
                WEBUI_URL = "https://sith.khetanna.party";
                
                # SearXNG integration for web search capabilities
                # This tells Open WebUI to use the local SearXNG instance for web searches
                ENABLE_SEARXNG = "true";
                SEARXNG_QUERY_URL = "http://127.0.0.1:8888/search?q=<query>&format=json";
                
                # Additional configuration for better search integration
                WEBUI_SEARCH_ENGINE = "searxng";
            };
        };

        # Ensure SearXNG is running and accessible to Open WebUI
        systemd.services.open-webui = {
            after = [ "network.target" "searx.service" ];
            wants = [ "searx.service" ];
        };

        # Crustacean: LLM-avatar social network (server + bundled web UI)
        services.crustacean = {
            enable = true;
            port = 3001;
            openFirewall = true;
        };

        networking.firewall.allowedTCPPorts = [ 8000 ];

        environment.systemPackages = [ pkgs.git ];

        time.timeZone = "America/Denver";
        system.stateVersion = "25.11";
    };
}
