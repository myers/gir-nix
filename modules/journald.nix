# gir: journald retention (fluxing#186).
#
# On 2026-12-10 the system journal held only the last ~3h: no system@*.journal
# archive existed at all, so kernel and k3s history (the 2026-12-10 05:31Z k3s
# restart, the 2026-12-07..08 OOM kills) was gone. Disk was not the limit
# (285M on disk, 12G apparent, lz4 5.3x). The file count was:
#
#   - drawbar CI jobs run in user-namespaced pods (hostUsers: false), so every
#     job has its own host UID range (2^16-aligned, 1.8e9..4.2e9).
#   - Their test binaries crash on purpose (zarn, zpool, zfs, ...);
#     systemd-coredump logs each crash with the crashing process's UID, about
#     3,000 a day.
#   - With the default SplitMode=uid, journald gives every such UID its own
#     user-<uid>.journal, an active file of 8 MiB (apparent) that is never
#     archived and so never vacuumed: 1,420 of them, dating back to 2026-10-23.
#   - SystemMaxFiles defaults to 100 and journald enforces it by deleting
#     ARCHIVED files only (journald.conf(5)). With >100 active user files,
#     every system archive is deleted the moment it is rotated, so the system
#     journal reaches back only to the last rotation.
#
# SplitMode=none sends everything to system.journal. Per-user read access is
# moot on this host: myers reads the system journal through group membership.
# The user-<uid>.journal files already on disk are not removed by this change;
# they stay active until deleted by hand (see fluxing#186).
#
# SystemMaxUse pins the default the host computes today (10% of
# rpool/nixos/log, capped at 4G), so it no longer moves with the dataset's
# reported size. On 2026-12-10 the journal took ~20k entries/h (~8 MB/h
# apparent; Plex debug 78% of lines until plex.nix's LogLevelMax lands), which
# 4G holds for weeks.
#
# Retention (Myers, 2026-12-10): keep a month, oldest deleted first. With
# SplitMode=none, vacuum removes the oldest archives first; MaxRetentionSec
# drops anything past a month. SystemMaxUse is raised to 20G so a month fits
# with the coredump records merged in (~12G apparent over 2026-10-23..12-10,
# lz4 ~5x on rpool/nixos/log, 427G free there); the size cap is a backstop,
# the month is the intended limit.
{ ... }:

{
  services.journald.settings.Journal = {
    SplitMode = "none";
    SystemMaxUse = "20G";
    MaxRetentionSec = "1month";
  };
}
