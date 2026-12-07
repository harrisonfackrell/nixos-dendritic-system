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
                
                # Web search via the local SearXNG instance (see searx.nix).
                # NOTE: these are the env var names Open WebUI 0.13.x actually
                # reads (backend/open_webui/config.py): ENABLE_WEB_SEARCH,
                # WEB_SEARCH_ENGINE and SEARXNG_QUERY_URL. The <query> token is
                # substituted by the search engine; SearXNG's JSON API must be
                # enabled in settings.yml (it is, via formats = [ "json" ]).
                ENABLE_WEB_SEARCH = "true";
                WEB_SEARCH_ENGINE = "searxng";
                SEARXNG_QUERY_URL = "http://127.0.0.1:8888/search?q=<query>&format=json";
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

        # Szurubooru image board service
        services.szurubooru = {
            enable = true;
            
            server = {
                port = 8000;
                host = "0.0.0.0";
                
                settings = {
                    name = "Sith Archives";
                    domain = "http://sith.khetanna.party:8000";
                    
                    # Secret file for password hashing and static content
                    # NOTE: Replace with actual secret file path in production
                    secretFile = "/etc/nixos/szurubooru-secret";
                };
            };
            
            database = {
                host = "localhost";
                port = 5432;
                name = "szurubooru";
                user = "szurubooru";
                # NOTE: Replace with actual password file path in production
                passwordFile = "/etc/nixos/szurubooru-db-password";
            };
        };

        # Fix for nixpkgs module bug: the szurubooru service references
        # szurubooru-client.service in wantedBy/before, but that service is
        # never defined (the client is just static files). This causes a
        # restart loop. Override to remove the reference.
        systemd.services.szurubooru = {
            wantedBy = lib.mkForce [ "multi-user.target" ];
            before = lib.mkForce [ ];
        };

        # Enable PostgreSQL for Szurubooru.
        # The szurubooru module connects over TCP with password auth
        # (postgresql://szurubooru:...@localhost:5432/szurubooru). NixOS's
        # default pg_hba.conf already allows md5 logins from 127.0.0.1, so no
        # custom authentication rules are needed here.
        services.postgresql = {
            enable = true;
            ensureDatabases = [ "szurubooru" ];
            ensureUsers = [
                {
                    name = "szurubooru";
                    # Grants ownership of the same-named database (must be
                    # listed in ensureDatabases, which it is above).
                    ensureDBOwnership = true;
                }
            ];
        };

        # Secret management - these files must exist before szurubooru.service
        # starts (systemd LoadCredential fails on missing files). The szurubooru
        # user/group are created automatically by this module's activation
        # script, so pre-deployment secret files should be root-owned 0600 --
        # LoadCredential runs as PID 1 before dropping privileges, so the
        # service user never needs to own or read them. Create them with:
        #   install -m0600 /dev/null /run/secrets/szurubooru-secret
        #   echo "$(openssl rand -hex 32)" > /run/secrets/szurubooru-secret
        # (same for szurubooru-db-password). Note: /run is tmpfs, so these are
        # wiped on reboot unless persisted via agenix/sops-nix or a systemd
        # LoadCredential= set from an encrypted store.

        # Nginx reverse proxy to serve Szurubooru and Crustacean under subpaths
        # This avoids conflict with Open WebUI which runs on port 8080 at the root path
        services.nginx = {
            enable = true;
            
            virtualHosts."sith.khetanna.party" = {
                # Listen on HTTP (will be redirected to HTTPS by your external proxy)
                listen = [
                    { addr = "0.0.0.0"; port = 80; }
                ];
                
                # Szurubooru API requests go to the szurubooru server
                locations."/szurubooru/api/".proxyPass = "http://127.0.0.1:8000/";
                
                # Static data files (uploads, thumbnails) served from szurubooru's data directory
                locations."/szurubooru/data/".alias = "${config.services.szurubooru.dataDir}/data/";
                
                # Szurubooru client files served under /szurubooru/ subpath
                locations."/szurubooru/" = {
                    alias = "${config.services.szurubooru.client.package}/";
                    tryFiles = "$uri $uri/index.htm";
                };
                
                # Crustacean web app proxied under /crustacean/ subpath
                locations."/crustacean/".proxyPass = "http://127.0.0.1:3001/";
                
                # Security headers
                extraConfig = ''
                    add_header X-Frame-Options "SAMEORIGIN" always;
                    add_header X-Content-Type-Options "nosniff" always;
                    add_header X-XSS-Protection "1; mode=block" always;
                    
                    # Rate limiting for APIs (optional but recommended for public exposure)
                    limit_req zone=szuru burst=20 nodelay;
                '';
            };
            
            # Rate limiting zone for szurubooru API
            recommendedTlsSettings = true;
            recommendedGzipSettings = true;
            recommendedOptimisation = true;
            recommendedProxySettings = true;
        };
        
        # Define rate limit zone (must be in http context)
        services.nginx.httpConfig = ''
            limit_req_zone $binary_remote_addr zone=szuru:10m rate=10r/s;
        '';

        networking.firewall.allowedTCPPorts = [ 80 8000 ];

        environment.systemPackages = [ pkgs.git ];

        time.timeZone = "America/Denver";
        system.stateVersion = "25.11";
    };
}
