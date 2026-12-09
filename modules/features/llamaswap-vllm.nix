{ self, inputs, ... }:
{
  # llama-swap with a vLLM inference backend (replacing llama.cpp).
  #
  # Design (verified against the vllm 0.34 sources in the locked nixpkgs and
  # the checkpoint files on the HF hub):
  #
  #   * `pkgs.vllm` in nixpkgs is `toPythonApplication python313Packages.vllm`.
  #     Its CUDA build is `meta.broken`, but its ROCm build is not, so on the
  #     R9700 (gfx1201 / RDNA4) host — which sets `hardware.amdgpu.compute`
  #     and thus a ROCm `torch` — `pkgs.vllm` builds and runs on the GPU.
  #
  #   * Every model uses vLLM's usual recipe: serve a Hugging Face checkpoint
  #     directly (`vllm serve <org/model> --port ...`), the same way
  #     "Qwen4 Sparse" always was. No GGUFs, no out-of-tree quantization
  #     plugin. Checkpoints are pulled from the hub at serve time and cached
  #     by the HF hub client. The box has network + HF access. The `hfToken`
  #     option lets you supply a token should a checkpoint ever be gated.
  #
  #   * Checkpoint selection (see also modules/features/llamaswap.nix for the
  #     GGUF era this replaces):
  #
  #     - MeroMero Sparse: the BF16 base finetune
  #       (zerofata/G4-MeroMero-26B-A4B) with *online* `--quantization fp8`
  #       (BF16 on disk, ~8-bit in VRAM). The community quantized exports of
  #       this finetune are MLX-internal packing (beezu/*-mlx-*) or NVFP4
  #       (Deaquay), neither of which vLLM on ROCm can load; online FP8 is
  #       the sanctioned fallback for the roleplay models.
  #
  #     - GlisteningGem Dense: the author's own v2.2 finetune
  #       (sophosympatheia/Glistening-Gem-31B-v2.2, upgraded from v2.1) with
  #       *online* `--quantization mxfp4` (BF16 on disk, ~4-bit in VRAM);
  #       no standard-layout pre-quantized export of v2.2 exists, and weight
  #       -only int4 (W4A16) has no RDNA tensor-core path, so MXFP4 — the
  #       format AMD's AITER kernels target — is the 4-bit of choice.
  #
  #     - Gemma4 Sparse / Gemma4 Dense: the *QAT* checkpoints quantized to
  #       their intended 4-bit target as compressed-tensors W4A16 exports
  #       (pre-quantized on disk, ~4-bit, small download):
  #       NeoChen1024/gemma-4-26B-A4B-it-qat-W4A16 and
  #       google/gemma-4-31B-it-qat-w4a16-ct.
  #
  #     - Qwen3.8 Dense: the BF16 finetune (unsloth/Qwen3.8-27B) with *online*
  #       `--quantization mxfp4` (~4-bit in VRAM); served text-only by
  #       explicit choice. (The unsloth FP8 export of this model ships
  #       per-layer shards with no safetensors index, which vLLM cannot load.)
  #
  #     - Qwen4 Sparse: vLLM's *native* Qwen4 support (Gated DeltaNet + QSA
  #       + N-gram/PLE embeddings + MTP), served from the base HF checkpoint
  #       with the official AMD `--quantization mxfp4` recipe, which is
  #       ~4-bit for the routed experts (matching the ~4-bit target). The
  #       41 GB BF16 PLE (engram) table is pinned to host RAM by default
  #       (`engram_config.cpu_offload`); lookups stream row-by-row through
  #       UVA, prefetched on a side stream and hidden behind the compute of
  #       the preceding layer. True disk-offload of the table
  #       (`--engram-config '{"disk_offload": true}') is CUDA-only in
  #       vllm 0.34, so this host needs ~41 GB of free system RAM while
  #       the model is served.
  #
  #   * Vision is preserved wherever the checkpoint is multimodal by *not*
  #     passing `--language-model-only` (MeroMero, GlisteningGem, both
  #     Gemma4 QAT repos, and Qwen4 all carry their vision towers).
  #     "Qwen3.8 Dense" is the deliberate text-only exception.
  flake.nixosModules.llamaswapVllm = { config, pkgs, lib, ... }:
    let
      # A python env providing the `vllm` CLI, resolved through
      # `pkgs.python3Packages` so nixpkgs overrides (e.g. a ROCm torch
      # override) are honored.
      py = pkgs.python3;
      vllmEnv = py.withPackages (ps: [ ps.vllm ]);
      vllm = lib.getExe' vllmEnv "vllm";
    in
    {
      options.services.llama-swap.hfToken = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Optional Hugging Face token for pulling gated checkpoints at serve time.";
      };

      # `config.` reads only happen inside `lib.mkIf` / `lib.optionalAttrs`
      # below, so this module applies cleanly even when llama-swap is
      # disabled (and the vllm python env is never forced in that case).
      services.llama-swap = lib.mkIf config.services.llama-swap.enable (
        {
          openFirewall = true;
          listenAddress = "0.0.0.0";
          port = 5001;
          settings = {
            # vLLM models load slowly (weights download + graph capture);
            # give llama-swap a generous startup window.
            healthCheckTimeout = 600;
            globalTTL = 900;
            models = {
              # ============================ Roleplaying ======================
              "MeroMero Sparse" = {
                cmd = "${vllm} serve zerofata/G4-MeroMero-26B-A4B --port $\{PORT\} --quantization fp8 --served-model-name MeroMeroSparse";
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
                cmd = "${vllm} serve sophosympatheia/Glistening-Gem-31B-v2.2 --port $\{PORT\} --quantization mxfp4 --served-model-name GlisteningGemDense";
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
                cmd = "${vllm} serve NeoChen1024/gemma-4-26B-A4B-it-qat-W4A16 --port $\{PORT\} --served-model-name Gemma4Sparse";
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
                cmd = "${vllm} serve google/gemma-4-31B-it-qat-w4a16-ct --port $\{PORT\} --served-model-name Gemma4Dense";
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
                cmd = "${vllm} serve unsloth/Qwen3.8-27B --port $\{PORT\} --quantization mxfp4 --language-model-only --enable-auto-tool-choice --tool-call-parser qwen3 --reasoning-parser qwen3 --served-model-name Qwen38Dense";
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
              # Qwen4: native vLLM Qwen4 support (N-gram/PLE + MTP), served
              # from the base checkpoint with the official AMD MXFP4 recipe
              # (~4-bit routed experts).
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
        # Allow pulling gated checkpoints at serve time.
        environment = lib.optionalAttrs (config.services.llama-swap.hfToken != null) {
          HUGGING_FACE_HUB_TOKEN = config.services.llama-swap.hfToken;
        };
        serviceConfig = {
          DynamicUser = lib.mkForce false;
          LimitMEMLOCK = "infinity";
          # vLLM / Triton JIT needs W+X mappings.
          MemoryDenyWriteExecute = lib.mkForce false;
          # GPU access for the ROCm runtime (/dev/kfd).
          SupplementaryGroups = [ "render" "video" ];
        };
      };
    };
}
