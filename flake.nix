{
  description = "Reussir cross-language benchmark suite";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";

    fenix = {
      url = "github:nix-community/fenix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Reussir with Rust syntax for constructor calls and patterns (#1212).
    reussir = {
      url = "github:reussir-lang/reussir/685b6ca00e5bb00e75c89ed9618cbadbe50c3506";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.fenix.follows = "fenix";
      inputs.flake-utils.follows = "flake-utils";
    };

    # Reussir uses FetchContent for Immer, mlir-sync, and mlir-rcgmp. Make them
    # explicit flake inputs so the compiler build is network-free. Keep the
    # revisions matched to cmake/{Immer,MlirSync,RCGMP}.cmake at the pinned
    # Reussir commit.
    immer = {
      url = "github:arximboldi/immer/06d94ce48a02b11d3b225083a820f82c3d3ef462";
      flake = false;
    };
    mlir-sync = {
      url = "github:reussir-lang/mlir-sync/5170ec2d7466c411988460e1bd75fe664ab2e9f8";
      flake = false;
    };
    mlir-rcgmp = {
      url = "github:reussir-lang/mlir-rcgmp/dee6c102b6d0a4141b57545cca8935add8c2b1f0";
      flake = false;
    };

    # OxCaml's Flambda 2 compiler, shared by the OCaml benchmark cells.
    oxcaml = {
      url = "github:oxcaml/oxcaml/dc1bd3914b0bae35f9cb227d113db620722a5d41";
      flake = false;
    };

    # Morphic at the revision morphic/lib was vendored from (the library must
    # match the compiler). Its compiler builds against LLVM 16, which
    # nixos-unstable has dropped and nixos-25.05 still carries.
    morphic = {
      url = "github:morphic-lang/morphic/da679c49a33655f2562c58d7d8314659b81dea0c";
      flake = false;
    };
    nixpkgs-llvm16.url = "github:NixOS/nixpkgs/nixos-25.05";
  };

  outputs =
    inputs@{
      self,
      nixpkgs,
      flake-utils,
      fenix,
      reussir,
      immer,
      mlir-sync,
      mlir-rcgmp,
      morphic,
      oxcaml,
      nixpkgs-llvm16,
      ...
    }:
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
        lib = pkgs.lib;
        llvmPkgs = pkgs.llvmPackages_23;
        # Only for the Morphic compiler, which needs LLVM 16.
        llvm16Pkgs = nixpkgs-llvm16.legacyPackages.${system}.llvmPackages_16;

        rustToolchain = fenix.packages.${system}.fromToolchainFile {
          file = "${reussir}/rust-toolchain.toml";
          sha256 = "sha256-ko0a8G9o/p60mphrxmH0dNQsUdWkKMBaGexsqEqtCF4=";
        };

        # mlir-sys and llvm-sys require one prefix containing both the runtime
        # libraries and the development files. nixpkgs splits those outputs.
        llvmMlirJoin = pkgs.symlinkJoin {
          name = "reussir-llvm-mlir-${llvmPkgs.release_version}";
          paths = [
            llvmPkgs.llvm.dev
            llvmPkgs.llvm.lib
            llvmPkgs.mlir.dev
            llvmPkgs.mlir
            llvmPkgs.tblgen
          ];
          postBuild = ''
            sed -i \
              "s|set(LLVM_INSTALL_PREFIX \"[^\"]*\")|set(LLVM_INSTALL_PREFIX \"$out\")|" \
              "$out/lib/cmake/llvm/LLVMConfig.cmake"

            rm "$out/bin/llvm-config"
            substituteAll ${./nix/llvm-config.sh} "$out/bin/llvm-config"
            chmod +x "$out/bin/llvm-config"
          '';
          llvmConfig = "${llvmPkgs.llvm.dev}/bin/llvm-config";
          llvmDev = llvmPkgs.llvm.dev;
          llvmLib = llvmPkgs.llvm.lib;
          llvmOut = llvmPkgs.llvm;
          runtimeShell = pkgs.runtimeShell;
        };

        # clang-scan-deps and bindgen bypass the compiler wrapper and therefore
        # need the system include paths recorded explicitly.
        nixSystemFlags =
          let
            extractPaths =
              file: token:
              let
                words = builtins.filter (s: s != "") (lib.splitString " " (builtins.readFile file));
                indexed = lib.imap0 (i: value: { inherit i value; }) words;
              in
              map (entry: builtins.elemAt words (entry.i + 1)) (
                builtins.filter (entry: entry.value == token) indexed
              );
            gccCxxPaths = extractPaths "${llvmPkgs.stdenv.cc}/nix-support/libcxx-cxxflags" "-cxx-isystem";
            glibcPaths = extractPaths "${llvmPkgs.stdenv.cc}/nix-support/libc-cflags" "-idirafter";
          in
          lib.concatStringsSep " " (
            (map (path: "-isystem ${path}") gccCxxPaths) ++ (map (path: "-idirafter ${path}") glibcPaths)
          );

        reussirCargoDeps = pkgs.rustPlatform.fetchCargoVendor {
          src = reussir;
          hash = "sha256-kB9gzvHT14Ft6PJF6z0N0XO/WzSW2EqUx53kFvjX1rI=";
        };

        reussirCompiler = llvmPkgs.stdenv.mkDerivation {
          pname = "reussir";
          version = "0.1.0-git-${builtins.substring 0 12 reussir.rev}";
          src = reussir;

          cargoDeps = reussirCargoDeps;
          cargoRoot = ".";

          nativeBuildInputs = [
            pkgs.cmake
            pkgs.ninja
            pkgs.pkg-config
            pkgs.rustPlatform.cargoSetupHook
            rustToolchain
            llvmPkgs.clang
            llvmPkgs.lld
            llvmPkgs.clang-tools
            llvmPkgs.tblgen
            pkgs.makeWrapper
          ];

          buildInputs = [
            pkgs.gmp
            pkgs.gtest
            pkgs.spdlog
            pkgs.zlib
            pkgs.libxml2
            llvmPkgs.llvm
            llvmPkgs.llvm.dev
            llvmPkgs.llvm.lib
            llvmPkgs.mlir
            llvmPkgs.mlir.dev
          ];

          hardeningDisable = [
            "fortify"
            "fortify3"
          ];

          postPatch = ''
            # The benchmark only needs the LLVM-backed AOT compiler. TPDE is
            # an optional backend whose upstream source requires nested git
            # submodules that GitHub flake archives do not contain.
            substituteInPlace CMakeLists.txt \
              --replace-fail 'if(TARGET_OBJECT_FORMAT STREQUAL "ELF")' 'if(FALSE)'
          '';

          LLVM_DIR = "${llvmMlirJoin}/lib/cmake/llvm";
          MLIR_DIR = "${llvmMlirJoin}/lib/cmake/mlir";
          MLIR_SYS_230_PREFIX = llvmMlirJoin;
          TABLEGEN_230_PREFIX = llvmMlirJoin;
          LLVM_SYS_231_PREFIX = llvmMlirJoin;
          LIBCLANG_PATH = "${llvmPkgs.libclang.lib}/lib";
          BINDGEN_EXTRA_CLANG_ARGS = nixSystemFlags;
          MLIR_TABLEGEN_EXE_OVERRIDE = "${llvmPkgs.tblgen}/bin/mlir-tblgen";
          CXXFLAGS = nixSystemFlags;
          # Proc-macro dylibs load LLVM TableGen C++ code inside rustc.  Keep
          # the same loader path as Reussir's own development shell; without
          # libstdc++ rustc misleadingly reports that melior_macro is absent.
          LD_LIBRARY_PATH = lib.makeLibraryPath [
            llvmPkgs.llvm.lib
            llvmPkgs.mlir
            pkgs.stdenv.cc.cc.lib
            pkgs.zlib
          ];

          cmakeFlags = [
            "-GNinja"
            (lib.cmakeBool "REUSSIR_ENABLE_TESTS" false)
            (lib.cmakeBool "LLVM_ENABLE_LIBCXX" true)
            (lib.cmakeFeature "CMAKE_BUILD_TYPE" "Release")
            (lib.cmakeFeature "CMAKE_C_COMPILER" "clang")
            (lib.cmakeFeature "CMAKE_CXX_COMPILER" "clang++")
            (lib.cmakeFeature "LLVM_DIR" "${llvmMlirJoin}/lib/cmake/llvm")
            (lib.cmakeFeature "MLIR_DIR" "${llvmMlirJoin}/lib/cmake/mlir")
            (lib.cmakeFeature "FETCHCONTENT_SOURCE_DIR_IMMER" "${immer}")
            (lib.cmakeFeature "FETCHCONTENT_SOURCE_DIR_MLIRSYNC" "${mlir-sync}")
            (lib.cmakeFeature "FETCHCONTENT_SOURCE_DIR_RCGMP" "${mlir-rcgmp}")
          ];

          buildPhase = ''
            runHook preBuild
            # The CMake setup hook enters its out-of-source build directory.
            # `reussir-rt` builds the plain (non-LTO) runtime archive into
            # target-rt/; upstream no longer stages it under build/lib.
            cmake --build . --target rrc reussir-rt -j "$NIX_BUILD_CORES"
            runHook postBuild
          '';

          installPhase = ''
            runHook preInstall
            mkdir -p "$out/bin" "$out/lib"
            cp bin/rrc "$out/bin/rrc"
            cp target-rt/release/libreussir_rt.a "$out/lib/libreussir_rt.a"
            cp lib/libRCGMPRuntime.a "$out/lib/libRCGMPRuntime.a"
            wrapProgram "$out/bin/rrc" \
              --prefix LD_LIBRARY_PATH : "${
                lib.makeLibraryPath [
                  llvmPkgs.llvm.lib
                  llvmPkgs.mlir
                  pkgs.gmp
                  pkgs.stdenv.cc.cc.lib
                  pkgs.zlib
                ]
              }"
            runHook postInstall
          '';

          meta = {
            description = "Pinned Reussir compiler used by the benchmark suite";
            homepage = "https://github.com/reussir-lang/reussir";
            license = lib.licenses.asl20;
            platforms = lib.platforms.linux;
          };
        };

        # The runtime archive rrc-linked applications embed. Built with
        # linker-plugin-LTO so the application's ThinLTO link can inline the
        # allocation/RC entry points — the exact symmetry Koka gets from
        # compiling kklib with `--ccopts=-flto=thin` (compile.py): without
        # it every `__reussir_allocate(8, 40)` stays an opaque call while
        # kk_malloc_small inlines, which alone was measured worth 15% on
        # nbe-closure. The explicit CFLAGS must re-state
        # `-DMI_MAX_ALIGN_SIZE=8`: setting the variable overrides the [env]
        # entry in reussir's .cargo/config.toml, and silently losing the
        # 8-granular mimalloc bins would reopen the per-constructor-sizing
        # gap through a different door.
        reussirRtXlto = llvmPkgs.stdenv.mkDerivation {
          pname = "reussir-rt-xlto";
          version = "0.1.0-git-${builtins.substring 0 12 reussir.rev}";
          src = reussir;

          cargoDeps = reussirCargoDeps;
          cargoRoot = ".";

          nativeBuildInputs = [
            pkgs.rustPlatform.cargoSetupHook
            rustToolchain
            llvmPkgs.clang
            llvmPkgs.lld
          ];

          CFLAGS = "-flto=thin -DMI_MAX_ALIGN_SIZE=8";
          # RUSTFLAGS reach the build scripts too, whose objects are then
          # bitcode: link them with clang and lld, which read it, rather than
          # the gcc `cc` cargoSetupHook configures (which cannot, so the
          # build failed on aarch64-linux).
          RUSTFLAGS = "-Clinker-plugin-lto -Clink-arg=-fuse-ld=lld";
          "CARGO_TARGET_${pkgs.stdenv.hostPlatform.rust.cargoEnvVarTarget}_LINKER" =
            "${llvmPkgs.clang}/bin/clang";

          buildPhase = ''
            runHook preBuild
            cargo build --release -p reussir-rt -j "$NIX_BUILD_CORES"
            runHook postBuild
          '';

          installPhase = ''
            runHook preInstall
            mkdir -p "$out/lib"
            cp target/release/libreussir_rt.a "$out/lib/libreussir_rt.a"
            runHook postInstall
          '';

          meta = {
            description = "Reussir runtime archive as LLVM bitcode for consumer ThinLTO links";
            homepage = "https://github.com/reussir-lang/reussir";
            license = lib.licenses.asl20;
            platforms = lib.platforms.linux;
          };
        };

        # The rlib form of the runtime plus its dependency rlibs, laid out for
        # `rustc -L`: rrc's polymorphic-FFI textures compile generated Rust
        # against these (discovered through REUSSIR_RUSTC/REUSSIR_RUSTC_DEPS).
        # Std's package build reaches polyffi, so std-using benchmarks need
        # this even though the final link still uses the LTO staticlib above.
        reussirRtRlibs = llvmPkgs.stdenv.mkDerivation {
          pname = "reussir-rt-rlibs";
          version = "0.1.0-git-${builtins.substring 0 12 reussir.rev}";
          src = reussir;

          cargoDeps = reussirCargoDeps;
          cargoRoot = ".";

          nativeBuildInputs = [
            pkgs.rustPlatform.cargoSetupHook
            rustToolchain
            llvmPkgs.clang
          ];

          buildPhase = ''
            runHook preBuild
            cargo build --release -p reussir-rt -j "$NIX_BUILD_CORES"
            runHook postBuild
          '';

          installPhase = ''
            runHook preInstall
            mkdir -p "$out/lib/deps"
            cp target/release/libreussir_rt.rlib "$out/lib/" 2>/dev/null \
              || cp target/release/deps/libreussir_rt-*.rlib "$out/lib/"
            # The rlibs carry only stub metadata; the full metadata rides
            # sibling .rmeta files rustc must find next to them.
            cp target/release/deps/libreussir_rt.rmeta "$out/lib/" 2>/dev/null || true
            # Proc-macro crates (num_enum_derive & co.) are dylibs, and
            # rustc needs them next to the rlibs to load the metadata graph.
            cp target/release/deps/*.rlib target/release/deps/*.so "$out/lib/deps/"
            cp target/release/deps/*.rmeta "$out/lib/deps/" 2>/dev/null || true
            runHook postInstall
          '';

          meta = {
            description = "Reussir runtime rlibs for rrc's polymorphic-FFI compiles";
            homepage = "https://github.com/reussir-lang/reussir";
            license = lib.licenses.asl20;
            platforms = lib.platforms.linux;
          };
        };

        # The crates Rust cells link beyond std (rpds's persistent red-black
        # tree and HAMT for the rust-rpds variants; num-bigint and its trait
        # crates for the big-integer benchmarks), prebuilt as rlibs with the
        # same rustc that compiles the benchmark sources so compile.py can
        # pass them straight to `rustc --extern` without cargo.
        externCratesCargoDeps = pkgs.rustPlatform.fetchCargoVendor {
          src = ./rust/extern-crates;
          hash = "sha256-zeU4R0jaV7M3Mbkjn6jy9LTUKKx3NXC0j3JjkSPvl14=";
        };

        externCrates = pkgs.stdenv.mkDerivation {
          pname = "benchmark-rust-extern-crates";
          version = "2";
          src = ./rust/extern-crates;
          # The final rustc invocation performs cross-crate ThinLTO.
          RUSTFLAGS = "-Cembed-bitcode=yes";

          cargoDeps = externCratesCargoDeps;
          cargoRoot = ".";

          nativeBuildInputs = [
            pkgs.rustPlatform.cargoSetupHook
            pkgs.cargo
            pkgs.rustc
          ];

          buildPhase = ''
            runHook preBuild
            cargo build --release --offline -j "$NIX_BUILD_CORES"
            runHook postBuild
          '';

          installPhase = ''
            runHook preInstall
            mkdir -p "$out/lib"
            cp target/release/deps/*.rlib "$out/lib/"
            runHook postInstall
          '';
        };

        # Zarith, OCaml's GMP-backed big integers, for the big-integer
        # benchmarks; compile.py links it through ocamlfind.
        oxcamlCompiler =
          (import "${oxcaml}/default.nix" {
            inherit pkgs;
            src = oxcaml;
            gitRev = oxcaml.rev;
            withMerlin = false;
            withAstDependentLibs = false;
            withJsoo = false;
          }).overrideAttrs
            (old: {
              # Benchmark correctness checks validate the programs we measure;
              # building the compiler does not need its full upstream CI suite.
              doCheck = false;
              # Expose the compiler interface expected by nixpkgs' OCaml packages.
              passthru = old.passthru // {
                nativeCompilers = true;
              };
              meta = old.meta // {
                platforms = [
                  "x86_64-linux"
                  "aarch64-linux"
                  "aarch64-darwin"
                ];
              };
            });
        ocamlPackages = pkgs.ocamlPackages.overrideScope (
          final: prev: {
            ocaml = oxcamlCompiler;
            findlib = prev.findlib.overrideAttrs (old: {
              postPatch = (old.postPatch or "") + ''
                # Retain Findlib's public callback type when OxCaml's
                # prerr_endline accepts local strings.
                substituteInPlace src/findlib/topfind.ml.in \
                  --replace-fail 'let log = ref (if real_toploop then prerr_endline else ignore)' \
                    'let log : (string -> unit) ref = ref (fun s -> if real_toploop then prerr_endline s)'
              '';
            });
          }
        );

        # Keep the runtime and standard-library archives available to consumer
        # ThinLTO links. Bootstrap with the same pinned Lean version.
        leanUnwrapped = (pkgs.lean4.override { stdenv = llvmPkgs.stdenv; }).overrideAttrs (old: {
          nativeBuildInputs = old.nativeBuildInputs ++ [
            llvmPkgs.lld
            llvmPkgs.llvm
          ];
          cmakeFlags = old.cmakeFlags ++ [
            (lib.cmakeFeature "STAGE1_PREV_STAGE" "${pkgs.lean4}")
            (lib.cmakeFeature "CMAKE_C_COMPILER" "${llvmPkgs.clang}/bin/clang")
            (lib.cmakeFeature "CMAKE_CXX_COMPILER" "${llvmPkgs.clang}/bin/clang++")
            (lib.cmakeFeature "CMAKE_AR" "${llvmPkgs.llvm}/bin/llvm-ar")
            (lib.cmakeFeature "CMAKE_RANLIB" "${llvmPkgs.llvm}/bin/llvm-ranlib")
            (lib.cmakeFeature "CMAKE_C_FLAGS" "-flto=thin")
            (lib.cmakeFeature "CMAKE_CXX_FLAGS" "-flto=thin")
            (lib.cmakeFeature "LEANC_OPTS" "-flto=thin")
          ];
          # Lake compiles the generated stdlib C separately from CMake's
          # C/C++ targets; LEANC_OPTS covers the make-based link steps.
          LEAN_AR = "${llvmPkgs.llvm}/bin/llvm-ar";
          preConfigure = (old.preConfigure or "") + ''
            cmakeFlagsArray+=("-DLEAN_EXTRA_LINKER_FLAGS=-flto=thin -fuse-ld=lld")
            cmakeFlagsArray+=('-DLEAN_EXTRA_LAKEFILE_TOML=moreLeancArgs = ["-flto=thin"]')
          '';
          dontStrip = true;
        });

        leanRuntimeLibraries = lib.makeLibraryPath [
          pkgs.stdenv.cc.cc.lib
          pkgs.gmp
          pkgs.libuv
        ];
        lean = pkgs.symlinkJoin {
          name = "lean4-${leanUnwrapped.version}-thinlto";
          inherit (leanUnwrapped) version meta;
          paths = [ leanUnwrapped ];
          nativeBuildInputs = [ pkgs.makeWrapper ];
          # Keep the shared runtime dependencies available to the Clang build on NixOS.
          postBuild = ''
            for program in "$out"/bin/*; do
              if test -f "$program" && test -x "$program"; then
                if test "$(basename "$program")" = leanc; then
                  # Consumer executables also need these libraries after the
                  # compiler wrapper's environment has gone away.
                  wrapProgram "$program" --prefix LD_LIBRARY_PATH : ${leanRuntimeLibraries} \
                    --add-flags "-Wl,-rpath,${leanRuntimeLibraries}"
                else
                  wrapProgram "$program" --prefix LD_LIBRARY_PATH : ${leanRuntimeLibraries}
                fi
              fi
            done
          '';
          passthru = { inherit (leanUnwrapped) LEAN_AR; };
        };

        ghcBase = pkgs.haskellPackages.ghc;
        # Hackage packages the benchmarks use beyond GHC's boot libraries:
        # fingertree (the published finger tree), and unordered-containers
        # (+ its hashable dependency) for the hash-map benchmark.
        extraHaskellPackages = [
          pkgs.haskellPackages.fingertree
          pkgs.haskellPackages.unordered-containers
          pkgs.haskellPackages.hashable
        ];
        extraPackageDb = pkgs.runCommand "benchmark-package-db" { } ''
          mkdir -p "$out"
          for pkg in ${lib.concatStringsSep " " (map toString extraHaskellPackages)}; do
            cp "$pkg"/lib/ghc-${ghcBase.version}/lib/package.conf.d/*.conf "$out/"
          done
          chmod u+w "$out"/*.conf
          ${ghcBase}/lib/ghc-${ghcBase.version}/bin/ghc-pkg-${ghcBase.version} \
            --global-package-db="$out" recache
        '';
        ghc = pkgs.writeShellScriptBin "ghc" ''
          exec ${ghcBase}/bin/ghc -package-db ${extraPackageDb} "$@"
        '';

        python = pkgs.python3.withPackages (pythonPackages: [
          pythonPackages.matplotlib
          pythonPackages.numpy
          pythonPackages.tqdm
        ]);
        # The Morphic compiler. LLVM is linked statically into it; at compile
        # time it drives clang 16 (MORPHIC_CLANG_PATH), and its build script
        # compiles the runtime and the vendored Boehm GC with clang and CMake.
        morphicCompiler = pkgs.rustPlatform.buildRustPackage {
          pname = "morphic";
          version = "0-git-${builtins.substring 0 12 morphic.rev}";
          src = morphic;
          cargoLock = {
            lockFile = "${morphic}/Cargo.lock";
            outputHashes = {
              "inkwell-0.6.0" = "sha256-qtXfrGD9Bt5+hvob5DYsBPcjbUAtGzQD0NcLqsjg5Is=";
            };
          };
          cargoBuildFlags = [
            "-p"
            "morphic_compiler"
          ];
          doCheck = false;
          nativeBuildInputs = [
            llvm16Pkgs.llvm.dev
            llvm16Pkgs.clang
            llvm16Pkgs.lld
            pkgs.cmake
          ];
          buildInputs = [
            pkgs.libffi
            pkgs.zlib
            pkgs.libxml2
            pkgs.ncurses
          ];
          dontUseCmakeConfigure = true;
          # The build script also compiles Morphic's wasm32 runtime through
          # the wrapped clang; the wrapper's hardening flags (e.g.
          # -fzero-call-used-regs) do not exist for that target.
          hardeningDisable = [ "all" ];
          LLVM_SYS_160_PREFIX = "${llvm16Pkgs.llvm.dev}";
          MORPHIC_CLANG_PATH = "${llvm16Pkgs.clang}/bin/clang";
          MORPHIC_CLANGXX_PATH = "${llvm16Pkgs.clang}/bin/clang++";
          postInstall = ''
            ln -s morphic_compiler "$out/bin/morphic"
          '';
          meta = {
            description = "The Morphic compiler";
            homepage = "https://github.com/morphic-lang/morphic";
            license = lib.licenses.mit;
            platforms = lib.platforms.linux;
          };
        };
      in
      {
        packages.default = reussirCompiler;
        packages.morphic = morphicCompiler;
        packages.reussir = reussirCompiler;
        packages.reussir-rt-xlto = reussirRtXlto;
        packages.reussir-rt-rlibs = reussirRtRlibs;
        packages.ghc = ghc;
        packages.lean = lean;
        packages.ocaml = ocamlPackages.ocaml;
        packages.ocaml-findlib = ocamlPackages.findlib;
        packages.ocaml-zarith = ocamlPackages.zarith;
        packages.rust-extern-crates = externCrates;

        devShells.default =
          pkgs.mkShell.override
            {
              stdenv = llvmPkgs.stdenv;
            }
            {
              name = "reussir-benchmarks";
              packages = [
                reussirCompiler
                llvmPkgs.clang
                llvmPkgs.lld
                lean
                pkgs.koka
                # OxCaml is configured to invoke GCC when linking.
                pkgs.gcc
                pkgs.rustc
                pkgs.cargo
                ghc
                ocamlPackages.ocaml
                ocamlPackages.findlib
                pkgs.hyperfine
                pkgs.time
                pkgs.mimalloc
                morphicCompiler
                python
              ];
              # GMP, which the big-integer cells link: the rcgmp runtime of
              # the Reussir cells and Zarith of the OCaml cells.
              buildInputs = [ pkgs.gmp ];

              REUSSIR_COMPILER = "${reussirCompiler}/bin/rrc";
              # The bitcode runtime, so reussir's link gets the same
              # runtime-LTO treatment compile.py gives kklib.
              REUSSIR_LIBS = "${reussirRtXlto}/lib";
              REUSSIR_RCGMP_RUNTIME = "${reussirCompiler}/lib/libRCGMPRuntime.a";
              # The pinned Reussir source: compile.py builds the bundled
              # core and std packages from here for std-using benchmarks.
              REUSSIR_SRC = "${reussir}";
              # Polymorphic-FFI discovery for rrc: the matching nightly rustc
              # and the runtime rlib closure it compiles textures against.
              REUSSIR_RUSTC = "${rustToolchain}/bin/rustc";
              REUSSIR_RUSTC_DEPS = "${reussirRtRlibs}/lib:${reussirRtRlibs}/lib/deps";
              BENCHMARK_CC = "${llvmPkgs.clang}/bin/clang";
              BENCHMARK_LEAN = "${lean}/bin/lean";
              BENCHMARK_LEANC = "${lean}/bin/leanc";
              BENCHMARK_KOKA = "${pkgs.koka}/bin/koka";
              BENCHMARK_RUSTC = "${pkgs.rustc}/bin/rustc";
              # Prebuilt rlibs for Rust cells that link crates beyond std.
              RUST_EXTERN_LIBS = "${externCrates}/lib";
              BENCHMARK_GHC = "${ghc}/bin/ghc";
              BENCHMARK_OCAMLOPT = "${ocamlPackages.ocaml}/bin/ocamlopt";
              BENCHMARK_OCAMLFIND = "${ocamlPackages.findlib}/bin/ocamlfind";
              OCAMLPATH = "${ocamlPackages.zarith}/lib/ocaml/${ocamlPackages.ocaml.version}/site-lib";
              BENCHMARK_HYPERFINE = "${pkgs.hyperfine}/bin/hyperfine";
              BENCHMARK_TIME = "${pkgs.time}/bin/time";
              MIMALLOC_LIB = "${pkgs.mimalloc}/lib/libmimalloc.so";
              BENCHMARK_MORPHIC = "${morphicCompiler}/bin/morphic";
              MORPHIC_CLANG_PATH = "${llvm16Pkgs.clang}/bin/clang";

              shellHook = ''
                # These are local benchmark executables, and the configured
                # toolchains deliberately use -march=native for every native
                # backend.  Nix's purity guard would otherwise silently drop it.
                unset NIX_ENFORCE_NO_NATIVE
                echo "Reussir benchmark environment"
                echo "  Reussir: ${builtins.substring 0 12 reussir.rev}"
                echo "  Run:     python verify.py"
              '';
            };

        formatter = pkgs.nixfmt;
      }
    );
}
