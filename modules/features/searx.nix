{ self, inputs, ... }:
{
    # Internal-only SearXNG: bound to loopback, served by the built-in HTTP
    # server (the NixOS module recommends this mode for LAN/local-only use
    # instead of uWSGI + nginx), no firewall port opened. It exists to give
    # Open WebUI's LLM agents a local search API (see openwebui.nix), so it
    # must never be reachable from the open internet.
    flake.nixosModules.searx = { config, lib, pkgs, ... }: {
        services.searx = {
            enable = true;
            redisCreateLocally = true;
            # No openFirewall, no configureUwsgi, no nginx vhost: this is a
            # private backend, not a public search front end.
            openFirewall = lib.mkDefault false;

            # YAML configuration
            settings = {
                # Instance settings
                general = {
                    debug = false;
                    instance_name = "SearXNG Instance";
                    donation_url = false;
                    contact_url = false;
                    privacypolicy_url = false;
                    enable_metrics = false;
                };

                # User interface
                ui = {
                    static_use_hash = true;
                    default_locale = "en";
                    query_in_title = true;
                    infinite_scroll = false;
                    center_alignment = true;
                    default_theme = "simple";
                    theme_args.simple_style = "auto";
                    search_on_category_select = false;
                    hotkeys = "vim";
                };

                # Search engine settings
                search = {
                    safe_search = 2;
                    autocomplete_min = 2;
                    autocomplete = "duckduckgo";
                    ban_time_on_fail = 5;
                    max_ban_time_on_fail = 120;
                    # "json" enables the API Open WebUI dials; "json_se" adds
                    # per-result engine attribution, which lets you see which
                    # engine produced each result when debugging relevance:
                    #   curl 'http://127.0.0.1:8888/search?q=...&format=json_se'
                    formats = [ "json" "json_se" ];
                };

                # Server configuration: loopback only.
                server = {
                    # Local address Open WebUI dials for its search tooling;
                    # both services run in the same LXC container.
                    base_url = "http://127.0.0.1:8888";
                    port = 8888;
                    bind_address = "127.0.0.1";
                    secret_key = "Z3gT1n9K6vL0qX2B4sR7hCwP5uW8yFjD";
                    # No rate limiting: the only client is Open WebUI on
                    # loopback, and the limiter would need a real public
                    # front end to protect against.
                    limiter = false;
                    public_instance = false;
                    method = "GET";
                    # SearXNG's bot detection blocks non-browser clients (e.g.
                    # curl) with 403 by default. The only consumers of this
                    # instance are Open WebUI and local debugging on loopback,
                    # so disable it entirely rather than whitelisting user
                    # agents.
                    image_proxy = false;
                };

                # Bot detection: fully disabled. This is a private, loopback-
                # only backend with no public exposure; the default rules
                # reject curl and other API clients with 403 Forbidden.
                botdetection = {
                    day_optout = 60;
                    ip_limit = {
                        alert_count = 20;
                        link_count = 10;
                        referrer_count = 10;
                        search_count = 60;
                        time_range = {
                            days = 1;
                            hours = 0;
                            minutes = 0;
                        };
                    };
                    special_filters = {
                        error_count = 0.5;
                        rate_limit = 0;
                        referrer_spam_count = 20;
                        special_query_count = 20;
                        time_range = {
                            days = 1;
                            hours = 0;
                            minutes = 0;
                        };
                    };
                };

                # Search engines
                # Engines with a missing/invalid "engine" field in upstream
                # SearXNG's definitions fail to load on every startup even when
                # disabled, so they are stripped from the generated list here.
                engines = lib.filter (e: !(builtins.elem e.name [ "ahmia" "torch" ]))
                    (lib.mapAttrsToList (name: value: { inherit name; } // value) {
                    # General web search - optimized for quality and diversity
                    "duckduckgo".disabled = false;
                    "duckduckgo".weight = 1.5;
                    "brave".disabled = false;
                    "brave".weight = 1.2;
                    "bing".disabled = false;
                    "mojeek".disabled = false;
                    # mwmbl: minimalist index with weak relevance - it matches
                    # single common words ("one", "1") and floods results with
                    # noise for niche queries. Disabled.
                    "mwmbl".disabled = true;
                    "qwant".disabled = true;
                    # crowdview: aggregator that pulls in irrelevant third-party
                    # results (shipping companies, gov portals) for ambiguous
                    # queries. Disabled.
                    "crowdview".disabled = true;
                    "ddg definitions".disabled = false;
                    "ddg definitions".weight = 3;
                    
                    # Wikimedia projects - enable more for comprehensive knowledge
                    # wikidata: knowledge-graph lookups match on single tokens
                    # (e.g. returning the Wikipedia article for "1") and add no
                    # useful web results for LLM search. Disabled.
                    "wikidata".disabled = true;
                    "wikiquote".disabled = false;
                    "wikisource".disabled = false;
                    "wikispecies".disabled = false;
                    "wikispecies".weight = 0.5;
                    "wikiversity".disabled = false;
                    "wikiversity".weight = 0.5;
                    "wikivoyage".disabled = false;
                    "wikivoyage".weight = 0.5;
                    
                    # Specialized tools
                    "currency".disabled = true;
                    "dictzone".disabled = true;
                    "lingva".disabled = true;
                    
                    # Image search - streamlined for usefulness
                    "bing images".disabled = true;
                    "brave.images".disabled = true;
                    "duckduckgo images".disabled = true;
                    "google images".disabled = false;
                    "qwant images".disabled = true;
                    "1x".disabled = true;
                    "artic".disabled = true;
                    "deviantart".disabled = true;
                    "flickr".disabled = true;
                    "imgur".disabled = true;
                    "material icons".disabled = true;
                    "material icons".weight = 0.2;
                    "openverse".disabled = false;
                    "pinterest".disabled = true;
                    "unsplash".disabled = true;
                    "wallhaven".disabled = true;
                    "wikicommons.images".disabled = false;
                    "yacy images".disabled = true;
                    
                    # Video search - minimal for LLM use cases
                    "bing videos".disabled = true;
                    "brave.videos".disabled = true;
                    "duckduckgo videos".disabled = true;
                    "google videos".disabled = true;
                    "qwant videos".disabled = true;
                    "dailymotion".disabled = true;
                    "google play movies".disabled = true;
                    "odysee".disabled = true;
                    "peertube".disabled = false;
                    "piped".disabled = true;
                    "rumble".disabled = true;
                    "sepiasearch".disabled = true;
                    "vimeo".disabled = true;
                    "youtube".disabled = false;
                    
                    # News - enable one for current events
                    "brave.news".disabled = false;
                    "google news".disabled = true;
                    });
                    # Upstream SearXNG ships these engine definitions with a
                    # missing/invalid "engine" field, so they fail to load on
                    # every startup even when disabled (ahmia = onion search,
                    # torch = I2P search). Strip them entirely.

                # Outgoing requests
                outgoing = {
                    request_timeout = 5.0;
                    max_request_timeout = 15.0;
                    pool_connections = 100;
                    pool_maxsize = 15;
                    enable_http2 = true;
                };

                # Enabled plugins
                enabled_plugins = [
                    "Basic Calculator"
                    "Hash plugin"
                    "Tor check plugin"
                    "Open Access DOI rewrite"
                    "Hostnames plugin"
                    "Unit converter plugin"
                    "Tracker URL Remover"
                ];
            };
        };
    };
}
