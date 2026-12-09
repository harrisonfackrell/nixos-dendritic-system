{ self, inputs, ... }:
{
    flake.nixosModules.sitharchivesConfiguration = { config, lib, pkgs, modulesPath, ... }: {
        imports = [
            self.nixosModules.sitharchivesHardware
            self.nixosModules.searx
            self.nixosModules.szurubooru-tagger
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
                    # Public domain for the board. MUST be https: this value
                    # feeds data_url (${domain}/data/), and contentUrl /
                    # thumbnailUrl in API responses are built from it at
                    # request time (not stored in the DB). On an http value,
                    # browsers on https://archive.khetanna.party block every
                    # post image as mixed content. The public TLS is
                    # terminated by the outer proxy; this host's nginx
                    # itself still listens on plain port 80.
                    domain = "https://archive.khetanna.party";

                    # Snapshot webhook for the vision-LLM auto-tagger (see
                    # services.szurubooru-tagger below). Fired by the server
                    # on post creation; the listener answers 200 immediately,
                    # so this never delays upload requests.
                    webhooks = [ "http://127.0.0.1:8917/webhook" ];

                    # Access control: private board.
                    #
                    # The server merges config.yaml recursively over its
                    # shipped config.yaml.dist defaults, so only these keys
                    # override; everything else keeps its upstream default.
                    # "nobody" is the top of the rank ladder (anonymous ->
                    # restricted -> regular -> power -> moderator ->
                    # administrator -> nobody) and no user can hold it, so
                    # "nobody" means "no one".
                    privileges = {
                        # Disable self-registration: accounts are created
                        # manually with szuru-admin (shipped in the
                        # szurubooru server package):
                        #   szuru-admin user:create <name> <password> --role regular
                        "users:create:self" = "nobody";
                        # Fully private: anonymous users may not read the
                        # board at all. Login still works for existing
                        # accounts (user_tokens:create:self defaults to
                        # regular, i.e. anonymous may log in but nothing
                        # else).
                        "posts:list" = "regular";
                        "posts:view" = "regular";
                        "posts:view:featured" = "regular";
                        "tags:list" = "regular";
                        "tags:view" = "regular";
                        "pools:list" = "regular";
                        "pools:view" = "regular";
                        "tag_categories:list" = "regular";
                        "tag_categories:view" = "regular";
                    };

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

        # Vision-LLM auto-tagger (modules/services/szurubooru-tagger):
        # listens for szurubooru's post-create snapshot webhook (configured
        # in server.settings.webhooks above) and tags each new post with
        # llama-swap's vision model on geonosisfoundry.
        #
        # Secret (kept OUT of this repo, same convention as szurubooru's;
        # create before the first rebuild, or both tagger units fail to
        # start — LoadCredential errors on missing files):
        #   /etc/nixos/szurubooru-tagger-token (root 0600) -- one line
        #       <username>:<user-token> for a dedicated szurubooru account
        #       (regular rank is enough; needs posts:edit:tags + tags:create).
        #       Create the account as an administrator (the szuru-admin CLI
        #       in this pinned version has no user:create subcommand): via
        #       the client's user-management screen, or
        #         curl -X POST "http://127.0.0.1:8000/users/" \
        #           -H "Authorization: Basic $(echo -n admin:pass | base64)" \
        #           --data-urlencode name=tagger \
        #           --data-urlencode password=<password> \
        #           --data-urlencode rank=regular
        #       then issue a user token (UI: log in as that account ->
        #       account settings -> user tokens; or as admin:
        #       POST /api/user-token/tagger/).
        #
        # Tag the existing library whenever wanted:
        #   systemctl start szurubooru-tagger-backfill
        #   journalctl -u szurubooru-tagger-backfill -f
        services.szurubooru-tagger = {
            enable = true;
            base_url = "http://127.0.0.1:8000";
            llm_url = "http://192.168.0.138:5001";
            model = "MeroMero Sparse (Thinking)";
            data_dir = config.services.szurubooru.server.settings.data_dir;
            tokenFile = "/etc/nixos/szurubooru-tagger-token";
            prompt = ''
                You are the automatic tagger for a small private image board.
                Look at the image carefully and suggest tags for it.

                Available tag vocabulary (one per line, most-used first; an
                entry may be followed by a short description after a colon):
                {{VOCABULARY}}

                Tags already on this post:
                {{EXISTING_TAGS}}

                Rules:
                - You are restricted ONLY to the vocabulary available in this prompt. Do not
                  invent near-duplicates or variants of tags.
                - Only add tags that are clearly and verifiably present in the
                  image. When in doubt, omit the tag.
                - Do not repeat tags that are already on the post.
                - Choose the safety rating that best describes the image:
                  "safe", "sketchy", or "unsafe".
                - Accurate tagging is essential for accessibility, especially if the content is harmful.
                  Correctly-tagged images can later be appropriately removed from the dataset, if appropriate.

                Reply with a single JSON object and nothing else, in exactly
                this format:
                {"tags": ["tag_one", "tag_two"], "safety": "safe"}
            '';
            # Offer the model only the board's qualia group, with
            # (truncated) descriptions, so it sees what each tag means
            # rather than bare names; tags outside the group are still
            # preserved via {{EXISTING_TAGS}}.
            # The LLM is fast enough that backfill doesn't need any
            # politeness delay.
            backfillDelay = 0;
            vocabGroups = [ "qualia" "meta" ];
            vocabDescriptions = true;
            vocabDescriptionLimit = 1000;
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

        networking.firewall.allowedTCPPorts = [ 8000 80 443 ];

        # Second, deliberately narrow reverse proxy.
        #
        # The LXC on the Proxmox host running the main nginx proxy container
        # cannot reach the local szurubooru filesystem (client images etc.),
        # so it proxies archive.khetanna.party to THIS host instead. Only this
        # single vhost is defined: it matches archive.khetanna.party and
        # forwards to the szurubooru client on 127.0.0.1:8000. No other
        # sitharchives service is proxied or touched here, and no other
        # service on this host owns port 80/443 (searx intentionally runs
        # without an nginx vhost), so enabling nginx cannot break routing of
        # existing services. sith.khetanna.party is served by Open WebUI on
        # port 8080 directly, not by nginx, and is unaffected.
        #
        # TODO: once TLS is provisioned (e.g. acme-certifier or certbot from
        # the main proxy), replace the plain 80 listener with a 443 ssl one
        # and drop 80.
        # TODO (optional, recommended): restrict 80/443 to the Proxmox LXC's
        # LAN IP once known, replacing the blanket rules with e.g.:
        #   allowedTCPPortRanges = [
        #     { from = 80; to = 80; destinations = [ "192.168.x.y" ]; }
        #     { from = 443; to = 443; destinations = [ "192.168.x.y" ]; }
        #   ];
        #   allowedTCPPorts = [ 8000 ];
        # NOTE: the szurubooru nixpkgs module only runs the SERVER (the REST
        # API on port 8000, routes mounted at /). The CLIENT is a separate
        # static-file package (pkgs.szurubooru-client: html/js/css, entry file
        # index.htm) that nothing in the module serves — this vhost hosts it,
        # mirroring upstream's own client nginx.conf (client/nginx.conf.docker):
        #   /        -> static client files
        #   /api/*   -> proxied to the server with the /api prefix stripped
        #   /data/*  -> the uploaded-image data dir (config data_url, which
        #               defaults to ${domain}/data/, so the URLs line up)
        services.nginx = {
            enable = true;
            recommendedTlsSettings = true;
            virtualHosts."archive.khetanna.party" = {
                enableACME = false;
                forceSSL = false;
                root = "${config.services.szurubooru.client.package}/";
                locations."/" = {
                    # The client's entry file is index.htm; nginx's default
                    # index (index.html) would 403 on the directory.
                    index = "index.htm";
                    extraConfig = ''
                        try_files $uri $uri/ /index.htm;
                    '';
                };
                locations."/api/" = {
                    # Strip the /api prefix: the server's routes are mounted
                    # at / (e.g. /api/posts -> http://127.0.0.1:8000/posts).
                    proxyPass = "http://127.0.0.1:8000/";
                    proxyWebsockets = true;
                    extraConfig = ''
                        # Upstream's client nginx allows 1 GiB uploads; match it
                        # so large batch uploads don't fail at the proxy.
                        client_max_body_size 1g;
                    '';
                };
                locations."~ ^/api$" = {
                    extraConfig = ''
                        # Upstream client nginx redirects /api -> /api/ so
                        # the /api/ location above matches.
                        return 302 /api/;
                    '';
                };
                locations."/data/" = {
                    # Uploaded images/thumbnails (server config data_dir).
                    root = "${config.services.szurubooru.dataDir}";
                    # HTTP Basic Auth protects image URLs from being fetched
                    # by strangers who don't have a szurubooru session (the
                    # paths are guessable from the API responses, which are
                    # themselves now login-gated). Deliberately /data/ ONLY,
                    # not vhost-wide:
                    #   * szurubooru's login call sends its OWN
                    #     "Authorization: Basic <szurubooru user:pass>"
                    #     header, which vhost-wide auth would intercept and
                    #     validate against htpasswd instead;
                    #   * after login the client switches to
                    #     "Authorization: token ...", and nginx's auth_basic
                    #     rejects non-Basic Authorization schemes with 400,
                    #     which would break every API call.
                    # UX: the browser prompts once when the first image 401s,
                    # then caches the Basic credentials for the origin and
                    # reuses them on all <img> requests (which carry no
                    # explicit Authorization header, so they are unaffected
                    # by the API's own headers).
                    basicAuthFile = "/etc/nixos/szurubooru-htpasswd";
                    extraConfig = ''
                        sendfile on;
                        tcp_nopush on;
                        tcp_nodelay on;
                    '';
                };
            };
        };

        environment.systemPackages = [ pkgs.git ];

        time.timeZone = "America/Denver";
        system.stateVersion = "25.11";
    };
}
