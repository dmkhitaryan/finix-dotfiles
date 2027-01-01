# Replaces ginix's modules/security/wrappers/providers.services.nix. The options, the
# mount/umount wrappers and the /run/wrappers tmpfs come from ginix's default.nix.
{
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (config.security) wrapperDir wrappers;

  parentWrapperDir = dirOf wrapperDir;

  # This is security-sensitive code, and glibc vulns happen from time to time.
  # musl is security-focused and generally more minimal, so it's a better choice here.
  # The dynamic linker is still a fairly complex piece of code, and the wrappers are
  # quite small, so linking it statically is more appropriate.
  #
  # Extra: see https://github.com/NixOS/nixpkgs/issues/532935
  # pkgsStatic faills to bootstrap on musl system!
  securityWrapper = sourceProg: let
    wrapperPkgs =
      if pkgs.stdenv.hostPlatform.isMusl
      then pkgs
      else pkgs.pkgsStatic;
  in
    wrapperPkgs.callPackage ./wrapper.nix {
      inherit sourceProg;
      linkStatic = pkgs.stdenv.hostPlatform.isMusl; # pkgsStatic already is.

      # glibc definitions of insecure environment variables
      #
      # We extract the single header file we need into its own derivation,
      # so that we don't have to pull full glibc sources to build wrappers.
      #
      # They're taken from pkgs.glibc so that we don't have to keep as close
      # an eye on glibc changes. Not every relevant variable is in this header,
      # so we maintain a slightly stricter list in wrapper.c itself as well.
      unsecvars = lib.overrideDerivation (pkgs.srcOnly pkgs.glibc) (
        {name, ...}: {
          name = "${name}-unsecvars";
          installPhase = ''
            mkdir $out
            cp sysdeps/generic/unsecvars.h $out
          '';
        }
      );
    };

  ###### Activation script for the setcap wrappers
  mkSetcapProgram = {
    program,
    capabilities,
    source,
    owner,
    group,
    permissions,
    ...
  }: ''
    cp ${securityWrapper source}/bin/security-wrapper "$wrapperDir/${program}"

    # Prevent races
    chmod 0000 "$wrapperDir/${program}"
    chown ${owner}:${group} "$wrapperDir/${program}"

    # Set desired capabilities on the file plus cap_setpcap so
    # the wrapper program can elevate the capabilities set on
    # its file into the Ambient set.
    ${pkgs.libcap.out}/bin/setcap "cap_setpcap,${capabilities}" "$wrapperDir/${program}"

    # Set the executable bit
    chmod ${permissions} "$wrapperDir/${program}"
  '';

  ###### Activation script for the setuid wrappers
  mkSetuidProgram = {
    program,
    source,
    owner,
    group,
    setuid,
    setgid,
    permissions,
    ...
  }: ''
    cp ${securityWrapper source}/bin/security-wrapper "$wrapperDir/${program}"

    # Prevent races
    chmod 0000 "$wrapperDir/${program}"
    chown ${owner}:${group} "$wrapperDir/${program}"

    chmod "u${
      if setuid
      then "+"
      else "-"
    }s,g${
      if setgid
      then "+"
      else "-"
    }s,${permissions}" "$wrapperDir/${program}"
  '';

  mkWrappedPrograms = builtins.map (
    opts:
      if opts.capabilities != ""
      then mkSetcapProgram opts
      else mkSetuidProgram opts
  ) (lib.attrValues (lib.filterAttrs (_: wrapper: wrapper.enable) wrappers));

  wrappersScript = pkgs.writeShellScript "suid-sgid-wrappers.sh" ''
    set -e

    # Never run on a non-tmpfs /run/wrappers (e.g. after a failed fstab mount).
    if ! mountpoint -q "${parentWrapperDir}"; then
      echo "${parentWrapperDir} is not mounted; refusing to set up wrappers" >&2
      exit 1
    fi

    chmod 755 "${parentWrapperDir}"
    wrapperDir=$(mktemp -d -p "${parentWrapperDir}" wrappers.XXXXXXXXXX)
    chmod a+rx "$wrapperDir"

    ${lib.concatStringsSep "\n" mkWrappedPrograms}

    if [ -L ${wrapperDir} ]; then
      old=$(readlink -f ${wrapperDir})
      if [ -e "${wrapperDir}-tmp" ]; then
        rm -rf "${wrapperDir}-tmp"
      fi
      ln -sfn "$wrapperDir" "${wrapperDir}-tmp"
      mv -T "${wrapperDir}-tmp" "${wrapperDir}"
      # Only ever delete our own previous wrappers dir.
      case "$old" in
        ${parentWrapperDir}/wrappers.*) rm -rf "$old" ;;
        *) echo "not removing unexpected old wrapper dir: $old" >&2 ;;
      esac
    else
      ln -s "$wrapperDir" "${wrapperDir}"
    fi
  '';
in {
  config.providers.services.units.suid-sgid-wrappers = {
    description = "create suid/sgid wrappers";

    # PATH set in the script, so it holds on any backend; util-linux for `mountpoint`.
    type.oneshot.command = pkgs.writeShellScript "suid-sgid-wrappers" ''
      export PATH=${lib.makeBinPath [config.programs.coreutils.package pkgs.util-linux]}:$PATH
      exec ${wrappersScript}
    '';

    # After the /run/wrappers tmpfs is mounted.
    requires = config.providers.services.lib.present ["mount-filesystems"];
  };
}
