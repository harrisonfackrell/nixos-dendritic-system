{ self, inputs, ... }:
{
    # Open WebUI configuration with SearXNG integration for web search capabilities
    flake.nixosModules.openwebui = { config, lib, pkgs, webuiUrl, ... }: {
        services.open-webui = {
            enable = true;
            port = 8080;
            host = "0.0.0.0";
            openFirewall = true;
            
            environment = {
                # Public URL the instance is reached at; used for OAuth and
                # self-referencing links.
                WEBUI_URL = webuiUrl;
                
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
    };
}