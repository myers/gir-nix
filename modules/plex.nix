# gir: Plex Media Server, bare metal, pinned by overlay to an exact build.
#
# Ticket 05 ("keep natively, overlay-pinned"; the first pin was 1.43.4.10903,
# the build the Ubuntu install ran), ticket 24 module 6, ticket 07 (the state
# dataset).
#
# Why the overlay exists (ticket 05, finding 2): nixpkgs at the pinned revision
# ships plexRaw 1.43.3.10861-07dfddaeb (still true at 7dcdd87, 2026-11-16),
# older than what gir runs. Taking the nixpkgs default is a **downgrade**, and
# Plex's database does not go that direction. `pkgs.plex.override { version = ...; }` does not exist: plexRaw is
# a `stdenv.mkDerivation rec` whose `src` interpolates its own `version`, so
# overriding only one of them silently fetches the old .deb. Both are set here
# via overrideAttrs, on plexRaw -- the `plex` FHS userenv and the NixOS module
# pick the change up automatically (`inherit (plexRaw) version meta;`).
{
  config,
  lib,
  pkgs,
  ...
}:

let
  # The latest public release per https://plex.tv/api/downloads/5.json on
  # 2026-11-16. Upgraded from 1.43.4.10903-e5521bd8c, the build carried over
  # from the Ubuntu install. To upgrade again: change `version` and `hash`
  # together, never to a version older than the one running.
  version = "1.43.5.11079-b3b13e506";

  # Fetched and verified on 2026-11-16 with
  #   nix store prefetch-file --hash-type sha256 \
  #     https://downloads.plex.tv/plex-media-server-new/1.43.5.11079-b3b13e506/debian/plexmediaserver_1.43.5.11079-b3b13e506_amd64.deb
  # and cross-checked with `dpkg-deb -f <store path> Package Version Architecture`
  # -> plexmediaserver / 1.43.5.11079-b3b13e506 / amd64.
  hash = "sha256-dOmnHJfgbW6SXMQ5gnkUH9g47p30RvkOdpYU+iyHogY=";

  # The ZFS dataset `rpool/srv/plexmediaserver`, mounted here and shared with
  # the Ubuntu install unchanged (ticket 07 manifest). Fail-closed wiring hangs
  # off this path, not off dataDir.
  stateDir = "/var/lib/plexmediaserver";

  # NOT `stateDir` itself. nixpkgs' FHS wrapper exports
  #   PLEX_MEDIA_SERVER_APPLICATION_SUPPORT_DIR="$PLEX_DATADIR"
  # i.e. dataDir *is* the Application Support directory, whereas Ubuntu's unit
  # sets
  #   PLEX_MEDIA_SERVER_APPLICATION_SUPPORT_DIR=/var/lib/plexmediaserver/Library/Application Support
  # and the live tree confirms it: /var/lib/plexmediaserver/Library/ holds
  # "Application Support/", "Logs/" and "Plex Media Server/", with the real
  # server directory at
  #   /var/lib/plexmediaserver/Library/Application Support/Plex Media Server/
  # Setting dataDir to /var/lib/plexmediaserver would make Plex create a second,
  # empty "Plex Media Server/" one level up and come up as a brand-new server.
  dataDir = "${stateDir}/Library/Application Support";
in
{
  nixpkgs.overlays = [
    (final: prev: {
      plexRaw = prev.plexRaw.overrideAttrs (_: {
        inherit version;
        # gir is x86_64-linux (asserted below); the aarch64 branch of the
        # upstream `src` is intentionally not reproduced.
        src = prev.fetchurl {
          url = "https://downloads.plex.tv/plex-media-server-new/${version}/debian/plexmediaserver_${version}_amd64.deb";
          inherit hash;
        };
      });
    })
  ];

  # Plex is unfree (`lib.licenses.unfree`), so evaluation fails outright without
  # this -- verified: `error: Refusing to evaluate package
  # 'plexmediaserver-<version>' ... because it has an unfree
  # license`. Scoped to Plex rather than a blanket `allowUnfree = true`. If
  # another module ever needs an unfree package, this predicate has to grow a
  # name rather than being defined twice -- two definitions of a function-valued
  # option do not merge.
  nixpkgs.config.allowUnfreePredicate = pkg: lib.elem (lib.getName pkg) [ "plexmediaserver" ];

  services.plex = {
    enable = true;
    inherit dataDir;

    # Ticket 14: the host firewall is off entirely, so there is nothing to
    # open. Explicit so that a later firewall decision has to revisit this.
    openFirewall = false;

    user = "plex";
    group = "plex";

    # Default is [ "*" ]; kept so hardware transcoding keeps working (the plex
    # account is in `video` on the host). Narrow to [ "/dev/dri/renderD128" ]
    # only with transcode testing.
    accelerationDevices = [ "*" ];
  };

  # UID/GID parity (ticket 05 §7 / ticket 24 module 2): the host's plex account
  # is 998:998 and every file on the shared dataset is owned by it, while
  # NixOS' static id is 193 and 997/998 sit inside the range NixOS hands out
  # dynamically -- the highest collision risk in the audit.
  #
  # Overriding `ids.uids` rather than `users.users.plex.uid` is deliberate: the
  # plex module defines `users.users.plex.uid = config.ids.uids.plex`, so an
  # equal definition in users.nix merges rather than conflicting. If users.nix
  # pins plex to 998 itself, this block can simply be deleted.
  ids.uids.plex = lib.mkForce 998;
  ids.gids.plex = lib.mkForce 998;

  # Host group membership to reproduce: video = plex,ollama (ollama is dropped).
  # listOf str, so this concatenates with whatever users.nix declares.
  users.users.plex.extraGroups = [ "video" ];

  systemd.services.plex = {
    # Ubuntu's unit is `After=network.target network-online.target`; the NixOS
    # module only orders after network.target. List values concatenate.
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];

    # Fail-closed on the shared dataset (ticket 07, rule 9). Without this the
    # module's ExecStartPre happily `install -d`s a fresh, empty data directory
    # on top of an unmounted rpool/srv/plexmediaserver and Plex registers itself
    # as a new server -- the exact failure the mount guard exists to prevent.
    unitConfig.RequiresMountsFor = [ stateDir ];

    # fluxing#186: the module sets PLEX_MEDIA_SERVER_USE_SYSLOG=true, so Plex
    # sends every log line to /dev/log, and with its debug logging on (a
    # Preferences.xml setting, not ours) that was ~1,200 lines a minute of
    # priority-7 Request/Completed/Activity lines -- 95% of the journal on
    # 2026-12-08, evicting kernel messages within hours of boot. journald
    # applies LogLevelMax to every transport the unit's processes use, syslog
    # included, so debug lines stop here whatever the Plex prefs say. Plex's
    # own files under Library/Logs/ still get everything.
    serviceConfig.LogLevelMax = "info";

    # The nixpkgs module (copied from Plex's RPM unit) stops Plex with SIGQUIT.
    # Plex dumps core on QUIT, so every stop or switch ended "code=dumped,
    # status=3/QUIT", "Failed with result 'core-dump'", with a core left in
    # systemd-coredump. systemd treats a dumped exit as unclean whatever
    # SuccessExitStatus says. Plex logs "Shutting down with signal N" from a
    # general handler, so TERM should get the same clean shutdown; if it ever
    # hangs, the default TimeoutStopSec (90 s) still ends in SIGKILL.
    # Verify after the switch: journal shows "Shutting down with signal 15"
    # and no core-dump result. (~/p/gir/2026-12-10-log-review/README.md)
    serviceConfig.KillSignal = lib.mkForce "SIGTERM";
    # Tested 2026-12-10 11:44: on TERM the main process shut down in ~1 s, but
    # its two "Plex Script Host" plugin helpers ignore TERM, so the default
    # KillMode=control-group waited the full 90 s, SIGKILLed them and logged
    # "Failed with result 'timeout'". mixed sends TERM to the main process only
    # and SIGKILLs whatever is left in the cgroup once it has exited, instead
    # of waiting on the helpers.
    serviceConfig.KillMode = "mixed";
  };

  # `systemctl start plex-refresh@<section>` (1 = TV Shows, 2 = Movies) rescans
  # one library section, waits for the scan to finish, then empties that
  # section's trash, so files deleted outside Plex drop out. Plex has no scoped
  # tokens: any token that can scan is the owner's full account token. So the
  # token stays in Preferences.xml, which only the plex user can read, and the
  # unit runs as plex. The polkit rule below lets myers (and agents running as
  # myers) start these units, and only these, with no password.
  # (~/p/gir/2026-12-16-tv-unwatched/README.md)
  systemd.services."plex-refresh@" = {
    description = "Plex: rescan library section %i and empty its trash";
    after = [ "plex.service" ];
    path = [ pkgs.curl pkgs.gnused pkgs.gnugrep pkgs.coreutils ];
    scriptArgs = "%i";
    script = ''
      section=$1
      case $section in ""|*[!0-9]*) echo "section must be a number, got '$section'" >&2; exit 2;; esac
      tok=$(sed -n 's/.*PlexOnlineToken="\([^"]*\)".*/\1/p' ${lib.escapeShellArg "${dataDir}/Plex Media Server/Preferences.xml"})
      [ -n "$tok" ] || { echo "no PlexOnlineToken in Preferences.xml" >&2; exit 1; }
      hdr=$(mktemp); trap 'rm -f "$hdr"' EXIT
      printf 'X-Plex-Token: %s\n' "$tok" > "$hdr"
      base=http://127.0.0.1:32400
      call() { curl -sS -f -o /dev/null -w "%{http_code} $1 $2\n" -X "$1" -H @"$hdr" "$base$2"; }
      call GET "/library/sections/$section/refresh"
      sleep 5
      for _ in $(seq 1 120); do
        curl -sS -H @"$hdr" "$base/library/sections" | grep "key=\"$section\"" | grep -q 'refreshing="1"' || break
        sleep 5
      done
      call PUT "/library/sections/$section/emptyTrash"
      echo "section $section rescanned, trash emptied"
    '';
    serviceConfig = {
      Type = "oneshot";
      User = "plex";
      Group = "plex";
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      NoNewPrivileges = true;
      TimeoutStartSec = "15min";
    };
  };

  security.polkit.extraConfig = ''
    polkit.addRule(function(action, subject) {
      if (action.id == "org.freedesktop.systemd1.manage-units" &&
          subject.user == "myers" &&
          action.lookup("verb") == "start" &&
          /^plex-refresh@[0-9]+\.service$/.test(action.lookup("unit"))) {
        return polkit.Result.YES;
      }
    });
  '';

  assertions = [
    {
      assertion = pkgs.stdenv.hostPlatform.system == "x86_64-linux";
      message = "gir: modules/plex.nix pins the amd64 .deb; add the aarch64 branch before building elsewhere.";
    }
    {
      # Catches the overlay silently not applying -- e.g. if a future
      # `nixpkgs.pkgs` assignment in flake.nix bypasses nixpkgs.overlays. The
      # plex FHS userenv inherits its version from plexRaw.
      assertion = config.services.plex.package.version == version;
      message = "gir: plex must be pinned to ${version} (got ${config.services.plex.package.version}); nixpkgs' default is a downgrade from the running server.";
    }
  ];
}
