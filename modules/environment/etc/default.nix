{
  config,
  pkgs,
  lib,
  base,
  ...
} @ args: let
  dir = /. + builtins.unsafeDiscardStringContext "${base}/modules/environment/etc";
  upstream = import dir args;
  script = dir + "/setup-etc.sh";

  fastScript = pkgs.writeText "setup-etc.sh" (
    builtins.replaceStrings
    [''mkdir -p "$(dirname "$target")"'' ''mode="$(cat "$entry.mode")"'']
    [''[ -d "''${target%/*}" ] || mkdir -p "''${target%/*}"'' ''read -r mode <"$entry.mode"'']
    (builtins.readFile script)
  );
in
  lib.recursiveUpdate upstream {
    # Same command as upstream, pointed at the faster script.
    config.system.activation.scripts.etc.text =
      builtins.replaceStrings ["${script}"] ["${fastScript}"]
      upstream.config.system.activation.scripts.etc.text;
  }
