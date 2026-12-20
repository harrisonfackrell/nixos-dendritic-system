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
          # nixpkgs pins llama-cpp 1.1.0 (b12774, Nov 26). Two model families
          # in this set require newer upstream:
          #   * Qwen4 support (#33626), merged Dec 3 (b12977 / v1.1.1)
          #   * Muse Glimmer 1.5: #35153 (1.5 vision + video) and #35154 (SWA
          #     kv-cache flags) merged Dec 18, plus Dec 19 follow-ups #35170
          #     (video frame sampling), #35191 (honour disabled thinking), and
          #     #35195 (BF16 accumulation in the glimmer graph)
          # This tracks b13525 (1.2.0-dev) and can be dropped once the
          # nixos-unstable pin includes both.
          #
          # b13525's Vulkan backend builds a *nested* shaderc via CMake
          # FetchContent, downloading four source tarballs from
          # codeload.github.com at build time (pinned in
          # ggml/src/ggml-vulkan/cmake/shaderc/sources.json). Inside the Nix
          # build those file(DOWNLOAD)s fail TLS verification (curl can't
          # locate a CA bundle), so instead we vendor the exact pinned
          # revisions through Nix's fetcher and point the build at the
          # assembled tree with GGML_VULKAN_SHADERC_SOURCE_DIR — the
          # upstream-provided offline mode ("a local Shaderc checkout with
          # its third_party dependencies"). This also makes the build fully
          # hermetic: no network access during `nix build`.
          shaderc-src = builtins.fetchurl {
            url = "https://codeload.github.com/google/shaderc/tar.gz/b64fd42c4a2a9d501c47aca5d3571f7673a5e9cc";
            sha256 = "b0f73c2f50df5f24e78fae6d04f1e95131c65ea3ea13fd8998a317a5d632a51f";
          };
          glslang-src = builtins.fetchurl {
            url = "https://codeload.github.com/KhronosGroup/glslang/tar.gz/e1b562a8bed273a02f30b59b66a5d499793cede5";
            sha256 = "907174a24713c6202c146f164bf81783f1fbc79c8cb821a30f18f159eb980312";
          };
          spirv-tools-src = builtins.fetchurl {
            url = "https://codeload.github.com/KhronosGroup/SPIRV-Tools/tar.gz/ef96ed763b43b59b33b31b362f09a02b729fa1c9";
            sha256 = "82c62146083fd558735a3171cf97cfc47903ca7d368482e87f94bd44883c0f00";
          };
          spirv-headers-src = builtins.fetchurl {
            url = "https://codeload.github.com/KhronosGroup/SPIRV-Headers/tar.gz/04fd3caa1e8267e4d95c806cad901181728e1006";
            sha256 = "392f4801409aad9c4f1b77745f179952fd6264e4c8bd0fc1bc45dfa6807bf6d0";
          };
          # Reassemble the four fetchurls into the "shaderc checkout with
          # third_party deps" layout the nested build expects (the codeload
          # tarballs unpack to per-revision top-level dirs, which are renamed
          # to the names the CMake checks for).
          llama-shaderc-sources = pkgs.stdenvNoCC.mkDerivation {
            pname = "llama-cpp-vulkan-shaderc-sources";
            version = "b64fd42";
            nativeBuildInputs = [ pkgs.gnutar pkgs.gzip shaderc-src glslang-src spirv-tools-src spirv-headers-src ];
            dontConfigure = true;
            dontBuild = true;
            installPhase = ''
              mkdir -p $out/shaderc/third_party
              tar xzf ${shaderc-src}
              mv shaderc-* $out/shaderc
              tar xzf ${glslang-src}
              mv glslang-* $out/shaderc/third_party/glslang
              tar xzf ${spirv-tools-src}
              mv SPIRV-Tools-* $out/shaderc/third_party/spirv-tools
              tar xzf ${spirv-headers-src}
              mv SPIRV-Headers-* $out/shaderc/third_party/spirv-headers
            '';
          };
          llama-cpp = pkgs.llama-cpp-vulkan.overrideAttrs (final: prev: {
            version = "1.2.0";
            # fetchFromGitHub is unavailable here: the `lib` of a NixOS module
            # set is the non-local-support lib without fetchers. fetchFromGitHub
            # only wraps this exact tarball URL, so builtins.fetchurl is
            # equivalent and the hash is unchanged.
            src = builtins.fetchurl {
              url = "https://github.com/ggml-org/llama.cpp/archive/refs/tags/b13525.tar.gz";
              sha256 = "sha256-SNfAFeEUcbJD3wbpvWew1uRviaLUfnjEsdJw9aqGbIg=";
            };
            npmDepsHash = "sha256-DTRhawes52okfj8z8F5fhrU7KeAOUoxyAcb1xaaRyiw=";
            # buildNumber/buildCommit are let-bound (not arguments) in the
            # nixpkgs package, so patch them out of the inherited strings.
            # They are purely informational: llama-server --version, /props, UI.
            preConfigure = builtins.replaceStrings
              [ "LLAMA_BUILD_NUMBER=12774" ]
              [ "LLAMA_BUILD_NUMBER=13525" ]
              prev.preConfigure;
            # Vendor the nested shaderc sources (see above) and make them
            # readable from the build sandbox.
            nativeBuildInputs = prev.nativeBuildInputs ++ [ llama-shaderc-sources ];
            cmakeFlags = lib.map (flag:
              builtins.replaceStrings
              [ "-DLLAMA_BUILD_NUMBER=12774" "-DLLAMA_BUILD_COMMIT=1715275" ]
              [ "-DLLAMA_BUILD_NUMBER=13525" "-DLLAMA_BUILD_COMMIT=a902b6a" ]
              flag)
              prev.cmakeFlags
            ++ [ "-DGGML_VULKAN_SHADERC_SOURCE_DIR=${llama-shaderc-sources}/shaderc" ];
          });
          llama-server = lib.getExe' llama-cpp "llama-server";
          # Roleplaying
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
            "MeroMero Heretic" = {
              cmd = "${llama-server} --no-ui -ub 4096 -np 1 -ctxcp 16 -cram 4096 --fit-target 0 --port $\{PORT\} --jinja -m ${meromero-heretic} --mmproj ${gemma4-sparse-mmproj}";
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
              cmd = "${llama-server} --no-ui -ub 4096 -np 1 -ctxcp 4 -cram 8192 -ctv q8_0 -ctk q8_0 --fit-target 0 --port $\{PORT\} --jinja -m ${glistening-gem-dense} --mmproj ${gemma4-dense-mmproj}";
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
              cmd = "${llama-server} --no-ui -np 1 -ctxcp 16 -cram 4096 --fit-target 0 --port $\{PORT\} --jinja -m ${gemma4-dense} --mmproj ${gemma4-dense-mmproj} --spec-type draft-mtp -md ${gemma4-dense-mtp}";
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
              cmd = "${llama-server} --no-ui -np 1 -ctxcp 16 -cram 4096 -ctv q8_0 --fit-target 0 --port $\{PORT\} --jinja -m ${qwen38-dense} --mmproj ${qwen38-dense-mmproj} --spec-type draft-mtp --spec-draft-n-max 4 --spec-draft-p-min 0.8 --reasoning-preserve";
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
            # General Productivity
            "Muse Glimmer Dense" = {
              cmd = "${llama-server} --no-ui -np 1 -ctxcp 16 -cram 4096 --fit-target 0 --port $\{PORT\} --jinja -m ${muse-glimmer-dense} --mmproj ${muse-glimmer-dense-mmproj} --spec-type draft-dflash -md ${muse-glimmer-dense-draft} --spec-draft-n-max 15";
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
