{ self, inputs, ... }:
{
  # Radiance (https://git.stilldeadco.de/radiance/radiance-ro) -- an
  # inference server for AMD GPUs, intended as a llama.cpp replacement.
  # It is not in nixpkgs, so it is packaged here. The package builds the
  # HIP backend for RDNA4 (gfx1201, the R9700) and installs the engine
  # (`radiance`), the rad-* tools, and the kernel/architecture/quantiser
  # plugins under $out/share/radiance (the compiled-in $RADIANCE_HOME
  # default).
  #
  # The build is sandboxed, so no card can be enumerated: RAD_GPU_TARGETS
  # is named explicitly. ROCm is split across several nixpkgs store
  # paths, but Radiance's CMake expects one tree with include/, lib/ and
  # bin/hipcc under a single $ROCM_PATH; a symlink tree is assembled in
  # preConfigure for the build only.
  perSystem = { pkgs, lib, config, ... }:
    let
      # Only the GPU host builds this; other systems get a stub so
      # `nix build .#radiance` on e.g. aarch64 fails loudly rather
      # than producing a host-only build.
      gpuTargets = [ "gfx1201" ];
      rocm = pkgs.rocmPackages;
    in
    {
      packages.radiance = pkgs.stdenv.mkDerivation (finalAttrs: {
        pname = "radiance";
        version = "2.14.0";
        # Pinned by commit, not by tag: the archive is addressed by the
        # full SHA, so `version` above is only a display name.
        srcRev = "9de96b5faed138c869a36611e8f269d229454c4c";
        src = pkgs.fetchurl {
          url = "https://git.stilldeadco.de/radiance/radiance-ro/archive/${finalAttrs.srcRev}.tar.gz";
          sha256 = "156avbp7ndcs6ydaq5mhh77n9gzggpvkh7yiyd7mn9gbn7c0sf4f";
        };

        nativeBuildInputs = with pkgs; [
          cmake
          ninja
          pkg-config
          # ROCm clang (the HIP compiler) and the runtime headers.
          rocm.clr
          rocm.hip-common
          # libhsa-runtime64, needed by the AQL backend (find_library
          # hsa-runtime64) and by hipcc's comgr at runtime.
          rocm.aqlprofile
          # hipcc: needed for the shim tree, but must NOT win over it.
          # find_program() searches PATH before its $ROCM_PATH hint,
          # so preConfigure prepends the shim's bin/ to PATH; the
          # shim's hipcc is what CMake then finds, and the header
          # check (hipcc's parent/include) looks in the shim.
          rocm.hipcc
        ];

        buildInputs = with pkgs; [
          # Optional media decoding (RAD_WITH_FFMPEG=AUTO): without
          # these, image/video/audio parts are refused at serve time.
          ffmpeg
          # Optional, QUIET: crypto used by the server.
          openssl
        ];

        preConfigure = ''
          # Assemble a unified ROCm tree for Radiance's detection:
          #   find_program(hipcc)        -> $ROCM_PATH/bin
          #   <hipcc dir>/../include/hip/hip_runtime.h
          #   find_library(amdhip64, hsa-runtime64) HINTS $ROCM_PATH/lib
          # CMake's enable_language(HIP) then locates the ROCm clang
          # through the same path.
          export ROCM_PATH=$PWD/rocm-tree
          # Shim bin first on PATH: find_program(RAD_HIPCC) searches
          # PATH before the $ROCM_PATH hint, so this is what makes
          # CMake pick the shim's hipcc (whose parent has include/
          # and lib/) over the bare hipcc store path.
          export PATH="$ROCM_PATH/bin:$PATH"
          mkdir -p $ROCM_PATH/bin $ROCM_PATH/include $ROCM_PATH/lib
          ln -s ${rocm.hipcc}/bin/hipcc $ROCM_PATH/bin/hipcc
          ln -s ${rocm.hipcc}/bin/hipconfig $ROCM_PATH/bin/hipconfig
          ln -s ${rocm.hipcc}/bin/hipvars.pm $ROCM_PATH/bin/hipvars.pm
          ln -s ${rocm.clr}/bin/* $ROCM_PATH/bin/ 2>/dev/null || true
          ln -s ${rocm.clr}/include/* $ROCM_PATH/include/
          ln -s ${rocm.hip-common}/include/* $ROCM_PATH/include/ 2>/dev/null || true
          ln -s ${rocm.clr}/lib/* $ROCM_PATH/lib/ 2>/dev/null || true
          ln -s ${rocm.aqlprofile}/lib/* $ROCM_PATH/lib/ 2>/dev/null || true
        '';

        cmakeFlags = [
          (lib.cmakeBool "RAD_BUILD_TESTS" false)
          (lib.cmakeFeature "RAD_WITH_FFMPEG" "ON")
          # RAD_HIP_RPATH must be OFF: its default embeds the
          # build-time ROCm directory in an RPATH, which install
          # rewrites to nothing and which would pin the package to
          # a build-time store path. The runtime libraries resolve
          # through the normal Nix loader path instead.
          (lib.cmakeFeature "RAD_HIP_RPATH" "OFF")
          (lib.cmakeFeature "RAD_GPU_TARGETS" (lib.concatStringsSep ";" gpuTargets))
          # ROCm 7.2 / LLVM 22 device code is repeatable; the
          # VOPD-pairing flag only matters for LLVM 24.
          (lib.cmakeFeature "RAD_HIP_VOPD_REPEATABLE" "ON")
          (lib.cmakeFeature "CMAKE_HIP_COMPILER" "${rocm.clr.hipClangPath}/clang++")
          (lib.cmakeFeature "CMAKE_HIP_COMPILER_ROCM_ROOT" "${rocm.clr}")
          (lib.cmakeFeature "CMAKE_HIP_ARCHITECTURES" (lib.concatStringsSep ";" gpuTargets))
        ];

        # A device-kernel translation unit takes ~2-3 GiB under hipcc;
        # keep parallelism modest on the 14 GiB LXC.
        makeFlags = [ "VERBOSE=1" ];
        env.NIX_CFLAGS_COMPILE = "-Wno-error=format-security";

        # Radiance's tests need a card / recorded fixtures and the
        # build.sh harness; do not run them here.
        doCheck = false;

        meta = {
          description = "Inference server for AMD GPUs (llama.cpp replacement)";
          homepage = "https://git.stilldeadco.de/radiance/radiance-ro";
          license = lib.licenses.asl20;
          mainProgram = "radiance";
          platforms = [ "x86_64-linux" ];
        };
      });
    };
}
