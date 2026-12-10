# Host configuration for gir. The boot half is ticket 12's skeleton; the service
# modules are ticket 24's port. Each module owns one area and nothing else:
# storage.nix owns every fileSystems entry outside this file, users.nix owns the
# accounts, and the three hand-written units have no upstream NixOS module.
{ lib, pkgs, ... }:

{
  imports = [
    ../../modules/storage.nix
    ../../modules/users.nix
    ../../modules/hygiene.nix
    ../../modules/basic.nix
    ../../modules/postgresql.nix
    ../../modules/plex.nix
    ../../modules/journald.nix
    ../../modules/netconsole.nix
    ../../modules/kdump.nix
    ../../modules/ipmievd.nix
    ../../modules/samba.nix
    ../../modules/nut.nix
    ../../modules/ssh.nix
    ../../modules/libvirt.nix
    ../../modules/monitoring.nix
    ../../modules/sanoid.nix
    ../../modules/syncoid.nix
    ../../modules/offsite-alarm.nix
    ../../modules/duplicity.nix
    ../../modules/sysctl.nix
    ../../modules/networking.nix
    ../../modules/zfs-maintenance.nix
    ../../modules/zfs-debuginfo.nix
    ../../modules/vmcore-tools.nix
    ../../modules/syncthing.nix
    ../../modules/sysstat.nix
    ../../modules/locate.nix
    ../../modules/postfix.nix
    ../../modules/docker.nix
  ];

  networking.hostName = "gir";
  networking.hostId = "375d89cc";

  # Ticket 02: pin, do not compute.
  boot.kernelPackages = pkgs.linuxPackages_6_18;
  boot.supportedFilesystems = [ "zfs" ];
  boot.zfs.package = pkgs.zfs_2_3;
  boot.zfs.devNodes = "/dev/disk/by-id";
  # hostId matches Ubuntu's, so a clean import never needs -f; the 26.11 default.
  boot.zfs.forceImportRoot = false;

  # Ticket 06: systemd-boot on ESP #2. NixOS never writes NVRAM (canTouchEfiVariables
  # below); entries and BootOrder are set by hand with efibootmgr.
  boot.loader.systemd-boot = {
    enable = true;
    configurationLimit = 5;
    editor = false;
    # ESP #1 mirrors ESP #2 (2026-10-05, after Ubuntu's ESP was retired), so a dead PNY
    # still leaves a bootable ESP; its NVRAM entry is second in BootOrder. Copied on
    # every bootloader install. vfat: -rt, no owners or perms. The random seed is
    # left out so two ESPs never hand out the same seed. A missing mirror (dead disk,
    # nofail mount) warns and does not fail the switch.
    extraInstallCommands = ''
      if ${pkgs.util-linux}/bin/mountpoint -q /boot-mirror; then
        ${pkgs.rsync}/bin/rsync -rt --delete --modify-window=2 \
          --exclude=/loader/random-seed /boot/ /boot-mirror/
      else
        echo "warning: /boot-mirror (ESP #1) is not mounted; mirror not updated" >&2
      fi
    '';
  };
  boot.loader.timeout = 5;
  boot.loader.efi.canTouchEfiVariables = false;

  # A failed stage 1 drops to emergency.target; without this the console only says
  # "Cannot open access to console, the root account is locked" and Enter re-runs
  # initrd.target (2026-09-23, 5 h in the crash kernel). Passwordless is deliberate:
  # the console is physical or BMC KVM, and either can already boot a USB stick.
  # The kdump crash kernel never waits here: it panics and reboots (kdump.nix).
  boot.initrd.systemd.emergencyAccess = true;

  # Ticket 07: NixOS's own tree, all legacy mountpoints.
  fileSystems."/" = {
    device = "rpool/nixos/root";
    fsType = "zfs";
  };
  fileSystems."/nix" = {
    device = "rpool/nixos/nix";
    fsType = "zfs";
    neededForBoot = true;
  };
  fileSystems."/var/log" = {
    device = "rpool/nixos/log";
    fsType = "zfs";
    neededForBoot = true;
  };
  fileSystems."/boot" = {
    device = "/dev/disk/by-uuid/9E8F-2366";
    fsType = "vfat";
    options = [ "umask=0077" ];
  };
  # ESP #1, the mirror of /boot (see extraInstallCommands). By PARTUUID: the partition
  # predates the 2026-10-05 reformat, the filesystem UUID does not. nofail: losing this
  # disk must never stop a boot from ESP #2.
  fileSystems."/boot-mirror" = {
    device = "/dev/disk/by-partuuid/a0a626b0-eeef-420b-8e3a-3c9c2633cfcc";
    fsType = "vfat";
    options = [ "umask=0077" "nofail" "x-systemd.device-timeout=10s" ];
  };

  # Pinned to the 1.36 minor (nixpkgs' k3s_1_36); patch bumps ride nixpkgs bumps.
  # k3s-guard.nix enforces the minor: moving to 1.37 is a deliberate, separate hop.
  services.k3s = {
    enable = true;
    package = pkgs.k3s_1_36;
  };

  # Kubernetes 1.35 turned on KubeletEnsureSecretPulledImages: a pod must prove it holds
  # pull credentials for a private image another pod pulled with a secret, even under
  # IfNotPresent. Drawbar job pods run the controller's private image (setup-shim) with
  # no pull secret on purpose, and gt refuses anonymous token requests, so every job
  # failed ErrImagePull after the 1.35 upgrade (2026-11-05). This exempts only the
  # drawbar image. It matches only from 1.36: 1.35.8 compares the full repo:tag@digest
  # string against the entry, 1.36 trims tag and digest first (per the fluxing session's
  # reading of pkg/kubelet/images/pullmanager). Same setting as hedgehog (3958026).
  # k3s reads kubelet.conf.d at start. JSON is valid YAML, so it fits tmpfiles' one line.
  systemd.tmpfiles.rules = [
    "d /var/lib/rancher/k3s/agent/etc/kubelet.conf.d 0755 root root -"
    ''f+ /var/lib/rancher/k3s/agent/etc/kubelet.conf.d/50-drawbar-image-allowlist.conf 0644 root root - {"apiVersion":"kubelet.config.k8s.io/v1beta1","kind":"KubeletConfiguration","imagePullCredentialsVerificationPolicy":"NeverVerifyAllowlistedImages","preloadedImagesVerificationAllowlist":["gt.monoloco.net/chaos-inc/drawbar"]}''
  ];

  # Ticket 01 §1.2: Ubuntu ran `k3s server` with ZERO CLI flags -- /etc/rancher/k3s/
  # config.yaml (271 B) was the entire configuration surface, and it did not come
  # across. k3s reads this path by default, so writing the files is the whole port;
  # no extraFlags are needed.
  #
  # What its absence cost on the first NixOS boot (2026-09-20), all of it live:
  #   * node-ip     -- eno1 carries BOTH 192.168.42.8 and 192.168.69.1, and k3s chose
  #                    192.168.69.1 for the node InternalIP. Ubuntu pinned .42.8.
  #   * max-pods    -- fell back to the kubelet default of 110 with 119 pods already
  #                    scheduled on the node, so the node was over its own capacity.
  #   * disable     -- k3s redeployed its bundled traefik into kube-system, which
  #                    crash-looped on missing CRDs. The real traefik is Flux-managed
  #                    in the `traefik` namespace and was running the whole time.
  #   * audit-*     -- kube-apiserver audit logging silently stopped.
  environment.etc."rancher/k3s/config.yaml" = {
    mode = "0600";
    text = ''
      node-ip: 192.168.42.8
      disable:
        - traefik
      kubelet-arg:
        - "max-pods=250"
        # Memory fence, 2026-09-29. Until now kubepods.slice memory.max was all
        # of RAM (132478873600), so a pod surge pushed the host into global
        # direct reclaim. That is the state in which gir's ZFS ARC hash-lock and
        # kernfs hangs happen (~/p/gir/gir-kernfs-hang-session-outcome-20260929.md).
        # Before the 09-29 hang, uncapped Woodpecker zarn builds churned 45 GB of
        # page cache and 9 GB of dirty mmap pages on ZFS. The kubelet takes
        # enforce-node-allocatable=pods by default, so this sets
        # kubepods.slice memory.max to 123.4 - 48 = ~75 GiB. Pods over it are
        # reclaimed or OOM-killed inside their own cgroup, and the host keeps
        # its memory.
        # The 48 GiB left for the host: ARC 24 GiB (sysctl.nix) + coding-hive VM
        # 16 GiB (currentMemory; its balloon max is 64 GiB, so raise this if it
        # is ever grown) + ~8 GiB for host services (postgresql, plex, samba,
        # k3s itself) and kernel slab.
        # Read only at kubelet start: `systemctl restart k3s` after a switch
        # (KillMode=process, pods keep running).
        - "system-reserved=memory=48Gi"
      # Leader election, 2026-12-10 (iss k3s-lease-tolerance, ~/p/gir/2026-08-10-gir-
      # lockups/2026-12-10-io-pauses/). The defaults (lease 15s, renew 10s, retry 2s)
      # make a controller give up after 10 s of failed lease writes. The kine/sqlite
      # datastore on rpool stalls 10-30 s while rpool writes out 0.5-1.7 GB txgs at
      # ~100 MB/s; at 00:31:28 on 12-10 that took k3s down (inactive, restarted 26 s
      # later), with every controller pod. A single node has nobody to fail over to,
      # so a long lease costs nothing. 60/40/5 rides out the worst stall measured
      # (30.3 s on 12-08). It does not fix the stalls: moving kine off rpool does.
      kube-controller-manager-arg:
        - leader-elect-lease-duration=60s
        - leader-elect-renew-deadline=40s
        - leader-elect-retry-period=5s
      kube-scheduler-arg:
        - leader-elect-lease-duration=60s
        - leader-elect-renew-deadline=40s
        - leader-elect-retry-period=5s
      kube-cloud-controller-manager-arg:
        - leader-elect-lease-duration=60s
        - leader-elect-renew-deadline=40s
        - leader-elect-retry-period=5s
      kube-apiserver-arg:
        - audit-policy-file=/etc/rancher/k3s/audit-policy.yaml
        - audit-log-path=/var/log/k3s-audit.log
        - audit-log-maxage=30
        - audit-log-maxbackup=10
        - audit-log-maxsize=100
    '';
  };

  # Referenced by the audit-policy-file arg above. The apiserver will not start if it
  # is missing, so it is inlined here rather than carried as a file to copy.
  # Verbatim from Ubuntu (219 B, sha256:2e3137df...c08a96).
  environment.etc."rancher/k3s/audit-policy.yaml" = {
    mode = "0600";
    text = ''
      apiVersion: audit.k8s.io/v1
      kind: Policy
      omitStages:
        - RequestReceived
      rules:
        - level: Metadata
          verbs: ["create", "update", "delete"]
          resources:
            - group: ""
              resources: ["pods"]
        - level: None
    '';
  };

  # k3s reads /proc/net/route once at startup and exits fatally if there is no default
  # route. On the first NixOS boot (2026-09-20 12:42) libvirt attached macvtap0 to eno1
  # while k3s was starting; the attach bounces the 10G link's carrier, systemd-networkd
  # logged "eno1: DHCP lease lost", and the route was gone for seven seconds. k3s's three
  # default restarts are immediate, so all three landed inside that window and the unit
  # died of start-limit-hit with the network perfectly healthy a moment later.
  #
  # Ordering k3s after libvirt-guests.service would close this exact race but makes a
  # hang in guest resume block the cluster. Backing the restarts off instead costs a
  # slower recovery and fixes the whole class: any transient loss of the default route,
  # from any cause, is now ridden out rather than fatal. Ten tries at 15s covers ~150s.
  systemd.services.k3s = {
    serviceConfig.RestartSec = lib.mkForce "15s";
    startLimitIntervalSec = 300;
    startLimitBurst = 10;

    # 2026-12-10 (~/p/gir/2026-12-10-log-review/README.md): the kubelet logs
    # "Eviction manager: no observation found for eviction signal"
    # signal="containerfs.inodesFree" twice per eviction pass, ~17k lines a day,
    # at Info so no -v level silences it. UpdateContainerFsThresholds always
    # derives a containerfs.inodesFree threshold; with no inode threshold
    # configured (k3s sets only imagefs/nodefs.available 5%) it is a zero value
    # that can never fire. The ZFS-backed image fs reports no inode counts, so the
    # lookup misses on every pass. Dropping the line here changes no eviction.
    serviceConfig.LogFilterPatterns = "~no observation found for eviction signal";
  };

  # Window B (ticket 23) boots this entry FIRST: everything that can write to a shared
  # dataset or bring up 126 pods is off, so the first NixOS boot proves only the things
  # that must be true before anything else can be trusted — stage-1 mounts, the secrets
  # dataset, console login, network identity, netconsole and kdump.
  #
  # systemd-boot shows it as a separate entry ("NixOS - staged"). It exists because
  # boot.loader.systemd-boot.editor = false, so kernel params cannot be edited at the
  # menu. Reboot into the default entry to advance; nothing here persists.
  specialisation.staged.configuration = {
    # It differs ONLY in what starts at boot -- not in the configuration itself.
    # Disabling the services instead (services.k3s.enable = false, etc.) drops their
    # accounts and ids too, which breaks libvirt.nix's assertion that qemu keeps
    # Ubuntu's 64055:109, and would mean the staged boot proves a DIFFERENT system
    # from the one you are about to run. wantedBy = [] keeps every unit, account and
    # id identical and simply does not pull them into multi-user.target.
    systemd.services.k3s.wantedBy = lib.mkForce [ ];
    systemd.services.postgresql.wantedBy = lib.mkForce [ ];
    systemd.services.plex.wantedBy = lib.mkForce [ ];
    systemd.services.samba-smbd.wantedBy = lib.mkForce [ ];
    systemd.services.samba-nmbd.wantedBy = lib.mkForce [ ];
    systemd.services.libvirtd.wantedBy = lib.mkForce [ ];
    # libvirtd is socket-activated, so the sockets have to go too or the first
    # virsh call starts it anyway.
    systemd.sockets.libvirtd.wantedBy = lib.mkForce [ ];
    systemd.sockets.libvirtd-ro.wantedBy = lib.mkForce [ ];
    systemd.sockets.libvirtd-admin.wantedBy = lib.mkForce [ ];
    systemd.services.coding-hive-net.wantedBy = lib.mkForce [ ];
  };

  system.stateVersion = "26.05";
}
