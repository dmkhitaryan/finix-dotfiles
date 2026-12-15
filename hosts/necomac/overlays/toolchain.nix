final: prev: let
  sources = import ../../../.tack;
  inherit (prev) lib;
  inherit (import ./lib.nix lib) isClang dropNamed dropOutputs replaceFlags testsOff noCheck addCflags;

  wildStdenv = let
    p = prev.stdenv;
    ok = plat: plat.isLinux && plat.isElf;
  in
    if
      ok p.buildPlatform
      && ok p.hostPlatform
      && ok p.targetPlatform
      && (p.cc.bintools ? override)
    then prev.useWildLinker p
    else p;

  targets =
    if prev.stdenv.hostPlatform.isx86_64
    then "X86;AMDGPU;"
    else if prev.stdenv.hostPlatform.isAarch64
    then "AArch64;"
    else throw "Add the LLVM backend list for this host architecture";

  # musl's fortify-headers approach blocks inlining; ~50% slower compiling.
  noFortify = old: (old.hardeningDisable or []) ++ ["fortify" "fortify3"];

  trimLlvm = llvmPkgs:
    llvmPkgs.overrideScope (
      self: llvmPrev: let
        libllvm =
          (llvmPrev.libllvm.override {
            enableManpages = false;
            enablePFM = false;
            enablePolly = false;
            enableTerminfo = false;

            devExtraCmakeFlags = [
              "-DLLVM_TARGETS_TO_BUILD=${targets}"
              "-DLLVM_BUILD_TESTS=OFF"
              "-DLLVM_INCLUDE_TESTS=OFF"
              "-DLLVM_INCLUDE_EXAMPLES=OFF"
              "-DLLVM_INCLUDE_BENCHMARKS=OFF"
            ];
          }).overrideAttrs
          (old: {
            buildInputs = dropNamed ["libffi" "libxml2"] (old.buildInputs or []);
            cmakeFlags = (old.cmakeFlags or []) ++ ["-DLLVM_ENABLE_FFI=OFF" "-DLLVM_ENABLE_LIBXML2=OFF"];

            doCheck = false;
            hardeningDisable = noFortify old;
          });

        libclang =
          (llvmPrev.libclang.override {
            stdenv = wildStdenv;
            inherit libllvm;
            enableClangToolsExtra = false;
            enableManpages = false;

            devExtraCmakeFlags = [
              "-DCLANG_ENABLE_OBJC_REWRITER=OFF"
              "-DCLANG_INCLUDE_TESTS=OFF"
            ];
          }).overrideAttrs
          (old: {
            doCheck = false;
            hardeningDisable = noFortify old;

            # Not using extra tools in Clang. Create empty stub.
            postInstall =
              ''
                touch $out/bin/run-clang-tidy
              ''
              + (old.postInstall or "");
          });
      in {
        inherit libllvm libclang;
        llvm = libllvm;
        clang-unwrapped = libclang;
        # Otherwise nixpkgs picks libc++ clang under the clang stdenv.
        clang = self.libstdcxxClang;
        # GDB plugin pulls libpython.
        openmp = llvmPrev.openmp.override {ompdGdbSupport = false;};
      }
    );

  trimOverridable = llvmPkgs:
    (trimLlvm llvmPkgs)
    // {
      override = args: trimOverridable (llvmPkgs.override args);
    };

  # Under clang, reuse the gcc stage's LLVM so we don't rebuild extra.
  llvm23 = let
    boot = prev.stdenv.cc.cc.bootLlvm or null;
  in
    if isClang prev && boot != null
    then boot
    else trimOverridable prev.llvmPackages_23;

  # Clang-only set of overrides.
  # Outside the clang set every name is the unchanged original.
  clangOnly = lib.mapAttrs (name: patch:
    if isClang prev
    then patch prev.${name}
    else prev.${name});

  # Build rustc's std for the host only, drop wasm/BPF targets.
  rustcHostOnly = rprev: {
    rustc-unwrapped = rprev.rustc-unwrapped.overrideAttrs (old: {
      configureFlags =
        map (
          flag:
            if lib.hasPrefix "--target=" flag
            then
              "--target="
              + lib.concatStringsSep "," (
                lib.filter (t:
                  !lib.elem t [
                    "wasm32-unknown-unknown"
                    "wasm32v1-none"
                    "bpfel-unknown-none"
                    "bpfeb-unknown-none"
                  ])
                (lib.splitString "," (lib.removePrefix "--target=" flag))
              )
            else flag
        )
        (old.configureFlags or []);
    });
  };

  patchRustSet = r:
    r
    // {
      packages =
        r.packages
        // {
          stable = r.packages.stable.overrideScope (_: rustcHostOnly);
        };
    };

  rustSets = lib.filterAttrs (n: _: builtins.match "rust_[0-9]+_[0-9]+" n != null) prev;

  optimizedRoutines = sources.optimized-routines;
in
  {
    llvmPackages_21 = trimOverridable prev.llvmPackages_21;
    llvmPackages_22 = trimOverridable prev.llvmPackages_22;
    # TODO: Rustc uses llvm23 now, swap system to it.
    llvmPackages_23 = llvm23;
    llvmPackages = llvm23;
  }
  // clangOnly {
    doctest = pkg:
      pkg.overrideAttrs (old: {
        doCheck = false;
        cmakeFlags = (old.cmakeFlags or []) ++ ["-DDOCTEST_WITH_TESTS=OFF"];
      });

    gnutls = noCheck;

    # Disable glib tests altogether, stricter errors under Clang.
    glib = pkg:
      pkg.overrideAttrs (old:
        testsOff
        // {
          mesonFlags = replaceFlags ["-Dtests="] ["-Dtests=false"] (old.mesonFlags or []);
        });

    # Disable both tests and man+doc content for pango.
    pango = pkg:
      pkg.overrideAttrs (old: {
        outputs = dropOutputs ["devdoc"] old.outputs;
        mesonFlags =
          replaceFlags
          ["-Dbuild-testsuite=" "-Ddocumentation=" "-Dman-pages="]
          ["-Dbuild-testsuite=false" "-Ddocumentation=false" "-Dman-pages=false"]
          (old.mesonFlags or []);
        postFixup = "";
      });

    # Reuse the coreutils that stdenv already ships in initialPath.
    # Do not build another one with clang.
    coreutils = _: lib.findFirst (p: (p.pname or "") == "coreutils") prev.coreutils prev.stdenv.initialPath;

    # Kbuild hardcodes HOSTCC=gcc; nixpkgs only patches
    # that for cross-compile builds.
    busybox = pkg:
      (pkg.override {
        extraConfig = ''
          CONFIG_DIFF n
          CONFIG_CMP n
        '';
      }).overrideAttrs (old: rec {
        version = "1.38.0";
        src = builtins.fetchurl {
          url = "https://busybox.net/downloads/busybox-${version}.tar.bz2";
          sha256 = "1civqlqmzfwmxzhqlca599knb7psxqa92fqm8692qvv3z1pymy9l";
        };

        patches = [(prev.path + "/pkgs/by-name/bu/busybox/clang-cross.patch")];

        postPatch =
          (old.postPatch or "")
          + "\n"
          + ''
            substituteInPlace libbb/appletlib.c \
              --replace-fail 'is_prefixed_with(name, "busybox")' 'strstr(name, "busybox") != 0' \
              --replace-fail 'is_prefixed_with(bb_basename(argv[0]), "busybox")' 'strstr(bb_basename(argv[0]), "busybox") != 0'
          '';
      });

    # Nim defaults to gcc on Linux.
    nim-unwrapped = pkg:
      pkg.overrideAttrs (old: {
        postConfigure =
          (old.postConfigure or "")
          + ''
            echo 'cc = clang' >> config/nim.cfg
          '';
      });

    expect = addCflags "-Wno-error=incompatible-pointer-types";

    # musl doesn't pull these headers in.
    cyrus_sasl = addCflags "-include time.h";
    bubblewrap = addCflags "-include limits.h";

    # musl's ioctl vs libv4l2's v4l2_ioctl.
    ffmpeg = pkg:
      pkg.overrideAttrs (old: {
        configureFlags =
          (old.configureFlags or [])
          ++ ["--extra-cflags=-Wno-error=incompatible-function-pointer-types"];
      });

    # cc-wrapper's --target warning breaks expected-output tests.
    haskellPackages = hs:
      hs.override (old: {
        overrides = lib.composeExtensions (old.overrides or (_: _: {})) (_: hprev: {
          doctest = prev.haskell.lib.dontCheck hprev.doctest;
        });
      });

    # No standalone `as` in LLVM bintools.
    libaom = pkg:
      pkg.overrideAttrs (old: {
        cmakeFlags = (old.cmakeFlags or []) ++ ["-DCMAKE_ASM_COMPILER=cc"];
      });
  }
  // clangOnly (lib.mapAttrs (_: _: patchRustSet) rustSets)
  # Ginix builds finix-init and finix-wait with pkgsStatic.rustPlatform, which bootstraps a
  # second toolchain. For musl host, just use the rustPlatform and link statically.
  // lib.optionalAttrs prev.stdenv.hostPlatform.isMusl {
    pkgsStatic =
      prev.pkgsStatic
      // {
        rustPlatform =
          final.rustPlatform
          // {
            buildRustPackage = args:
              (final.rustPlatform.buildRustPackage args).overrideAttrs (old: {
                RUSTFLAGS = (old.RUSTFLAGS or "") + " -C target-feature=+crt-static";
              });
          };
      };
  }
  // {
    netbsd = prev.netbsd.overrideScope (_: nprev: {
      fts =
        if isClang prev
        then
          nprev.fts.overrideAttrs (old: {
            postPatch =
              (old.postPatch or "")
              + "\n"
              + ''
                sed -i '/#include <ssp\/ssp.h>/d' lib/libc/include/namespace.h
              '';
          })
        else nprev.fts;
    });

    mesa-libclc = prev.mesa-libclc.override {
      llvmPackages_22 = final.llvmPackages_23;
      buildPackages =
        prev.buildPackages
        // {
          llvmPackages_22 = final.buildPackages.llvmPackages_23;
        };
    };
    # musl with ARM's optimized string functions
    # (github.com/ARM-software/optimized-routines).
    #
    # This overlay also reaches the bootstrap stages, so every stdenv (gcc and
    # clang) uses this musl as its libc. The stock glibc imports in apps.nix don't.
    #
    # TODO: decide on what to do memcpy + memmove, as they need more handling.
    musl = prev.musl.overrideAttrs (old: {
      # System-wide preload file, /etc/ld-musl-<arch>.preload.
      patches = (old.patches or []) ++ [../../../patches/musl-preload-file.patch];

      postPatch =
        (old.postPatch or "")
        + ''
          # musl builds src/string/aarch64/<name>.S instead of <name>.c if present.
          # ARM calls its functions __<name>_aarch64, so for each one we write a
          # two-line file there: rename to <name>, then include ARM's file.
          d=src/string/aarch64
          mkdir -p $d/or
          cp ${optimizedRoutines}/string/aarch64/asmdefs.h $d/or/
          for f in memchr memcmp memset strlen strnlen strchr strrchr strcmp strncmp strcpy; do
            cp ${optimizedRoutines}/string/aarch64/$f.S $d/or/
            printf '#define __%s_aarch64 %s\n#include "or/%s.S"\n' $f $f $f > $d/$f.S
          done
        '';
    });
  }
