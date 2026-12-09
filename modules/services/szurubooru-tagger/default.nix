{ self, inputs, ... }:
{
    # NixOS module: automatic tagging for szurubooru using a local
    # vision-capable LLM.
    #
    # How it works:
    #   * szurubooru fires its built-in snapshot webhook (config `webhooks`)
    #     whenever a post is created; this service listens on localhost for
    #     that, finds the post's image in the local data dir, asks the
    #     vision LLM (served by llama-swap, OpenAI-compatible API) for tags,
    #     and merges them into the post via the szurubooru API.
    #   * The tag vocabulary for the prompt is fetched live from the site's
    #     tags API (most-used-first, capped at `vocabLimit`) and re-fetched
    #     at most every `vocabTtl` seconds, so new tags you start using are
    #     picked up automatically without a restart. It can be restricted to
    #     specific tag groups (`vocabGroups`) and may include each tag's
    #     description (`vocabDescriptions`, truncated by
    #     `vocabDescriptionLimit`).
    #   * `systemctl run szurubooru-tagger-backfill` tags the existing
    #     library the same way (one-shot service).
    #
    # Usage from a host configuration:
    #   imports = [ self.nixosModules.szurubooru-tagger ];
    #   services.szurubooru-tagger = {
    #       enable = true;
    #       base_url = "http://127.0.0.1:8000";       # szurubooru server
    #       llm_url = "http://geonosisfoundry:5001";  # llama-swap
    #       model = "GlisteningGem Dense";
    #       data_dir = config.services.szurubooru.server.settings.data_dir;
    #       prompt = '' ...prompt template... '';      # or:
    #       # promptFile = "/etc/nixos/szurubooru-tagger-prompt";
    #       tokenFile = "/etc/nixos/szurubooru-tagger-token";
    #   };
    #
    # The prompt template is shown to the LLM verbatim, so only reference
    # the contract here: it must contain the placeholders {{VOCABULARY}}
    # (existing tag names, one per line) and {{EXISTING_TAGS}} (comma-
    # separated tags already on the post), and must instruct the model to
    # reply with a single JSON object: {"tags": ["name", ...], "safety":
    # "safe"|"sketchy"|"unsafe"} -- tags are lowercase and space-separated
    # words, reusing vocabulary entries whenever they fit. Declare it inline
    # via `prompt` (recommended; ends up in the Nix store) or keep it outside
    # the repo via `promptFile` — set exactly one of the two.
    #
    # Secret (kept OUT of this repo, same convention as the szurubooru
    # server's own credentials; create before first `nixos-rebuild switch`
    # or the units will fail to start):
    #
    #   tokenFile -- one line: <username>:<user-token>, where user-token is
    #       a token of a dedicated szurubooru account (regular rank is
    #       enough; it only needs posts:edit:tags + tags:create). Create the
    #       account as an administrator (client user-management screen or
    #       `POST /api/users/` with name/password/rank) and the token via
    #       the UI (log in as that account -> account settings -> user
    #       tokens) or `POST /api/user-token/<name>/` as an admin.
    flake.nixosModules.szurubooru-tagger = { config, lib, pkgs, ... }:
    let
        cfg = config.services.szurubooru-tagger;
        # The tagger uses only the Python standard library for HTTP; Pillow
        # is the one extra (used to downscale images before base64-ing them
        # for the LLM — the tagger degrades gracefully without it).
        python = pkgs.python3.withPackages (ps: with ps; [ pillow ]);
        # The prompt is either declared inline (written to a store file) or
        # loaded from a file; either way the unit sees it as a credential.
        promptSource = if cfg.prompt != ""
            then pkgs.writeText "szurubooru-tagger-prompt" cfg.prompt
            else cfg.promptFile;
    in
    {
        options.services.szurubooru-tagger = {
            enable = lib.mkEnableOption "vision-LLM auto-tagging for szurubooru";

            base_url = lib.mkOption {
                type = lib.types.str;
                description = "Base URL of the szurubooru server (API) endpoint.";
                example = "http://127.0.0.1:8000";
            };

            llm_url = lib.mkOption {
                type = lib.types.str;
                description = "Base URL of the OpenAI-compatible LLM endpoint (llama-swap). The client POSTs to <llm_url>/v1/chat/completions.";
                example = "http://geonosisfoundry:5001";
            };

            model = lib.mkOption {
                type = lib.types.str;
                description = "Model id to request (the llama-swap public model tag).";
                example = "GlisteningGem Dense";
            };

            data_dir = lib.mkOption {
                type = lib.types.path;
                description = "Local szurubooru data directory; images are read from disk so no HTTP auth is needed for them.";
                default = "/var/lib/szurubooru/data";
            };

            prompt = lib.mkOption {
                type = lib.types.str;
                default = "";
                description = "The tagging prompt template itself (declarative; shown to the LLM verbatim). Must contain {{VOCABULARY}} and {{EXISTING_TAGS}} and instruct the model to reply with a single JSON object: {\"tags\": [...], \"safety\": \"safe\"|\"sketchy\"|\"unsafe\"}. Written to a store file for the unit's LoadCredential. Set exactly one of `prompt` or `promptFile`.";
            };

            promptFile = lib.mkOption {
                type = lib.types.nullOr lib.types.path;
                default = null;
                description = "File containing the tagging prompt template (kept outside the repo, e.g. managed by agenix/sops). Set exactly one of `prompt` or `promptFile`.";
                example = "/etc/nixos/szurubooru-tagger-prompt";
            };

            tokenFile = lib.mkOption {
                type = lib.types.path;
                description = "File with one line: <username>:<user-token> for the tagger's szurubooru account.";
                example = "/etc/nixos/szurubooru-tagger-token";
            };

            listenHost = lib.mkOption {
                type = lib.types.str;
                default = "127.0.0.1";
                description = "Bind address for the webhook listener. Keep it localhost: only the szurubooru server on this host needs to reach it.";
            };

            port = lib.mkOption {
                type = lib.types.port;
                default = 8917;
                description = "Port for the webhook listener (do NOT open in the firewall).";
            };

            user = lib.mkOption {
                type = lib.types.str;
                default = "szurubooru";
                description = "System user to run as. Defaults to the szurubooru service user (created by services.szurubooru) so the tagger can read the data dir.";
            };

            backfillDelay = lib.mkOption {
                type = lib.types.int;
                default = 5;
                description = "Seconds to sleep between posts during backfill, to be gentle on the single-slot LLM.";
            };

            maxTokens = lib.mkOption {
                type = lib.types.int;
                default = 8192;
                description = "Maximum completion tokens per LLM call. Keep this generous for reasoning models: their chain-of-thought counts against the same budget, so a small cap cuts them off mid-thought and the actual answer arrives empty.";
            };

            vocabLimit = lib.mkOption {
                type = lib.types.int;
                default = 1000;
                description = "Maximum number of tag names placed into the prompt's {{VOCABULARY}} (most-used first).";
            };

            vocabTtl = lib.mkOption {
                type = lib.types.int;
                default = 3600;
                description = "Seconds before the tag vocabulary is re-fetched from the tags API. Lower = newer tags reach the prompt sooner; the refetch is cheap (a few paginated GETs).";
            };

            vocabGroups = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ ];
                description = "Tag group names to restrict the vocabulary to (e.g. [ \"qualia\" ]). Empty = all groups. With multiple groups, one filtered query per group is run and the results merged.";
                example = [ "qualia" ];
            };

            vocabDescriptions = lib.mkOption {
                type = lib.types.bool;
                default = false;
                description = "Include each tag's most-used description (HTML-stripped) in {{VOCABULARY}}, formatted as 'name: description'. Entries without a description fall back to the bare name.";
            };

            vocabDescriptionLimit = lib.mkOption {
                type = lib.types.int;
                default = 0;
                description = "Maximum characters per description (0 = no limit). Longer descriptions are truncated with an ellipsis.";
                example = 200;
            };
        };

        config = lib.mkIf cfg.enable {
            assertions = [
                {
                    assertion =
                        ((cfg.prompt != "") && cfg.promptFile == null)
                        || (cfg.prompt == "" && cfg.promptFile != null);
                    message = "services.szurubooru-tagger: set exactly one of `prompt` (inline) and `promptFile` (external file).";
                }
            ];

            # Pillow is not strictly required (the tagger degrades to sending
            # original bytes) but resizing keeps LLM prompt sizes sane.
            systemd.services.szurubooru-tagger = {
                description = "Szurubooru vision-LLM auto-tagger (webhook)";
                wantedBy = [ "multi-user.target" ];
                after = [ "network-online.target" "szurubooru.service" ];
                wants = [ "network-online.target" ];
                # The webhook handler is threaded; Restart=always + the
                # handler's unconditional 200 means a failed LLM call never
                # wedges the service or the board.
                restartIfChanged = true;
                environment = {
                    TAGGER_BASE_URL = cfg.base_url;
                    TAGGER_LLM_URL = cfg.llm_url;
                    TAGGER_MODEL = cfg.model;
                    TAGGER_DATA_DIR = cfg.data_dir;
                    TAGGER_HOST = cfg.listenHost;
                    TAGGER_PORT = "${toString cfg.port}";
                    TAGGER_DELAY = "0";
                    TAGGER_LLM_TIMEOUT = "600";
                    TAGGER_MAX_TOKENS = "${toString cfg.maxTokens}";
                    TAGGER_VOCAB_LIMIT = "${toString cfg.vocabLimit}";
                    TAGGER_VOCAB_TTL = "${toString cfg.vocabTtl}";
                    TAGGER_VOCAB_GROUPS = lib.strings.concatStringsSep "," cfg.vocabGroups;
                    TAGGER_VOCAB_DESCRIPTIONS = lib.optionalString cfg.vocabDescriptions "1";
                    TAGGER_VOCAB_DESCRIPTION_LIMIT = "${toString cfg.vocabDescriptionLimit}";
                };
                serviceConfig = {
                    User = cfg.user;
                    # LoadCredential runs as PID 1 before privilege drop, so
                    # the files may be root 0600. NOTE: the service fails to
                    # start if either file is missing. `prompt` is a store
                    # path here when declared inline via the `prompt` option.
                    LoadCredential = [
                        "prompt:${promptSource}"
                        "token:${cfg.tokenFile}"
                    ];
                    StateDirectory = "szurubooru-tagger";
                };
                # ./tagger.py resolves relative to THIS module file and is
                # added to the Nix store as a path dependency.
                script = ''
                    exec ${python}/bin/python ${./tagger.py} serve
                '';
            };

            # One-shot backfill:
            #   systemctl start szurubooru-tagger-backfill
            #   journalctl -u szurubooru-tagger-backfill -f
            systemd.services."szurubooru-tagger-backfill" = {
                description = "Szurubooru vision-LLM auto-tagger (backfill, oneshot)";
                environment = {
                    TAGGER_BASE_URL = cfg.base_url;
                    TAGGER_LLM_URL = cfg.llm_url;
                    TAGGER_MODEL = cfg.model;
                    TAGGER_DATA_DIR = cfg.data_dir;
                    TAGGER_DELAY = "${toString cfg.backfillDelay}";
                    TAGGER_LLM_TIMEOUT = "600";
                    TAGGER_MAX_TOKENS = "${toString cfg.maxTokens}";
                    TAGGER_VOCAB_LIMIT = "${toString cfg.vocabLimit}";
                    TAGGER_VOCAB_TTL = "${toString cfg.vocabTtl}";
                    TAGGER_VOCAB_GROUPS = lib.strings.concatStringsSep "," cfg.vocabGroups;
                    TAGGER_VOCAB_DESCRIPTIONS = lib.optionalString cfg.vocabDescriptions "1";
                    TAGGER_VOCAB_DESCRIPTION_LIMIT = "${toString cfg.vocabDescriptionLimit}";
                };
                serviceConfig = {
                    Type = "oneshot";
                    User = cfg.user;
                    LoadCredential = [
                        "prompt:${promptSource}"
                        "token:${cfg.tokenFile}"
                    ];
                    StateDirectory = "szurubooru-tagger";
                };
                script = ''
                    exec ${python}/bin/python ${./tagger.py} backfill
                '';
            };
        };
    };
}
