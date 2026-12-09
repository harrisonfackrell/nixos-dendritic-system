{ self, inputs, ... }:
{
  # llama-swap with a vLLM inference backend (replacing llama.cpp).
  #
  # Design (verified against the vllm 0.34/0.35 sources, the
  # vllm-project/vllm-gguf-plugin v0.0.5 sources, and the locked nixpkgs):
  #
  #   * `pkgs.vllm` in nixpkgs is `toPythonApplication python313Packages.vllm`.
  #     Its CUDA build is `meta.broken`, but its ROCm build is not, so on the
  #     R9700 (gfx1201 / RDNA4) host — which sets `hardware.amdgpu.compute`
  #     and thus a ROCm `torch` — `pkgs.vllm` builds and runs on the GPU.
  #
  #   * vLLM removed its built-in GGUF support (vllm-project/vllm#39583); it is
  #     now the out-of-tree `vllm-gguf-plugin`, registered via the
  #     `vllm.general_plugins` entry point. So we build that plugin and put it
  #     in the *same* python env as vllm, then launch `vllm serve` from that
  #     env so the entry point is importable.
  #
  #   * The plugin compiles a C++/CUDA extension, so it is built against the
  #     exact `torch` (ROCm stdenv) that the vllm it plugs into links, mirroring
  #     how nixpkgs builds vllm's own ROCm extension.
  #
  #   * We reuse the exact GGUF weight files the llama.cpp module already
  #     fetched (identical URLs + sha256), so the already-cached store paths
  #     are reused.
  #
  #   * Config + tokenizer are pulled from each model's base HF repo at serve
  #     time via `--hf-config-path` (vllm's documented GGUF workflow). The box
  #     has network + HF access (the weights are already in the store). The
  #     `hfToken` option lets you supply a token for the gated base repos
  #     (MeroMero Heretic, Glistening-Gem, Gemma4).
  #
  #   * The Gemma4 / Qwen3.8 checkpoints are multimodal; we serve text-only with
  #     `--language-model-only` so the multimodal towers are not loaded.
  #
  #   * Qwen4-35B-A3B uses vLLM's *native* Qwen4 support (Gated DeltaNet + QSA
  #     + N-gram/PLE embeddings + MTP) instead of the GGUF path: its GGUF layout
  #     keeps the 20B N-gram table as a separate shard that the plugin's shard
  #     glob does not treat as a backbone continuation. Served from the base HF
  #     checkpoint with the official AMD `--quantization mxfp4` recipe, which is
  #     ~4-bit for the routed experts (matching the ~4-bit target).
  flake.nixosModules.llamaswapVllm = { config, pkgs, lib, ... }:
    let
      # Use the *same* python env that provides vllm's package set, resolved
      # through `pkgs.python3Packages` so nixpkgs overrides (e.g. a ROCm torch
      # override) are honored consistently for both vllm and this plugin.
      py = pkgs.python3;
      pypkgs = pkgs.python3Packages;
      torch = pypkgs.torch;
      rocm = pkgs.rocmPackages;

      # Place the fetched GGUF file(s) into a directory whose names match the
      # plugin's local-dir quant glob (`*<QUANT>.gguf`).
      ggufDir =
        { name
        , files
        }: pkgs.symlinkJoin {
          inherit name;
          paths = files;
          buildInputs = [ pkgs.coreutils ];
          postBuild = ''
            for f in ${lib.concatStringsSep " " files}; do
              cp -L "$f" "$out/";
            done
          '';
        };

      # ---------------------------------------------------------------------
      # Out-of-tree GGUF plugin for vLLM (vllm-project/vllm-gguf-plugin).
      #
      # Registers a `gguf` quantization method + GGUF model loader. Must be
      # importable from the vllm process. The ROCm-specific build inputs are
      # only added when `isROCm`, so this also builds (CPU-only) on non-ROCm
      # hosts, but is meant for the R9700 ROCm host.
      #
      # Takes `isROCm` as a *parameter* (not via `config.`) so the module's
      # top-level `let` does not read the module system `config` eagerly.
      # ---------------------------------------------------------------------
      vllmGgufPluginArgs = isROCm: {
        pname = "vllm-gguf-plugin";
        version = "0.0.5";
        pyproject = true;

        src = pkgs.fetchFromGitHub {
          owner = "vllm-project";
          repo = "vllm-gguf-plugin";
          tag = "v0.0.5";
          hash = "sha256-0sBcDdcgBkjkb6yE9gp2WnwMfbBFWMIeSkgm11z3t54=";
        };

        postPatch = ''
          # The pyproject pins setuptools to a narrow range; the interpreter's
          # own setuptools is sufficient for the CUDAExtension build.
          substituteInPlace pyproject.toml \
            --replace-fail "setuptools>=77.0.3,<81.0.0" "setuptools";
        '';

        build-system = [ pypkgs.setuptools ];

        # The extension build (setup.py) imports torch and compiles a
        # CUDAExtension; providing torch here makes it use the exact torch
        # (ROCm) vllm runs on. torch.stdenv (set above) supplies hipcc.
        nativeBuildInputs = lib.optionals isROCm [ torch ];

        # Python deps the plugin imports at runtime (already in vllm's env,
        # listed here for correctness / import check).
        dependencies = [ pypkgs.gguf pypkgs.huggingface-hub ];

        # ROCm compile environment, mirroring vllm's own ROCm build.
        buildInputs = lib.optionals isROCm [ rocm.clr ];
        env = lib.optionalAttrs isROCm {
          ROCM_PATH = "${rocm.clr}";
        };

        pythonImportsCheck = [ "vllm_gguf_plugin" ];

        meta = {
          description = "Out-of-tree GGUF quantization plugin for vLLM";
          homepage = "https://github.com/vllm-project/vllm-gguf-plugin";
          license = lib.licenses.asl20;
          platforms = [ "x86_64-linux" ];
        };
      };

      # ---------------------------------------------------------------------
      # Weight files: byte-identical to modules/features/llamaswap.nix so the
      # already-cached store paths are reused.
      # ---------------------------------------------------------------------
      meromero-sparse = pkgs.fetchurl {
        url = "https://huggingface.co/zerofata/G4-MeroMero-26B-A4B-gguf/resolve/main/G4-MeroMero-26B-A4B-Q6_K.gguf";
        sha256 = "d507f52a54b21fd3b3a0579a7154be4a9ea77e4ee01b5f6eaaff287e863f48e9";
      };
      meromero-heretic = pkgs.fetchurl {
        url = "https://huggingface.co/mradermacher/G4-MeroMero-26B-A4B-it-uncensored-heretic-i1-GGUF/resolve/main/G4-MeroMero-26B-A4B-it-uncensored-heretic.i1-Q6_K.gguf";
        sha256 = "8bdc9c0168dee138a42f373b341b5527e430635ac32aad91c66c63c620c23694";
      };
      glistening-gem-dense = pkgs.fetchurl {
        url = "https://huggingface.co/mradermacher/Glistening-Gem-31B-v2.1-i1-GGUF/resolve/main/Glistening-Gem-31B-v2.1.i1-Q6_K.gguf";
        sha256 = "a3b3c66e333021e387d52a62111deec2e617df6f7e9f3384b7ac7057abd83332";
      };
      gemma4-sparse = pkgs.fetchurl {
        url = "https://huggingface.co/unsloth/gemma-4-26B-A4B-it-qat-GGUF/resolve/main/gemma-4-26B-A4B-it-qat-UD-Q4_K_XL.gguf";
        sha256 = "a7c5bc715f5ff8e99a3e8901ce7d2b42b402c669bf24f7c5250747633d0f5891";
      };
      gemma4-dense = pkgs.fetchurl {
        url = "https://huggingface.co/unsloth/gemma-4-31B-it-qat-GGUF/resolve/main/gemma-4-31B-it-qat-UD-Q4_K_XL.gguf";
        sha256 = "00b5a7c497f0c8934033088c10a7fa9a4c015e46ee6d89e9c6890650ba5d0e71";
      };
      qwen38-dense = pkgs.fetchurl {
        url = "https://huggingface.co/unsloth/Qwen3.8-27B-GGUF/resolve/main/Qwen3.8-27B-UD-Q5_K_XL.gguf";
        sha256 = "a9c4a1d9f7298dfb00c95dd83241530bc07b141ee01ec6962cd31b39d746837c";
      };

      # GGUF model directories.
      meromero-sparse-dir = ggufDir { name = "meromero-sparse-gguf"; files = [ meromero-sparse ]; };
      meromero-heretic-dir = ggufDir { name = "meromero-heretic-gguf"; files = [ meromero-heretic ]; };
      glistening-gem-dense-dir = ggufDir { name = "glistening-gem-dense-gguf"; files = [ glistening-gem-dense ]; };
      gemma4-sparse-dir = ggufDir { name = "gemma4-sparse-gguf"; files = [ gemma4-sparse ]; };
      gemma4-dense-dir = ggufDir { name = "gemma4-dense-gguf"; files = [ gemma4-dense ]; };
      qwen38-dense-dir = ggufDir { name = "qwen38-dense-gguf"; files = [ qwen38-dense ]; };
    in
    {
      options.services.llama-swap.hfToken = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Optional Hugging Face token for pulling gated model configs/tokenizers at serve time.";
      };

      # All `config.` reads happen inside the module body (below), which is only
      # evaluated when the module is applied during a real NixOS build — not
      # when the flake merely lists it. `isROCm` is derived there and only
      # force-evaluated by the plugin derivation / cmd strings.
      services.llama-swap = lib.mkIf config.services.llama-swap.enable (
        let
          isROCm = config.hardware.amdgpu.enable && config.hardware.amdgpu.compute.enable;
          # Build the plugin against the exact torch/vllm package set in use.
          plugin = pypkgs.buildPythonPackage.override { stdenv = torch.stdenv; } (vllmGgufPluginArgs isROCm);
          # A python env containing both vllm and the GGUF plugin, so the
          # plugin's entry point is discoverable; expose the `vllm` CLI.
          vllmEnv = py.withPackages (ps: [ ps.vllm plugin ]);
          vllm = lib.getExe' vllmEnv "vllm";
        in
        {
          openFirewall = true;
          listenAddress = "0.0.0.0";
          port = 5001;
          settings = {
            # vLLM models load slowly (weights + plugin extension + graph
            # capture); give llama-swap a generous startup window.
            healthCheckTimeout = 600;
            globalTTL = 900;
            models = {
              # ============================ Roleplaying ======================
              "MeroMero Sparse" = {
                cmd = "${vllm} serve ${meromero-sparse-dir}:Q6_K --port $\{PORT\} --hf-config-path zerofata/G4-MeroMero-26B-A4B --language-model-only --served-model-name MeroMeroSparse";
                filters = {
                  setParams = {
                    temperature = 0.9;
                    min_p = 0.05;
                    chat_template_kwargs = { enable_thinking = false; };
                  };
                  setParamsByID = {
                    "$\{MODEL_ID\} (Thinking)" = { chat_template_kwargs = { enable_thinking = true; }; };
                    "$\{MODEL_ID\} (Instruct)" = { chat_template_kwargs = { enable_thinking = false; }; };
                  };
                };
              };
              "MeroMero Heretic" = {
                cmd = "${vllm} serve ${meromero-heretic-dir}:Q6_K --port $\{PORT\} --hf-config-path mradermacher/G4-MeroMero-26B-A4B-it-uncensored-heretic --language-model-only --served-model-name MeroMeroHeretic";
                filters = {
                  setParams = {
                    temperature = 0.9;
                    min_p = 0.05;
                    chat_template_kwargs = { enable_thinking = false; };
                  };
                  setParamsByID = {
                    "$\{MODEL_ID\} (Thinking)" = { chat_template_kwargs = { enable_thinking = true; }; };
                    "$\{MODEL_ID\} (Instruct)" = { chat_template_kwargs = { enable_thinking = false; }; };
                  };
                };
              };
              "GlisteningGem Dense" = {
                cmd = "${vllm} serve ${glistening-gem-dense-dir}:Q6_K --port $\{PORT\} --hf-config-path mradermacher/Glistening-Gem-31B-v2.1 --served-model-name GlisteningGemDense";
                filters = {
                  setParams = {
                    temperature = 0.8;
                    min_p = 0.1;
                    # llama.cpp-specific adaptive/dry sampler params; kept for
                    # parity but vLLM ignores unknown sampling params.
                    adaptive_target = 0.6;
                    adaptive_decay = 0.75;
                    dry_multiplier = 0.8;
                    dry_base = 1.8;
                    dry_allowed_length = 6;
                    chat_template_kwargs = { enable_thinking = false; };
                  };
                  setParamsByID = {
                    "$\{MODEL_ID\} (Thinking)" = { chat_template_kwargs = { enable_thinking = true; }; };
                    "$\{MODEL_ID\} (Instruct)" = { chat_template_kwargs = { enable_thinking = false; }; };
                  };
                };
              };
              # ======================= General Productivity ==================
              "Gemma4 Sparse" = {
                cmd = "${vllm} serve ${gemma4-sparse-dir}:UD-Q4_K_XL --port $\{PORT\} --hf-config-path unsloth/gemma-4-26B-A4B-it-qat --language-model-only --served-model-name Gemma4Sparse";
                filters = {
                  setParams = {
                    temperature = 1.0;
                    top_p = 0.95;
                    top_k = 64;
                    chat_template_kwargs = { enable_thinking = false; };
                  };
                  setParamsByID = {
                    "$\{MODEL_ID\} (Thinking)" = { chat_template_kwargs = { enable_thinking = true; }; };
                    "$\{MODEL_ID\} (Instruct)" = { chat_template_kwargs = { enable_thinking = false; }; };
                  };
                };
              };
              "Gemma4 Dense" = {
                cmd = "${vllm} serve ${gemma4-dense-dir}:UD-Q4_K_XL --port $\{PORT\} --hf-config-path unsloth/gemma-4-31B-it-qat --language-model-only --served-model-name Gemma4Dense";
                filters = {
                  setParams = {
                    temperature = 1.0;
                    top_p = 0.95;
                    top_k = 64;
                    chat_template_kwargs = { enable_thinking = true; };
                  };
                  setParamsByID = {
                    "$\{MODEL_ID\} (Thinking)" = { chat_template_kwargs = { enable_thinking = true; }; };
                    "$\{MODEL_ID\} (Instruct)" = { chat_template_kwargs = { enable_thinking = false; }; };
                  };
                };
              };
              # ============================ Programming ======================
              "Qwen3.8 Dense" = {
                cmd = "${vllm} serve ${qwen38-dense-dir}:UD-Q5_K_XL --port $\{PORT\} --hf-config-path unsloth/Qwen3.8-27B --language-model-only --served-model-name Qwen38Dense --enable-auto-tool-choice --tool-call-parser qwen3 --reasoning-parser qwen3";
                filters = {
                  setParams = {
                    temperature = 1.0;
                    top_p = 0.95;
                    top_k = 20;
                    min_p = 0.0;
                    presence_penalty = 0.0;
                    repetition_penalty = 1.0;
                    chat_template_kwargs = {
                      enable_thinking = true;
                      preserve_thinking = true;
                      reasoning_effort = "medium";
                    };
                  };
                  setParamsByID = {
                    "$\{MODEL_ID\} (Thinking)" = {
                      temperature = 1.0;
                      top_p = 0.95;
                      top_k = 20;
                      min_p = 0.0;
                      presence_penalty = 0.0;
                      repetition_penalty = 1.0;
                      chat_template_kwargs = {
                        enable_thinking = true;
                        preserve_thinking = true;
                        reasoning_effort = "medium";
                      };
                    };
                    "$\{MODEL_ID\} (Instruct)" = {
                      temperature = 0.7;
                      top_p = 0.80;
                      top_k = 20;
                      min_p = 0.0;
                      presence_penalty = 1.5;
                      repetition_penalty = 1.0;
                      chat_template_kwargs = { enable_thinking = false; };
                    };
                  };
                };
              };
              # Qwen4: native vLLM Qwen4 support (N-gram/PLE + MTP), served from
              # the base checkpoint with the official AMD MXFP4 recipe (~4-bit
              # routed experts).
              "Qwen4 Sparse" = {
                cmd = "${vllm} serve Qwen/Qwen4-35B-A3B --port $\{PORT\} --trust-remote-code --enable-prefix-caching --max-model-len auto --quantization mxfp4 --quantization-config '{\"linear\":{\"activation\":null,\"weight\":null}}' --enable-auto-tool-choice --tool-call-parser qwen4 --reasoning-parser qwen4 --speculative-config '{\"method\":\"mtp\",\"num_speculative_tokens\":3}' --served-model-name Qwen4Sparse";
                filters = {
                  setParams = {
                    temperature = 0.7;
                    top_p = 0.80;
                    top_k = 20;
                    min_p = 0.0;
                    presence_penalty = 1.5;
                    repetition_penalty = 1.0;
                    chat_template_kwargs = { enable_thinking = false; };
                  };
                  setParamsByID = {
                    "$\{MODEL_ID\} (Thinking)" = {
                      temperature = 1.0;
                      top_p = 0.95;
                      top_k = 20;
                      min_p = 0.0;
                      presence_penalty = 0.0;
                      repetition_penalty = 1.0;
                      chat_template_kwargs = { enable_thinking = true; };
                    };
                    "$\{MODEL_ID\} (Instruct)" = {
                      temperature = 0.7;
                      top_p = 0.80;
                      top_k = 20;
                      min_p = 0.0;
                      presence_penalty = 1.5;
                      repetition_penalty = 1.0;
                      chat_template_kwargs = { enable_thinking = false; };
                    };
                  };
                };
              };
            };
            hooks.on_startup.preload = [ "" ];
          };
        }
      );

      systemd.services.llama-swap = lib.mkIf config.services.llama-swap.enable {
        # Allow pulling gated base-repo configs/tokenizers at serve time.
        environment = lib.optionalAttrs (config.services.llama-swap.hfToken != null) {
          HUGGING_FACE_HUB_TOKEN = config.services.llama-swap.hfToken;
        };
        serviceConfig = {
          DynamicUser = lib.mkForce false;
          LimitMEMLOCK = "infinity";
          # vLLM / Triton JIT and the GGUF plugin extension need W+X mappings.
          MemoryDenyWriteExecute = lib.mkForce false;
          # GPU access for the ROCm runtime (/dev/kfd).
          SupplementaryGroups = [ "render" "video" ];
        };
      };
    };
}
