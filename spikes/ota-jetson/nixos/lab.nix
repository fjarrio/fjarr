# The lab's NixOS slot for the ZED Box Mini: what the Yocto image (../yocto/meta-fjarr-spike) gives
# a slot, for phase G's probe of path (i) from a Yocto slot. The root of the chain L4TLauncher booted,
# a trial that resets warm, the lab's identity and dead-man, and the applier with its units.
# spec: docs/32-fleet-ota.md#jetson-test-image (phase G; rules L2, L3); README.md, "G"
{ config, lib, pkgs, lab, modulesPath, ... }:

let
  version = "2.0";

  # The Yocto images' scripts without their FHS PATH line; the tools come from the store.
  fhsPath = "PATH=/usr/sbin:/usr/bin:/sbin:/bin\n";
  noFhs = name: file: path: let src = builtins.readFile file; in
    assert lib.hasInfix fhsPath src;
    pkgs.writeShellScript name (builtins.replaceStrings [ fhsPath ] [ path ] src);

  # /dev/fjarr/root: APP on chain A, APP_b on chain B, by BootChainOsCurrent: the Yocto initrd's
  # own script (fjarr-slot-root). It reads the variable whole: efivarfs files cannot seek.
  bootedSlotIs = noFhs "booted-slot-is" "${lab.slotRoot}/booted-slot-is"
    "PATH=${lib.makeBinPath [ pkgs.util-linux ]}\n";

  rebootRecovery = pkgs.writeShellScriptBin "reboot-recovery" ''
    exec ${pkgs.systemd}/bin/systemctl reboot --force --force --reboot-argument=forced-recovery
  '';

  deadman = pkgs.runCommand "fjarr-lab-deadman" { } ''
    install -D -m 0755 ${lab.rescue}/fjarr-lab-deadman $out/bin/fjarr-lab-deadman
    sed -i 's/fjarr-net-rescue: /fjarr-lab-deadman: /' $out/bin/fjarr-lab-deadman
    ! grep -q fjarr-net-rescue $out/bin/fjarr-lab-deadman
  '';

  # The applier, at the path the lab scripts call (/usr/lib/fjarr/applier).
  applierTools = with pkgs; [ bash coreutils gnused gnugrep gawk util-linux e2fsprogs efibootmgr
    systemd zstd nvidia-jetpack.l4t-tools ];
  applier = pkgs.runCommand "fjarr-applier" { nativeBuildInputs = [ pkgs.makeWrapper ]; } ''
    install -D -m 0755 ${lab.applier}/applier $out/lib/fjarr/applier
    # The target's bash: patchShebangs finds none in a cross build and leaves /bin/bash.
    sed -i '1s,^#!/bin/bash$,#!${pkgs.bash}/bin/bash,' $out/lib/fjarr/applier
    head -n 1 $out/lib/fjarr/applier | grep -qF '#!${pkgs.bash}/bin/bash'
    wrapProgram $out/lib/fjarr/applier --prefix PATH : ${lib.makeBinPath applierTools}
  '';
  health = noFhs "health-check" "${lab.base}/health-check" ""; # the unit's path gives the tools
in
{
  system.image.id = "fjarr";
  system.image.version = version;
  networking.hostName = "zedbox-mini-orin-nx16";

  # --- The slot's root, and a trial that cannot come up resets warm -------------------------------
  boot.initrd.systemd.enable = true;
  boot.initrd.services.udev.rules = ''
    ACTION=="remove", GOTO="fjarr_slot_root_end"
    SUBSYSTEM!="block", GOTO="fjarr_slot_root_end"
    ENV{DEVTYPE}!="partition", GOTO="fjarr_slot_root_end"
    ENV{ID_PART_ENTRY_NAME}=="APP|APP_b", PROGRAM=="${bootedSlotIs} $env{ID_PART_ENTRY_NAME}", SYMLINK+="fjarr/root"
    LABEL="fjarr_slot_root_end"
  '';
  boot.initrd.systemd.storePaths = [ bootedSlotIs "${pkgs.coreutils}/bin/sleep" ];
  fileSystems."/" = lib.mkForce {
    device = "/dev/fjarr/root";
    fsType = "ext4";
    options = [ "x-systemd.device-timeout=90s" ];
  };
  boot.kernelParams = [ "console=ttyTCU0,115200" "panic=10" ];
  # A root that never comes up resets warm, as a broken Yocto slot does (d3.sh badroot), so the
  # slot's retries run out and L4TLauncher falls back: emergency mode alone waits for a person and
  # keeps feeding the watchdog (phase G's first trial). The lab gets 30 s of the emergency shell on the
  # console first, to look (`systemctl stop fjarr-initrd-reset` keeps it).
  boot.initrd.systemd.emergencyAccess = true;
  boot.initrd.systemd.initrdBin = [ pkgs.util-linux ];
  boot.initrd.systemd.services.fjarr-initrd-reset = {
    description = "The root did not come up: reset warm in 30 s, so the slot's retries run out";
    wantedBy = [ "emergency.target" ];
    unitConfig.DefaultDependencies = false;
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.coreutils}/bin/sleep 30";
      ExecStartPost = "${config.boot.initrd.systemd.package}/bin/systemctl reboot --force";
    };
  };
  systemd.settings.Manager = {
    CrashReboot = true;
    RuntimeWatchdogSec = "30s";
    RebootWatchdogSec = "2min";
  };
  boot.initrd.systemd.settings.Manager.RuntimeWatchdogSec = "30s";

  # --- /data and the ESP, as on Yocto -------------------------------------------------------------
  fileSystems."/data" = {
    device = "/dev/disk/by-partlabel/fjarr-data";
    fsType = "ext4";
    options = [ "noatime" "nofail" "x-systemd.device-timeout=20s" ];
  };
  fileSystems."/boot/efi" = {
    device = "/dev/disk/by-partlabel/esp";
    fsType = "vfat";
    options = [ "noauto" "x-systemd.automount" "umask=0077" ];
  };

  # --- The lab's identity: the Yocto image's host keys and the lab key ----------------------------
  services.openssh = {
    enable = true;
    startWhenNeeded = true; # sshd.socket, which the health check waits for, as on Yocto
    hostKeys = [ ];
    settings = { PermitRootLogin = "prohibit-password"; PasswordAuthentication = false; KbdInteractiveAuthentication = false; };
    extraConfig = lib.concatMapStrings (t: "HostKey /etc/ssh/ssh_host_${t}_key\n") [ "ed25519" "ecdsa" "rsa" ];
  };
  environment.etc = lib.listToAttrs (lib.concatMap (t: [
    { name = "ssh/ssh_host_${t}_key"; value = { source = "${lab.id}/ssh/ssh_host_${t}_key"; mode = "0600"; }; }
    { name = "ssh/ssh_host_${t}_key.pub"; value = { source = "${lab.id}/ssh/ssh_host_${t}_key.pub"; mode = "0644"; }; }
  ]) [ "ed25519" "ecdsa" "rsa" ]) // {
    "fjarr/swu.crt".source = lab.swuCrt;
    # nvbootctrl's board record, which meta-tegra's setup-nv-boot-control writes at boot on Yocto;
    # jetpack-nixos has none. The lab box's values, read from its Yocto slot (2026-11-19).
    "nv_boot_control.conf".text = ''
      TNSPEC 3767-303-0000-C.1-1-0-zedbox-mini-orin-nx16-nvme0n1p1
      COMPATIBLE_SPEC 3767-000-0000--1--zedbox-mini-orin-nx16-
      TEGRA_BOOT_STORAGE nvme0n1
      TEGRA_CHIPID 0x23
      TEGRA_OTA_BOOT_DEVICE /dev/mtdblock0
      TEGRA_OTA_GPT_DEVICE /dev/mtdblock0
    '';
  };
  users.users.root.openssh.authorizedKeys.keyFiles = [ "${lab.id}/authorized_keys" ];
  services.getty.autologinUser = "root"; # lab only: the debug UART's console (uart-sh.sh)

  systemd.network.enable = true;
  networking.useDHCP = false;
  networking.useNetworkd = true;
  systemd.network.networks."50-wired" = {
    matchConfig = { Type = "ether"; Kind = "!*"; };
    networkConfig = { DHCP = "yes"; LLMNR = "no"; };
    dhcpV4Config.ClientIdentifier = "mac";
  };

  # --- The lab dead-man (L3): RCM after 20 minutes without operator contact -----------------------
  environment.systemPackages = [ rebootRecovery applier pkgs.nvidia-jetpack.l4t-tools pkgs.efibootmgr ];
  systemd.services.fjarr-lab-deadman = {
    description = "Fjarr lab dead-man: RCM after 20 minutes without operator contact";
    wantedBy = [ "sysinit.target" ];
    unitConfig = { DefaultDependencies = false; IgnoreOnIsolate = true; };
    path = [ rebootRecovery pkgs.coreutils pkgs.systemd ];
    serviceConfig = { ExecStart = "${deadman}/bin/fjarr-lab-deadman"; Restart = "always"; RestartSec = 5; };
  };

  # --- The applier and its units, the Yocto image's (../applier, fjarr-spike-base) ----------------
  systemd.tmpfiles.rules = [ "L+ /usr/lib/fjarr - - - - ${applier}/lib/fjarr" ];
  systemd.packages = [
    (pkgs.runCommand "fjarr-applier-units" { } ''
      mkdir -p $out/lib/systemd/system
      for u in fjarr-trial fjarr-bless fjarr-boot-verify; do
        sed "s,/usr/lib/fjarr/applier,${applier}/lib/fjarr/applier,g" ${lab.applier}/$u.service > $out/lib/systemd/system/$u.service
      done
    '')
  ];
  # jetpack-nixos's OTA variables (ota-setup-efivars): it deletes BootChainFwStatus, the record of
  # a failed capsule the applier reads, and rewrites TegraPlatformCompatSpec with its own board
  # name (p3509-a02-p3767-0000), which capsules are matched against, where the Yocto chain wrote
  # zedbox-mini-orin-nx16. The applier owns both; the slot leaves them as the firmware has them.
  systemd.services.setup-jetson-efi-variables.enable = false;
  systemd.services.fjarr-trial.wantedBy = [ "sysinit.target" ];
  systemd.services.fjarr-boot-verify.wantedBy = [ "multi-user.target" ];
  systemd.services.fjarr-health = {
    description = "Fjarr trial-boot health check (gates boot-complete.target)";
    after = [ "multi-user.target" "network-online.target" "sshd.service" ];
    wants = [ "network-online.target" ];
    before = [ "boot-complete.target" ];
    requiredBy = [ "boot-complete.target" ];
    unitConfig.OnFailure = "fjarr-mark-bad.service";
    path = with pkgs; [ bash coreutils iproute2 util-linux systemd ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; ExecStart = health; };
  };
  systemd.services.fjarr-mark-bad = {
    description = "This trial failed its health check: reboot; the trial's second boot rolls back";
    serviceConfig = { Type = "oneshot"; ExecStart = "${pkgs.systemd}/bin/systemctl reboot"; };
  };
  systemd.targets.boot-complete.unitConfig = { JobTimeoutSec = "15min"; JobTimeoutAction = "reboot-force"; };

  # --- The slot image: the root the applier writes to APP or APP_b -------------------------------
  # The system's closure in an ext4 labelled fjarr_<version> (mkswu.sh's label), with /boot/extlinux
  # for L4TLauncher. L4TLauncher opens every path from the partition's root, so the extlinux paths
  # are absolute (/boot/nixos/...), as the Yocto image's /boot/Image, not NixOS's ../nixos/.
  system.build.fjarrSlot = pkgs.callPackage "${modulesPath}/../lib/make-ext4-fs.nix" {
    storePaths = [ config.system.build.toplevel ];
    volumeLabel = "fjarr_${version}";
    populateImageCommands = ''
      mkdir -p ./files/boot ./files/data ./files/boot/efi
      ${config.boot.loader.generic-extlinux-compatible.populateCmd} -c ${config.system.build.toplevel} -d ./files/boot
      sed -i 's,\.\./nixos/,/boot/nixos/,g' ./files/boot/extlinux/extlinux.conf
      ! grep -q '\.\./' ./files/boot/extlinux/extlinux.conf
    '';
  };
}
