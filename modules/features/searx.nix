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
                #
                # Aggressive, minimal configuration. Open WebUI queries this
                # instance as /search?q=...&format=json with NO categories
                # parameter, which means SearXNG runs every engine in the
                # default "general" category on EVERY query. Upstream ships a
                # large number of engines enabled by default, and engines
                # without an explicit `categories:` line are implicitly
                # "general" -- so metasearch aggregators (dogpile, findborg),
                # top-level news sites (google news, bing news, yahoo news,
                # reuters), academic indexes (arxiv, google scholar, pubmed)
                # and misc junk (ebay, kickass, soundcloud, genius, 500px)
                # all fire on every single query and flood the results with
                # one-token incidental matches.
                #
                # Strategy: keep exactly five high-precision general engines
                # and explicitly disable every other engine that is enabled
                # by default upstream, so a future upstream default change
                # cannot silently reintroduce noise. If you want a category
                # back (images, videos, news, scholar, ...), un-disable the
                # specific engines below -- they only run when that category
                # is explicitly requested, so they do not pollute plain
                # general searches.
                #
                # On top of engine selection, the "Hostnames plugin" (see the
                # `hostnames` block below) strips news-portal homepages and
                # other junk domains from the results before they are merged,
                # because the general web engines themselves will happily rank
                # foxnews.com/cnn.com first for any query containing "news".
                engines = lib.filter (e: !(builtins.elem e.name [ "ahmia" "torch" ]))
                    (lib.mapAttrsToList (name: value: { inherit name; } // value) {
                    # --- Enabled: the only engines that run on plain queries ---
                    # Strong general web indexes with real relevance ranking.
                    "duckduckgo".disabled = false;
                    "duckduckgo".weight = 1.5;
                    "brave".disabled = false;
                    "brave".weight = 1.2;
                    "bing".disabled = false;
                    # mojeek: weak-relevance index that matches single common
                    # words ("one", "1") and floods results with noise for
                    # niche queries.
                    "mojeek".disabled = true;
                    # Wikipedia is the single most useful "general" result
                    # source for an LLM: dense, factual, no ads or news noise.
                    "wikipedia".disabled = false;
                    "wikipedia".weight = 1.2;
                    # Dictionary definitions beat top-10 web spam for short
                    # single-word queries; weight high so they rank at the top.
                    "ddg definitions".disabled = false;
                    "ddg definitions".weight = 3;

                    # --- General web: disabled upstream-default noise ---
                    # metasearch aggregators: they re-serve other engines'
                    # raw output and match single common words aggressively.
                    "dogpile".disabled = true;
                    "findborg".disabled = true;
                    "crowdview".disabled = true;
                    "mwmbl".disabled = true;
                    "startpage".disabled = true;  # also inactive upstream (PoW captcha)
                    "sepiasearch".disabled = true;
                    "yep".disabled = true;
                    "qwant".disabled = true;
                    "yandex api".disabled = true;
                    "braveapi".disabled = true;   # needs an API key
                    "exaapi".disabled = true;     # needs an API key
                    "jina".disabled = true;       # needs an API key
                    "google cse".disabled = true; # needs an API key
                    "wikidata".disabled = true;   # knowledge graph: single-token matches
                    "wikimini".disabled = true;

                    # --- News: disabled (top-level news sites are the
                    #     "stupid irrelevant results") ---
                    "google news".disabled = true;
                    "bing news".disabled = true;
                    "yahoo news".disabled = true;
                    "duckduckgo news".disabled = true;
                    "brave.news".disabled = true;
                    "reuters".disabled = true;
                    "dogpile news".disabled = true;
                    "findborg news".disabled = true;
                    "mojeek news".disabled = true;
                    "startpage news".disabled = true;
                    "wikinews".disabled = true;
                    "sina".disabled = true;
                    "chinaso news".disabled = true;
                    "searchzee news".disabled = true;
                    "xprivo news".disabled = true;
                    "fireball news".disabled = true;

                    # --- Images: disabled (irrelevant to the LLM JSON API) ---
                    "duckduckgo images".disabled = true;
                    "google images".disabled = true;
                    "google cse images".disabled = true;
                    "bing images".disabled = true;
                    "brave.images".disabled = true;
                    "qwant images".disabled = true;
                    "mojeek images".disabled = true;
                    "startpage images".disabled = true;
                    "dogpile images".disabled = true;
                    "findborg images".disabled = true;
                    "1x".disabled = true;
                    "500px".disabled = true;
                    "artic".disabled = true;
                    "artstation".disabled = true;
                    "deviantart".disabled = true;
                    "flickr".disabled = true;
                    "flickr_api".disabled = true;
                    "imgur".disabled = true;
                    "material icons".disabled = true;
                    "openverse".disabled = true;
                    "pexels".disabled = true;
                    "photon".disabled = true;
                    "picjumbo".disabled = true;
                    "pinterest".disabled = true;
                    "stocksnap".disabled = true;
                    "unsplash".disabled = true;
                    "wallhaven".disabled = true;
                    "wikicommons.images".disabled = true;
                    "yacy images".disabled = true;

                    # --- Videos: disabled ---
                    "duckduckgo videos".disabled = true;
                    "google videos".disabled = true;
                    "bing videos".disabled = true;
                    "brave.videos".disabled = true;
                    "qwant videos".disabled = true;
                    "dogpile videos".disabled = true;
                    "findborg videos".disabled = true;
                    "dailymotion".disabled = true;
                    "google play movies".disabled = true;
                    "odysee".disabled = true;
                    "peertube".disabled = true;
                    "piped".disabled = true;
                    "rumble".disabled = true;
                    "sepiasearch videos".disabled = true;
                    "vimeo".disabled = true;
                    "youtube".disabled = true;
                    "youtube_api".disabled = true;  # needs an API key
                    "wikicommons.videos".disabled = true;
                    "yacy videos".disabled = true;

                    # --- Music / audio / misc media: disabled ---
                    "bandcamp".disabled = true;
                    "freesound".disabled = true;
                    "mixcloud".disabled = true;
                    "piped.music".disabled = true;
                    "radio browser".disabled = true;
                    "soundcloud".disabled = true;
                    "wikicommons.audio".disabled = true;
                    "wikicommons.files".disabled = true;
                    "wttr.in".disabled = true;

                    # --- Academic / science: disabled by default because they
                    #     are in the implicit "general" category, so they fire
                    #     on every query and dump papers for any term that
                    #     appears in a paper title. Re-enable individually if
                    #     you want research results. ---
                    "arxiv".disabled = true;
                    "astrophysics data system".disabled = true;
                    "core.ac.uk".disabled = true;
                    "europepmc".disabled = true;
                    "google scholar".disabled = true;
                    "openairedatasets".disabled = true;
                    "openairepublications".disabled = true;
                    "pdbe".disabled = true;
                    "pubmed".disabled = true;
                    "semantic scholar".disabled = true;
                    "springer nature".disabled = true;

                    # --- IT / programming: disabled (niche for a general LLM
                    #     search backend, and they match on single keywords) ---
                    "anaconda".disabled = true;
                    "arch linux wiki".disabled = true;
                    "azure".disabled = true;
                    "bitbucket".disabled = true;
                    "codeberg".disabled = true;
                    "docker hub".disabled = true;
                    "elasticsearch".disabled = true;
                    "fdroid".disabled = true;
                    "gentoo".disabled = true;
                    "github".disabled = true;
                    "github code".disabled = true;
                    "gitea.com".disabled = true;
                    "gitlab".disabled = true;
                    "hoogle".disabled = true;
                    "lib.rs".disabled = true;
                    "mankier".disabled = true;
                    "mdn".disabled = true;
                    "nixos wiki".disabled = true;
                    "pypi".disabled = true;
                    "rubygems".disabled = true;
                    "stackoverflow".disabled = true;
                    "askubuntu".disabled = true;
                    "superuser".disabled = true;
                    "sourcehut".disabled = true;
                    "pkg.go.dev".disabled = true;
                    "alpine linux packages".disabled = true;
                    "cachy os packages".disabled = true;
                    "apk mirror".disabled = true;
                    "apple app store".disabled = true;
                    "google play apps".disabled = true;
                    "free software directory".disabled = true;
                    "minecraft wiki".disabled = true;
                    "crossref".disabled = true;
                    "etymonline".disabled = true;
                    "wordnik".disabled = true;

                    # --- Wikimedia subprojects: disabled (they are in the
                    #     implicit "general" category, so they run on every
                    #     query and match single words like book titles) ---
                    "wikibooks".disabled = true;
                    "wikiquote".disabled = true;
                    "wikisource".disabled = true;
                    "wikispecies".disabled = true;
                    "wiktionary".disabled = true;
                    "wikiversity".disabled = true;
                    "wikivoyage".disabled = true;
                    "annas archive".disabled = true;

                    # --- Social / forums: disabled ---
                    "lemmy communities".disabled = true;
                    "lemmy users".disabled = true;
                    "lemmy posts".disabled = true;
                    "lemmy comments".disabled = true;
                    "mastodon users".disabled = true;
                    "mastodon hashtags".disabled = true;
                    "tootfinder".disabled = true;
                    "boardreader".disabled = true;
                    "wiby".disabled = true;
                    "9gag".disabled = true;
                    "giphy".disabled = true;
                    "gmx".disabled = true;

                    # --- Torrents / shopping / misc junk: disabled ---
                    "kickass".disabled = true;
                    "piratebay".disabled = true;
                    "1337x".disabled = true;
                    "solidtorrents".disabled = true;
                    "bt4g".disabled = true;
                    "Torznab EZTV".disabled = true;
                    "ebay".disabled = true;
                    "shopify stock".disabled = true;
                    "geizhals".disabled = true;
                    "genius".disabled = true;
                    "goodreads".disabled = true;
                    "readerfunded".disabled = true;
                    "ecosystems".disabled = true;
                    "chefkoch".disabled = true;
                    "openstreetmap".disabled = true;
                    "apple maps".disabled = true;
                    "currency".disabled = true;
                    "wolframalpha".disabled = true;
                    "wolframalpha_api".disabled = true;

                    # --- Translators / definitions: disabled ---
                    "libretranslate".disabled = true;
                    "lingva".disabled = true;
                    "deepl".disabled = true;
                    "mymemory translated".disabled = true;
                    "dictzone".disabled = true;

                    # --- Onions / darknet: disabled ---
                    "ahmia".disabled = true;
                    "torch".disabled = true;
                    });
                    # Upstream SearXNG ships the ahmia/torch engine definitions
                    # with a missing/invalid "engine" field, so they fail to
                    # load on every startup even when disabled. The filter
                    # above strips them from the generated list entirely; the
                    # explicit disabled entries here are just belt-and-suspenders.

                # Outgoing requests
                outgoing = {
                    request_timeout = 5.0;
                    max_request_timeout = 15.0;
                    pool_connections = 100;
                    pool_maxsize = 15;
                    enable_http2 = true;
                };

                # Hostname filtering. The general web engines (DuckDuckGo,
                # Brave, Bing) happily rank news-portal homepages first for
                # any query that contains "news" / "latest" / "today" -- this
                # instance is a search backend, not a news reader, so strip
                # those domains from the results entirely.
                #
                # NOTE: patterns are regexes matched against the result
                # URL's netloc (host only, no path) via re.search, so they
                # must not reference URL paths.
                #
                # `remove` drops results outright; `low_priority` keeps them
                # but sinks them below any genuinely relevant results (used
                # for domains that are occasionally useful, e.g. a specific
                # outlet's article page, but whose homepages/section pages
                # are noise).
                # NOTE: Nix single-quoted strings do not support backslash
                # escapes, so all patterns below are double-quoted; the
                # final YAML value contains single backslashes for the regex.
                hostnames = {
                    remove = [
                        # --- News portals: homepages & section pages ---
                        "(.*\\.)?foxnews\\.com$"
                        "(.*\\.)?cnn\\.com$"
                        "(.*\\.)?apnews\\.com$"
                        "(.*\\.)?abcnews\\.com$"
                        "(.*\\.)?abcnews\\.go\\.com$"
                        "(.*\\.)?abc\\.com$"
                        "news\\.google(\\.com)?$"
                        "news\\.msn(\\.com)?$"
                        "(.*\\.)?msn\\.com$"
                        "(.*\\.)?nbcnews\\.com$"
                        "(.*\\.)?cbsnews\\.com$"
                        "(.*\\.)?news\\.yahoo\\.com$"
                        "(.*\\.)?reuters\\.com$"
                        "(.*\\.)?bloomberg\\.com$"
                        "(.*\\.)?businessinsider\\.com$"
                        "(.*\\.)?nytimes\\.com$"
                        "(.*\\.)?washingtonpost\\.com$"
                        "(.*\\.)?wsj\\.com$"
                        "(.*\\.)?theguardian\\.com$"
                        "(.*\\.)?usatoday\\.com$"
                        "(.*\\.)?latimes\\.com$"
                        "(.*\\.)?chicagotribune\\.com$"
                        "(.*\\.)?time\\.com$"
                        "(.*\\.)?newsweek\\.com$"
                        "(.*\\.)?fortune\\.com$"
                        "(.*\\.)?forbes\\.com$"
                        "(.*\\.)?cnbc\\.com$"
                        "(.*\\.)?dailymail\\.co\\.uk$"
                        "(.*\\.)?dailymail\\.com$"
                        "(.*\\.)?mirror\\.co\\.uk$"
                        "(.*\\.)?telegraph\\.co\\.uk$"
                        "(.*\\.)?independent\\.co\\.uk$"
                        "(.*\\.)?thejournal\\.com$"
                        "(.*\\.)?pinterest\\.com$"
                        "(.*\\.)?reddit\\.com$"
                        "(.*\\.)?redd\\.it$"
                        "(.*\\.)?quora\\.com$"
                        "(.*\\.)?medium\\.com$"
                        "(.*\\.)?facebook\\.com$"
                        "(.*\\.)?twitter\\.com$"
                        "(.*\\.)?x\\.com$"
                        "(.*\\.)?instagram\\.com$"
                        "(.*\\.)?tiktok\\.com$"
                        "(.*\\.)?youtube\\.com$"
                        "(.*\\.)?youtu\\.be$"
                        "(.*\\.)?wikihow\\.com$"
                        "(.*\\.)?wikihow\\.org$"
                        # --- SEO/affiliate/shopping junk ---
                        "(.*\\.)?bestreviews\\.com$"
                        "(.*\\.)?consumerreports\\.org$"
                        "(.*\\.)?epicgames\\.com$"
                        "(.*\\.)?ebay\\.com$"
                        "(.*\\.)?amazon(\\.com)?"
                        "(.*\\.)?walmart\\.com$"
                        "(.*\\.)?target\\.com$"
                        "(.*\\.)?aliexpress\\.com$"
                        "(.*\\.)?etsy\\.com$"
                    ];
                    low_priority = [
                        # generic google.com result pages are weakly relevant
                        "(.*\\.)?google(\\.com|\\.co\\.uk|\\.ca|\\.de)$"
                        "(.*\\.)?arxiv\\.org$"
                    ];
                };

                # Enabled plugins: minimal. "Basic Calculator", "Hash plugin"
                # and "Tor check plugin" are useless for an LLM search
                # backend; "Unit converter" is redundant. The Hostnames
                # plugin is essential: it enforces the `hostnames` block
                # above (without it the config is silently ignored).
                enabled_plugins = [
                    "Tracker URL Remover"
                    "Open Access DOI rewrite"
                    "Hostnames plugin"
                ];
            };
        };
    };
}
