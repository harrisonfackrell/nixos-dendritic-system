{ self, inputs, ... }:
{
  flake.nixosModules.llamaswap = { config, pkgs, lib, ... }:
    {
      services.llama-swap = {
        enable = true;
        openFirewall = true;
        listenAddress = "0.0.0.0";
        port = 5001;
        settings = let
          llama-server = lib.getExe' pkgs.llama-cpp-rocm "llama-server";
          # Radiance (radiance-ro 2.14.0, HIP/gfx1201 build; see
          # modules/features/radiance.nix). The package is built by the
          # flake's perSystem output, so it is looked up by name rather
          # than through pkgs.
          radiance = self.packages.${pkgs.system}.radiance;
          radianceExe = lib.getExe radiance;
          # Muse Glimmer 1.5 30B, IQ4R-V4 + DFlash2, pre-built
          # Radiance container (polecat19/Muse-Glimmer-1.5-30B-
          # IQ4R-V4-DFlash2-Radiance, revision pinned). Built
          # with rad-convert from Radiance 2.14.0, i.e. the
          # current engine in modules/features/radiance.nix:
          # the 2.13.0-format containers (the IQ5R QAD above it
          # in this file's history) are not readable by 2.14.0,
          # whose .rad format changed. Attention q/k/v/gate at
          # 4-bit trellis, attention output at 5-bit, FFN at
          # 4-bit with calibrated GPTQ; the model, DFlash2
          # drafter, tokenizer, chat template and vision tower
          # are all packed in. 23.5 GB on disk, 21.89 GiB of
          # weights. Pinned by LFS oid (sha256 a811aa4a...),
          # not by branch.
          muse-glimmer-radiance = pkgs.fetchurl {
            url = "https://huggingface.co/polecat19/Muse-Glimmer-1.5-30B-IQ4R-V4-DFlash2-Radiance/resolve/8f69c70eb475d7631da31dd900726d85eae85613/Muse-Glimmer-1.5-30B-IQ4R-V4-DFlash2.rad";
            sha256 = "sha256-qBGqSpVgJSCNPLK8Q+QqRukExelZXlzgw0VdtZ3ujm8=";
          };
          # Radiance takes a single YAML file with no ${PORT} of its
          # own: the port is baked into the file, so a wrapper
          # materialises it from the port llama-swap assigns this
          # model, then execs the engine. llama-swap substitutes
          # ${PORT} in cmd, proxy and checkEndpoint before exec.
          # @PORT@ is a plain placeholder here: the Nix string is
          # indented, so ${...} inside it would be interpolated at
          # evaluation time, before llama-swap ever sees it.
          # Single-user profile for the 10 GiB LXC on the R9700
          # (gfx1201, 32 GiB). Host RAM is the cheap VRAM here:
          # the embedding (2.50 GiB) and the vision tower (1.82
          # GiB) are pinned in host RAM and read over the link
          # in place, which buys ~4.3 GiB of VRAM for KV instead
          # of holding either on the card. Pinned host memory
          # totals ~7.8 GiB of the amdgpu cap of ~8.34 GiB
          # (RAM - RAM/64 - 1.5 GiB); host-headroom-mib 1024
          # keeps ~1 GiB unpinned for the OS and the .rad page
          # cache during load. gpu-headroom-mib is left at its
          # Radiance default (96 MiB).
          #
          # KV at i8 (6.60 GiB for one 1M-token sequence, vs
          # 13.00 GiB at bf16) is what makes one full 1M-token
          # sequence fit beside the 21.89 GiB of weights; a
          # second sequence would need 13.20 GiB of KV alone.
          # max-num-batched-tokens 8192 with
          # checkpoint-interval 8192: the chunk budget alone
          # would not lengthen a lone prefill (chunks split
          # at every interval boundary under periodic window
          # snapshots), so the interval is raised with it.
          # The arena is declared at max-num-batched-tokens
          # rows (~199 KiB/row before liveness packing), so
          # 8192 costs ~+0.5-0.8 GiB over 4096; the top of
          # the arena is lent back during decode, so the
          # cost is paid only during prefill. Prefix hits
          # resume every 8192 tokens instead of every 2048.
          # checkpoint-slots 64 (0.039 GiB each at i8) buys
          # prefix resume at 2048-token granularity; at this
          # slot size the pin-stall risk the GUIDE warns about
          # on linear-state models does not apply. The
          # prefix-cache host tier keeps evicted full-attention
          # blocks in host RAM for follow-up turns.
          #
          # Draft adaptation: the container's DFlash2 is a block
          # drafter, so draft-depth adaptive truncates the
          # verified draft count per row after the query pass
          # instead of shortening the block. draft-window stays
          # fixed (adaptive window + adaptive depth is refused);
          # draft-depth-load decides rounds per row under load
          # (>= 4 sequences; inert at max-num-seqs 1, kept for
          # if concurrency is raised).
          radianceMuseConfig = pkgs.writeText "muse-glimmer-radiance.yaml" ''
            server:
              host: "127.0.0.1"
              port: @PORT@
            memory:
              host-headroom-mib: 1024
            scheduler:
              load-timeout: 600s
            models:
              muse-glimmer-1.5:
                model: ${muse-glimmer-radiance}
                tp: 1
                max-num-seqs: 1
                max-model-len: 1048576
                max-num-batched-tokens: 8192
                checkpoint-interval: 8192
                kv-cache-dtype: i8
                embedding-placement: ram
                vision-tower-placement: vram
                checkpoint-slots: 64
                prefix-cache-mib: 1024
                draft-coupling: on
                draft-verify: traversal
                draft-window: fixed
                draft-depth: adaptive
                draft-depth-load: on
                draft-depth-load-from: 4
          '';
          # Roleplaying
          meromero-sparse = pkgs.fetchurl {
            url = "https://huggingface.co/zerofata/G4-MeroMero-26B-A4B-gguf/resolve/main/G4-MeroMero-26B-A4B-Q6_K.gguf";
            sha256 = "d507f52a54b21fd3b3a0579a7154be4a9ea77e4ee01b5f6eaaff287e863f48e9";
          };
          glistening-gem-dense = pkgs.fetchurl {
            url = "https://huggingface.co/mradermacher/Glistening-Gem-31B-v2.2-i1-GGUF/resolve/main/Glistening-Gem-31B-v2.2.i1-Q6_K.gguf";
            sha256 = "87e1cfc55d468d785eb77e2cfefcb03c6ab1e8013f06e3b5dd61eda87527da3d";
          };
          amuse-glummer-lora = pkgs.fetchurl {
            url = "https://huggingface.co/fosslora/Amuse-Glummer-30B-v1-LoRA/resolve/main/Amuse-Glummer-30B-v1-LoRA-F16.gguf";
            sha256 = "73b5c0e6e867b7d3d55530f84260b829d03518d2ab876dba0199cf3682286d46";
          };
          # General Productivity
          gemma4-sparse = pkgs.fetchurl {
            url = "https://huggingface.co/unsloth/gemma-4-26B-A4B-it-qat-GGUF/resolve/main/gemma-4-26B-A4B-it-qat-UD-Q4_K_XL.gguf";
            sha256 = "a7c5bc715f5ff8e99a3e8901ce7d2b42b402c669bf24f7c5250747633d0f5891";
          };
          gemma4-sparse-mmproj = pkgs.fetchurl {
            url = "https://huggingface.co/unsloth/gemma-4-26B-A4B-it-qat-GGUF/resolve/main/mmproj-F32.gguf";
            sha256 = "ef269e294502d6ee3722cbf129681b2586c2e6ceb79d0507963c92146e058cd4";
          };
          gemma4-sparse-mtp = pkgs.fetchurl {
            url = "https://huggingface.co/unsloth/gemma-4-26B-A4B-it-qat-GGUF/resolve/main/mtp-gemma-4-26B-A4B-it.gguf";
            sha256 = "7272d97595f0d4c74bd7b623492b7dbdaafd8b7c72f329a8270ba4eca68f768a";
          };
          gemma4-dense = pkgs.fetchurl {
            url = "https://huggingface.co/unsloth/gemma-4-31B-it-qat-GGUF/resolve/main/gemma-4-31B-it-qat-UD-Q4_K_XL.gguf";
            sha256 = "00b5a7c497f0c8934033088c10a7fa9a4c015e46ee6d89e9c6890650ba5d0e71";
          };
          gemma4-dense-mmproj = pkgs.fetchurl {
            url = "https://huggingface.co/unsloth/gemma-4-31B-it-qat-GGUF/resolve/main/mmproj-F32.gguf";
            sha256 = "7a890d25bbc0a2ce70c3723ad57092d4a5ad98bb2115ed80561f990003c6e88a";
          };
          gemma4-dense-mtp = pkgs.fetchurl {
            url = "https://huggingface.co/unsloth/gemma-4-31B-it-qat-GGUF/resolve/main/mtp-gemma-4-31B-it.gguf";
            sha256 = "3a5e99fd8d0b23afb1fccd1ee0c9ebd1f571d00399c2dae2292d217feeec0f6b";
          };
          # Programming
          qwen38-dense = pkgs.fetchurl {
            url = "https://huggingface.co/unsloth/Qwen3.8-27B-GGUF/resolve/main/Qwen3.8-27B-UD-Q5_K_XL.gguf";
            sha256 = "a9c4a1d9f7298dfb00c95dd83241530bc07b141ee01ec6962cd31b39d746837c";
          };
          qwen38-dense-mmproj = pkgs.fetchurl {
            url = "https://huggingface.co/unsloth/Qwen3.8-27B-GGUF/resolve/main/mmproj-BF16.gguf";
            sha256 = "83ee4f4f205fa514161778c41df1ea14144faa0f713510893b63c2395f5c2d53";
          };
          qwen4-sparse = pkgs.fetchurl {
            url = "https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/main/UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf";
            sha256 = "c70ce391c1a6bb464837e52c5c5648292cb48b7ab38fb01b2238ed0676b97cb8";
          };
          qwen4-sparse-engram = pkgs.fetchurl {
            url = "https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/main/engram/Qwen4-35B-A3B-engram-BF16.gguf_file";
            sha256 = "a58ad32bc6398722fb79ea3a67f3cce6ac43888cec3842aefd0e10d52016a68f";
          };
          qwen4-sparse-mmproj = pkgs.fetchurl {
            url = "https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/main/mmproj-BF16.gguf";
            sha256 = "db3ccef727493272bd338ca87a3e186caaf5fe442118de1c561f7e07ac15a70e";
          };
          muse-glimmer-dense = pkgs.fetchurl {
            url = "https://huggingface.co/unsloth/Muse-Glimmer-1.5-30B-GGUF/resolve/main/Muse-Glimmer-1.5-30B-UD-Q4_K_XL.gguf";
            sha256 = "638bff03d01a73b9a6efb869f8044e629f42664e947d1fc41956cdc192d584fa";
          };
          muse-glimmer-dense-draft = pkgs.fetchurl {
            url = "https://huggingface.co/unsloth/Muse-Glimmer-1.5-30B-GGUF/resolve/main/dflash-Muse-Glimmer-1.5-30B-Q4_K_M.gguf";
            sha256 = "06617fd223cfaaa9ced6eb06d926a63e28b91f3ddfe9601de39933203f0e4be9";
          };
          muse-glimmer-dense-mmproj = pkgs.fetchurl {
            url = "https://huggingface.co/unsloth/Muse-Glimmer-1.5-30B-GGUF/resolve/main/mmproj-Muse-Glimmer-1.5-30B-Q4_K_M.gguf";
            sha256 = "117d56155de6e58119cc05d29ec1a7a9870c27430ec519648c3323bd3179a629";
          };
        in {
          healthCheckTimeout = 60;
          globalTTL = 900;
          models = {
            # Roleplaying
            "MeroMero Sparse" = {
              cmd = "${llama-server} --no-ui -ub 4096 -np 1 -ctxcp 16 -cram 4096 --fit-target 0 --port $\{PORT\} --jinja -m ${meromero-sparse} --mmproj ${gemma4-sparse-mmproj}";
              filters = {
                setParams = {
                  temperature = 0.9;
                  min_p = 0.05;
                  chat_template_kwargs = {
                    enable_thinking = false;
                  };
                };
                setParamsByID = {
                  "$\{MODEL_ID\} (Thinking)" = {
                    chat_template_kwargs = {
                      enable_thinking = true;
                    };
                  };
                  "$\{MODEL_ID\} (Instruct)" = {
                    chat_template_kwargs = {
                      enable_thinking = false;
                    };
                  };
                };
              };
            };
            "GlisteningGem Dense" = {
              cmd = "${llama-server} -lm none --no-ui -ub 4096 -np 1 -ctxcp 4 -cram 8192 -ctv q8_0 -ctk q8_0 --fit-target 0 --port $\{PORT\} --jinja -m ${glistening-gem-dense} --mmproj ${gemma4-dense-mmproj}";
              filters = {
                setParams = {
                  temperature = 0.8;
                  min_p = 0.1;
                  adaptive_target = 0.6;
                  adaptive_decay = 0.75;
                  dry_multiplier = 0.8;
                  dry_base = 1.8;
                  dry_allowed_length = 6;
                  # adaptive-p is not in the default chain; must be listed explicitly to activate it
                  samplers = [ "penalties" "dry" "top_n_sigma" "top_k" "typ_p" "top_p" "min_p" "xtc" "temperature" "adaptive_p" ];
                  chat_template_kwargs = {
                    enable_thinking = false;
                  };
                };
                setParamsByID = {
                  "$\{MODEL_ID\} (Thinking)" = {
                    chat_template_kwargs = {
                      enable_thinking = true;
                    };
                  };
                  "$\{MODEL_ID\} (Instruct)" = {
                    chat_template_kwargs = {
                      enable_thinking = false;
                    };
                  };
                };
              };
            };
            "AmuseGlummer Dense" = {
              cmd = "${llama-server} -lm none --no-ui -np 1 -ctxcp 16 -cram 4096 --fit-target 0 --port $\{PORT\} --jinja -m ${muse-glimmer-dense} --lora ${amuse-glummer-lora} --spec-type draft-dflash -md ${muse-glimmer-dense-draft} --spec-draft-n-max 15 --spec-draft-p-min 0.1";
              filters = {
                setParams = {
                  temperature = 1.0;
                  top_p = 0.95;
                  top_k = 64;
                  chat_template_kwargs = {
                    reasoning_effort = "low";
                  };
                };
              };
            };
            # General Productivity
            "Gemma4 Sparse" = {
              cmd = "${llama-server} --no-ui -np 1 -ctxcp 16 -cram 4096 --fit-target 0 --port $\{PORT\} --jinja -m ${gemma4-sparse} --mmproj ${gemma4-sparse-mmproj} --spec-type draft-mtp -md ${gemma4-sparse-mtp}";
              filters = {
                setParams = {
                  temperature = 1.0;
                  top_p = 0.95;
                  top_k = 64;
                  chat_template_kwargs = {
                    enable_thinking = false;
                  };
                };
                setParamsByID = {
                  "$\{MODEL_ID\} (Thinking)" = {
                    chat_template_kwargs = {
                      enable_thinking = true;
                    };
                  };
                  "$\{MODEL_ID\} (Instruct)" = {
                    chat_template_kwargs = {
                      enable_thinking = false;
                    };
                  };
                };
              };
            };
            "Gemma4 Dense" = {
              cmd = "${llama-server} -lm none --no-ui -np 1 -ctxcp 16 -cram 4096 --fit-target 0 --port $\{PORT\} --jinja -m ${gemma4-dense} --mmproj ${gemma4-dense-mmproj} --spec-type draft-mtp -md ${gemma4-dense-mtp}";
              filters = {
                setParams = {
                  temperature = 1.0;
                  top_p = 0.95;
                  top_k = 64;
                  chat_template_kwargs = {
                    enable_thinking = true;
                  };
                };
                setParamsByID = {
                  "$\{MODEL_ID\} (Thinking)" = {
                    chat_template_kwargs = {
                      enable_thinking = true;
                    };
                  };
                  "$\{MODEL_ID\} (Instruct)" = {
                    chat_template_kwargs = {
                      enable_thinking = false;
                    };
                  };
                };
              };
            };
            # Programming
            "Qwen3.8 Dense" = {
              cmd = "${llama-server} -lm none --no-ui -np 1 -ctxcp 16 -cram 4096 -ctv q8_0 --fit-target 0 --port $\{PORT\} --jinja -m ${qwen38-dense} --mmproj ${qwen38-dense-mmproj} --spec-type draft-mtp --spec-draft-n-max 4 --spec-draft-p-min 0.8 --reasoning-preserve";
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
                    chat_template_kwargs = {
                      enable_thinking = false;
                    };
                  };
                };
              };
            };
            # Radiance backend for Muse Glimmer 1.5, IQ4R-V4 +
            # DFlash2 (the 2.14.0-format container from
            # polecat19/Muse-Glimmer-1.5-30B-IQ4R-V4-DFlash2-
            # Radiance).
            # Radiance takes a single YAML file, so a wrapper
            # materialises it from the ${PORT} llama-swap
            # assigned this model, then execs the engine. The
            # filters mirror the llama.cpp
            # "MuseGlimmer1.5 Dense" profile verbatim: the
            # container carries the same chat template and the
            # same sampler fields, so the two profiles are
            # interchangeable from the client's point of view.
            # Health checks go through the proxy to the fixed
            # port.
            "muse-glimmer-1.5" = {
              cmd = ''
                ${pkgs.bash}/bin/bash -c '
                  tmp=$(mktemp -d)
                  # llama-swap expands ${"\${PORT}"} in cmd before
                  # exec, so this is the model's assigned port,
                  # not a shell var.
                  sed "s/@PORT@/${"\${PORT}"}/" ${radianceMuseConfig} > "$tmp/radiance.yaml"
                  # The vision tower is pinned in host RAM
                  # (vision-tower-placement: ram), so there is
                  # no disk hold to tune here.
                  exec ${radianceExe} --config "$tmp/radiance.yaml"
                '
              '';
              proxy = "http://127.0.0.1:\${PORT}";
              checkEndpoint = "/health";
              filters = {
                setParams = {
                  temperature = 1.0;
                  top_p = 0.95;
                  top_k = 64;
                  chat_template_kwargs = {
                    enable_thinking = true;
                    reasoning_effort = "xhigh";
                  };
                };
                setParamsByID = {
                  "$\{MODEL_ID\} (Thinking)" = {
                    chat_template_kwargs = {
                      reasoning_effort = "xhigh";
                      enable_thinking = true;
                    };
                  };
                  "$\{MODEL_ID\} (Instruct)" = {
                    chat_template_kwargs = {
                      reasoning_effort = "low";
                      enable_thinking = false;
                    };
                  };
                };
              };
            };
            "Qwen4 Sparse" = {
              cmd = "${llama-server} --no-ui -ub 4096 -np 1 -ctxcp 16 -cram 4096 --fit-target 0 --port $\{PORT\} --jinja -m ${qwen4-sparse} --ple ${qwen4-sparse-engram} --mmproj ${qwen4-sparse-mmproj} --no-mmproj-offload";
              filters = {
                setParams = {
                  temperature = 0.7;
                  top_p = 0.80;
                  top_k = 20;
                  min_p = 0.0;
                  presence_penalty = 1.5;
                  repetition_penalty = 1.0;
                  chat_template_kwargs = {
                    enable_thinking = false;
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
                    };
                  };
                  "$\{MODEL_ID\} (Instruct)" = {
                    temperature = 0.7;
                    top_p = 0.80;
                    top_k = 20;
                    min_p = 0.0;
                    presence_penalty = 1.5;
                    repetition_penalty = 1.0;
                    chat_template_kwargs = {
                      enable_thinking = false;
                    };
                  };
                };
              };
            };
            "MuseGlimmer1.5 Dense" = {
              cmd = "${llama-server} -lm none --no-ui -np 1 -ctxcp 16 -cram 4096 --fit-target 0 --port $\{PORT\} --jinja -m ${muse-glimmer-dense} --spec-type draft-dflash -md ${muse-glimmer-dense-draft} --spec-draft-n-max 15 --spec-draft-p-min 0.1";
              filters = {
                setParams = {
                  temperature = 1.0;
                  top_p = 0.95;
                  top_k = 64;
                  chat_template_kwargs = {
                    enable_thinking = true;
                    reasoning_effort = "xhigh";
                  };
                };
                setParamsByID = {
                  "$\{MODEL_ID\} (Thinking)" = {
                    chat_template_kwargs = {
                      reasoning_effort = "xhigh";
                      enable_thinking = true;
                    };
                  };
                  "$\{MODEL_ID\} (Instruct)" = {
                    chat_template_kwargs = {
                      reasoning_effort = "low";
                      enable_thinking = false;
                    };
                  };
                };
              };
            };
          };
          hooks.on_startup.preload = [ "" ];
        };
      };
      systemd.services.llama-swap = {
        serviceConfig = {
          DynamicUser = lib.mkForce false;
          LimitMEMLOCK = "infinity";
        };
      };
    };
}
