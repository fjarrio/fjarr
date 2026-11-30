# ota-jetson — M8 slice 8.0 on the lab's ZED Box Mini

Spike code for the Jetson half of slice 8.0,
[docs/32#jetson-test-image](../../docs/32-fleet-ota.md#jetson-test-image): the Yocto and NixOS
recipes' A/B layout, applier, rescues and capsules, tested on the lab's ZED Box Mini (Orin NX
16 GB, NVMe) before either recipe is built. The spec states the phases (A to G) and the lab safety
rules L1 to L8; this directory holds the tools and procedures. Recipes are productised later;
nothing here ships.

| Path | What |
|---|---|
| `lib/` | `lab.sh`, the helpers every lab script sources: the lab lock, the nightly window and the hard stop, the plug, the box found by its MAC, RCM, the box's USB kept away from the mini-PC's desktop, the redaction of results; `mb1bct.sh`, NVIDIA's QSPI fix in a QSPI dump; `selftest.sh` ([lib/README.md](lib/README.md)) |
| `probe.sh` | B1: a read-only state dump of the box |
| `probe-host.sh` | B2: a read-only look at the mini-PC as the box's flashing host |
| `backup.sh` | B3: the online backup of the box, its checksums and an encrypted second copy |
| `rcm.sh` | B4: RCM round trips, entered by software and left by a power cycle |
| `shelly.sh` | B5: the box's plug, rule L8 |
| `b6.sh` | B6: the one-shot boot tests through `BootNext` (T2, T5, T4, T6, T3), the network rescue's start and stop, the USB serial console ([below](#b6-one-shot-boot-tests)) |
| `button.sh` | C: RCM by the front panel's buttons, with a person at the box (Q4) |
| `c1-backup.sh` | C1: NVIDIA's full backup over RCM, run on the mini-PC; `pull` copies it to `.lab/factory-36.4.4/` |
| `c2-restore.sh` | C2: NVIDIA's restore of that backup, NVMe and QSPI, only with a person at the box (Q4); the box's fingerprint before and after |
| `d0-rcmboot.sh` | D0: the Yocto image's firmware and flash initrd booted from RAM over RCM, writing nothing; `D0_DTB` swaps the device tree for one run; the box's console (debug UART, header pins 9 and 10) goes to `.lab/logs/` |
| `d1-flash.sh` | D1: the first Fjarr flash, meta-tegra's `initrd-flash` run natively on the mini-PC (QSPI and NVMe), with a person at the box (Q4); then the Fjarr image's state and its RCM round trip (L3) |
| `d2.sh` | D2: NVIDIA's A/B semantics measured on the Fjarr image, and D2b's watchdog and panic resets ([below](#d2-nvidias-ab-semantics-on-the-fjarr-image-d2sh)) |
| `mkswu.sh` | the signed SWUpdate package of one slot image, the applier's release directory; with `MKSWU_CAP`, its capsule too, checked by `capsule-check.py` |
| `capsule-check.py`, `test-capsule-check.py` | L4 for a capsule: each image in it byte-identical to what a flash wrote (`.lab/d1/flashed-*`, kept by `d1-flash.sh`); its off-box tests |
| `d3.sh` | D3: the applier's rehearsal on the box, without a capsule ([below](#d3-the-appliers-rehearsal-on-the-box-d3sh)) |
| `d4.sh` | D4: a trial kernel that hangs before userspace, and the way out without the button ([below](#d4-a-trial-kernel-that-hangs-before-userspace-d4sh)) |
| `e5-break-capsule.py` | E5's broken capsule: one byte flipped in one image of a good capsule, nothing else changed (the one exception to L4) |
| `uart-sh.sh` | one command on the box through its console, when its network fails ([below](#the-boxs-console-uart-shsh)) |
| `e-capsule.sh` | E1–E5: the capsule as the slot switch, rolled back with the slot, and the applier's refusals ([below](#e-the-bootloader-capsule-e-capsulesh)) |
| `f-powercut.sh` | F: power cuts through the plug during an update ([below](#f-power-cuts-through-the-plug-f-powercutsh)) |
| `nix-run.sh`, `nixos/` | G: NixOS from a slot, built with jetpack-nixos ([below](#g-nixos-from-a-slot-nixos-nix-runsh)) |
| `results/` | committed measurements, identifiers redacted ([results/README.md](results/README.md)) |
| `applier/` | the Jetson applier: the x86 applier's verbs on NVIDIA's boot state |
| `board/` | the board package: Fjarr's bootloader files, carrier device tree and Stereolabs' pin |
| `flash/` | flashing from the mini-PC: NVIDIA's tools in a container, backup and restore |
| `rescue/` | the network rescue the mini-PC serves to the box |
| `yocto/` | the Yocto test image, built with kas |
| `.lab/`, `out/` | gitignored: lab settings, logs, raw dumps, backups and keys; downloads and builds |

## Where the scripts run, and the lab lock (L1)

The scripts here run on the **operator's workstation**: the repository, `results/`, the backups
in `.lab/`, the plug's password and the ssh keys to the box live there. They reach the box and the
mini-PC over ssh and the plug over HTTP. The mini-PC is the lab's fixed point: it holds the USB
cable to the box's recovery port, the lab lock, and soon the flashing and the network rescue.

The lock is a `flock` on `/run/lock/fjarr-zedbox.lock` **on the mini-PC**, held for a script's whole
run by `lab_init`, before anything touches the box, its plug or RCM:

- **From the workstation**, one ssh session to the mini-PC takes the flock and holds it until the
  script exits. Before every action that changes the box, its plug or RCM (a reboot, a power cut),
  `lab_lock_check` sends a ping through that session and must get the answer back, so a lost
  session (the network, a reboot of the mini-PC) stops the script before its next action instead of
  letting it go on unlocked. The same session answers the script's questions about the mini-PC's
  USB, so polling the box in RCM needs no new logins there and every answer proves the lock too.
  The session ends with the script, also when the script is killed: its input closes and the shell
  holding the lock exits. A network outage leaves the mini-PC's side holding the lock until TCP
  gives up, up to about two hours, which only makes other runs wait; a refused run names the
  holder, and once that run is surely gone, killing the named process on the mini-PC frees the
  lock.
- **On the mini-PC itself** (the flashing scripts must run there, at the USB cable), the same
  `lab_init` takes the flock on a descriptor of the script, inherited by its children, so the lock
  lasts until the last of them exits.

Running everything on the mini-PC instead would make the lock trivial, but would put the plug's
password and the box's keys on a shared machine and the results on the wrong one; the library
serves both places, so a script runs wherever it must. Both forms use the same file, so they
exclude each other. The lock session also checks that the two machines' clocks agree within two
minutes.

**Time (L1).** A run is refused between 00:00 and 06:30 Europe/Stockholm: the nightly runner's
window, 00:00 to 06:00, and the 30 min `fjarr-lab` gives a job still running at its end
(`GRACE_MIN`, `LAB_WINDOW_END_M`). After taking the lock, a run also reads `fjarr-lab status` on
the mini-PC (read only) and refuses while the runner is anything but offline. Every run also ends by a **hard stop at 23:00**, an hour before the window
(`LAB_DEADLINE_MARGIN`): `lab_init` refuses a run whose stated worst case would pass it, and
`lab_need` refuses each action whose own worst case would (a power cycle, a trip through RCM, the
backup's stream and copy, which also run under a time limit that ends them by then). Worst cases
come from the timeouts the code uses, and every remote command has a time limit.

**When the mini-PC is reserved** (`sudo fjarr-lab reserve` there: the CI runner stays offline,
nightly window included, until `fjarr-lab release`), nothing shares it with the lab scripts, and a
run may lift L1's window and hard stop with `LAB_WINDOW_END_M=0 LAB_DEADLINE_MARGIN=0` (only
midnight stays a stop). The defaults stay as they are, for the times the runner is on its schedule.
Phase C ran that way on 2026-10-20.

## The mini-PC's desktop

The mini-PC is also the M3 desktop test machine. Each boot of the box shows its USB device there:
on the stock image a drive (`L4T-README`, which GNOME mounts into the desktop user's session when
automount is on), two network interfaces (RNDIS and NCM, `192.168.55.100` by DHCP from the box)
and a serial tty. So anything that makes the box appear again on the mini-PC's USB (a power cycle,
a reboot into RCM) needs **a person's choice first** (`lab_desktop_guard`), made with whoever
uses that desktop; with neither setting below the script refuses:

- `LAB_DESKTOP_ISOLATE=1` **isolates the box's USB controller on the mini-PC**:
  `authorized_default` 0 on that controller's root hubs and the box deauthorized, so no driver
  binds to it, while sysfs and `lsusb` still list it by its IDs, which is all the lab reads. The
  first isolation also takes away the `L4T-README` drive and the `192.168.55.100` interface the
  desktop has from the box now. It refuses when anything else is plugged into that controller.
  With the box showing nothing on USB (off, or in a reboot), the controller named by
  `LAB_USB_CTL` (`0000:01:00.0`, from B2) is isolated.
- `LAB_DESKTOP_OK=1` lets the desktop see the box come and go; flashing will need it, since
  NVIDIA's tools talk to the box over that USB.

The isolation is lifted only when the box is on USB and deauthorized: a box still booting (just
powered on, in a reboot, out of RCM) would otherwise enumerate authorized seconds after the lift,
in front of the desktop. So a run that ends before the box is back (`shelly.sh cycle` ends 5 s
after power on; an `rcm.sh` stop mid-trip) leaves the isolation and its restore file in place, and
says so; the next run that takes the lock lifts it once the box is back, and a reboot of the
mini-PC clears it. A controller with nothing else on it loses nothing meanwhile; the box itself
stays deauthorized until its next boot shows it to the mini-PC.

Reading GNOME's automount setting (`probe-host.sh`, `rcm.sh --check`) runs `gsettings get` as
the desktop user through `sudo -u`: read only, but the one place the scripts act as that account.

## Setup

- `.lab/lab.env`, gitignored, holds the box's Ethernet MAC: `LAB_BOX_MAC=xx:xx:xx:xx:xx:xx` (a unique
  ID, so never in the repo). The other `LAB_*` settings default to the lab
  ([lib/README.md](lib/README.md)); `rescue/` keeps its own copy of the MAC.
- The plug's password in `~/.config/fjarr/shelly-zedbox.pass`. A run reads it into its own shell and
  hands it to curl as its configuration on standard input; it is never in another file, on a command
  line or in a log.
- The backup copy's key in `~/.config/fjarr/zedbox-backup.key` (mode 600, or `LAB_BACKUP_KEY`),
  made by the first `backup.sh` run. **Keep a copy of it off the workstation**: without it the second copy cannot be
  read. The encrypted mirror records the key's SHA-256 (`.lab/zedbox-backup.enc/.keyid`), and a
  run with another key, or with no key file while the mirror holds ciphertexts, stops instead of
  making a second key.
- ssh keys: `user@` the box (passwordless sudo, the stock image) and `robot@192.168.10.108` (the
  mini-PC, passwordless sudo). The box's host key is pinned in `.lab/known_hosts` under the alias
  `zedbox`, whatever address the box has, and an unknown key is refused
  (`StrictHostKeyChecking=yes`). The first contact with a new image is explicit:
  `LAB_PIN_HOSTKEY=1` records its key, under `LAB_BOX_HOSTKEY_ALIAS` (and `LAB_BOX_USER` if it has
  no `user`).

## Running

```bash
spikes/ota-jetson/lib/selftest.sh          # offline: the library against a mock plug and a fake USB
spikes/ota-jetson/probe.sh [label]         # B1, read only, ~10 s: results/<date>-probe-<label>.txt
spikes/ota-jetson/probe-host.sh            # B2, read only, ~70 s: results/<date>-probe-host.txt
spikes/ota-jetson/backup.sh [--no-app] [--no-copy]  # B3, read only on the box; see below
spikes/ota-jetson/rcm.sh --check           # B4's checks and the slot state, then stop
spikes/ota-jetson/rcm.sh [N]               # B4: N round trips (5), a few min each; 31 min at worst each, 2 h 44 min for five with the margin
spikes/ota-jetson/shelly.sh [show|apply]   # B5: the plug's settings; apply sets L8's
spikes/ota-jetson/shelly.sh cycle          # power cycle a box in RCM (or off) through its plug
spikes/ota-jetson/b6.sh check              # B6's preconditions, read only
spikes/ota-jetson/b6.sh t2|net-up|t5|t4|t6|t3|clean|net-down   # B6 in this order; see below
spikes/ota-jetson/lib/mb1bct.sh refs       # reference MB1 BCTs (Docker), then: check <QSPI dump>
```

`backup.sh` with APP reads about 31 GB: the APP stream is up to 1.75 h at the paced 5 MB/s, and
the second copy (the encrypted mirror, old backup plus APP, about 35 GB) another 1.75 h at the
same pace, about 4 h in all with the checks; `--no-copy` leaves the copy for later. The copy goes
from the workstation to the mini-PC over the workstation's Wi-Fi uplink, which measured about
25 kB/s on 2026-10-17 (1 MB in 39 s; downloads 1 MB/s): at that rate even the 122 MB without APP
does not finish, so the copy waits for a better link or another destination (`LAB_BACKUP_COPY`).

| Script | Changes | Writes |
|---|---|---|
| `probe.sh` | nothing: `sudo` reads only, the ESPs are listed from the raw partitions (`fsck.vfat -n`), no bus is probed, `/dev/watchdog` is never opened | `.lab/probe/<time>-<label>/`, `results/<date>-probe-<label>.txt` |
| `probe-host.sh` | nothing: listens 60 s for DHCP and PXE traffic, sends nothing (nmap's DHCP discover only if nmap is installed); reads GNOME's settings as the desktop's user. Takes no lock: it touches neither the box, its plug nor RCM | `.lab/probe/<time>-host/`, `results/<date>-probe-host.txt` |
| `backup.sh` | nothing on the box but sgdisk's GPT backup in `/dev/shm`, deleted; the QSPI is read with `dd` only, and only when `/proc/mtd` shows it. The APP stream and the copy are paced to 5 MB/s (`LAB_BACKUP_RATE`) to spare the shared Wi-Fi | `.lab/zedbox-backup/<date>/`, `SHA256SUMS`, `SHA256SUMS.verified`, the encrypted mirror `.lab/zedbox-backup.enc/`, `~/fjarr-zedbox-backup.enc` on the mini-PC, `results/<date>-backup.txt` |
| `rcm.sh` | reboots the box into RCM, power cycles it through the plug; needs `LAB_DESKTOP_ISOLATE=1` or `LAB_DESKTOP_OK=1` (see above). Refuses without a verified backup (B3 before B4) | `results/<date>-rcm.csv` |
| `shelly.sh apply` | the plug's `initial_state` and auto-on and auto-off timers, never its output | `results/<date>-shelly.txt` |
| `shelly.sh cycle` | the box's power: off for 10 s, back on by the plug's own timer; only a box in RCM or showing nothing on USB, unless `--running`; needs the desktop choice like `rcm.sh` | the log only |
| `b6.sh check` | nothing: reads the box (its boot state, entries, ESP listing by `fsck.vfat -n`, `recovery` and `recovery-dtb` hashed against the backup), the mini-PC and the plug | the log only |
| `b6.sh t2`, `t5`, `t4`, `t6`, `t3`, `serial`, `clean` | the box: `BootNext`, reboots, power cycles and RCM; T4 a boot entry and `APP:/ota_work/`; T6 `recovery` and `recovery-dtb` (restored); T3 a systemd drop-in, sysctls and two panics; `clean` takes away what T4 and T3 left. Each needs the desktop choice like `rcm.sh` | `results/<date>-b6.csv`, `results/<date>-b6-<test>.txt`, `.lab/b6/` |
| `b6.sh net-up`, `net-down` | the mini-PC: `rescue/net-rescue.sh` and its undo (dnsmasq for the box's MAC, two units, ufw rules), the files in `~/fjarr-net-rescue/` | the log only |

When a script stops (L7), its log is `.lab/logs/<date>-<name>.log`; `rcm.sh` also writes the box's
slot state to `.lab/state/` when the box answers, and `probe.sh` then records the rest. If
`rcm.sh` stops with the box in RCM (`lsusb -d 0955:7323` on the mini-PC), a power cycle brings it
back to the stock image: `shelly.sh cycle`, with the desktop choice above.

## The lab safety rules

The rules L1 to L8 are in
[docs/32, the Jetson test image](../../docs/32-fleet-ota.md#jetson-test-image) ("Lab safety
rules"). What the scripts here do for each:

| Rule | Here |
|---|---|
| L1 | `lab_init`: the lock for the whole run, the refusal 00:00 to 06:30 (the window and its grace), a runner that is not offline, and of runs that would pass the hard stop at 23:00; `lab_need` before each action with a worst case |
| L2 | `lab_plug_check` (the plug answers), `lab_find_box` (the box by its MAC, its host key pinned), `lab_backup_check` (the checksum list `backup.sh` verified; `rcm.sh` requires it). `b6.sh` is the only script that writes the NVMe or the UEFI variables, and checks all four before each test that does, the network rescue serving (`net-rescue.sh --status`, this image, the box's MAC) from T5 on (`t6 --restore` included). T2 is the one exception, stated in docs/32: its `BootNext` writes, to entries already in `BootOrder`, come before the network rescue is proven, since its PXE step must find no server |
| L3 | `rcm.sh` is the round trip each Fjarr Linux must pass (`d1-flash.sh` runs it on the Fjarr image it wrote, and refuses an image without the dead-man); `lab_deadman_touch` keeps a Fjarr image's dead-man quiet |
| L4 | `d1-flash.sh` writes only a package `d0-rcmboot.sh` booted from RAM as built (`.lab/d0/passed`), and only with a person at the box (Q4); `c2-restore.sh` writes back the factory QSPI, also under Q4; `backup.sh` only reads it, and only when Linux shows it |
| L5 | `rcm.sh` refuses to reboot a box with `BootNext` set, `b6.sh` also with `BootChainFwNext` or `BootChainFwStatus` set; `b6.sh` sets `BootNext` only just before its own reboot, reads it back, and checks after the boot that it was consumed. Every test starts with it absent and only `b6.sh` sets it, so every stop, signal (`INT`, `TERM`, `HUP`) or failed command removes a `BootNext` it finds on whatever answers on the box's MAC (`efibootmgr -N`, or through efivarfs in a rescue), reads it back and logs it; when nothing answers, the log says it may still be set. Nothing here writes `BOOTAA64.efi` or a capsule |
| L6 | each RCM round trip ends in a power cycle, a cold boot, and the stock image verifies every boot (`nv-l4t-bootloader-config` runs `nvbootctrl verify`); `rcm.sh` waits for the box to finish starting before each trip. `b6.sh` counts its warm resets in `.lab/b6/warm-resets`, zeroes the count only on a boot the verifier verified (its unit succeeded and logged the verify), and refuses a third; before each warm reset it also reads L4TLauncher's own count in the PMC (`rootfs_sr_magic`, `rootfs_retry_count_a`) and refuses while the register carries its magic (`0xFACE`) with a count below 2; the CSV's `pmc_before` records both |
| L7 | every script stops at the first unexpected state and records what it saw; `rcm.sh`'s one extra power cycle, only for a box that shows nothing at all, is its only retry, and it stops after it either way; `b6.sh` does the same with no second cycle anywhere: a boot that shows nothing, and a stop in the stock recovery (no dead-man, no way to RCM), get exactly one power cycle back to the stock system, and nothing answering after it stops the run (`not-back`) |
| L8 | `shelly.sh apply`. The power cycle's off command carries the plug's one-shot `toggle_after`, so the plug switches itself back on if the script or the network dies; that is not one of the configured timers L8 forbids |

## B6: one-shot boot tests

`b6.sh` runs phase B6 of
[docs/32](../../docs/32-fleet-ota.md#jetson-test-image) on the stock box, the first phase that
writes to it: boot entries, `BootNext`, a safety script on `APP`, the `recovery` partition (backed
up, and only with A5's image), and the network rescue on the mini-PC. Nothing in it writes the QSPI
or stages a capsule (L4: those wait for Q4). The tests run in the plan's order, each refusing until
the one before it passed (`.lab/b6/<test>.pass`):

```bash
LAB_DESKTOP_OK=1 spikes/ota-jetson/b6.sh check     # read only: every precondition below
LAB_DESKTOP_OK=1 spikes/ota-jetson/b6.sh t2        # BootNext, with no rescue server
LAB_DESKTOP_OK=1 spikes/ota-jetson/b6.sh net-up    # the network rescue serves from here on (L2)
LAB_DESKTOP_OK=1 spikes/ota-jetson/b6.sh t5        # [--deadman]
LAB_DESKTOP_OK=1 spikes/ota-jetson/b6.sh t4
LAB_DESKTOP_OK=1 spikes/ota-jetson/b6.sh t6        # skipped (and recorded) while A5 is not built
LAB_DESKTOP_OK=1 spikes/ota-jetson/b6.sh t3
LAB_DESKTOP_OK=1 spikes/ota-jetson/b6.sh serial    # any time between tests: the USB console
LAB_DESKTOP_OK=1 spikes/ota-jetson/b6.sh clean     # the entry, the safety script, the drop-in
spikes/ota-jetson/b6.sh net-down                   # at the end of each session, once no lab run holds the lock
```

Each run states its worst case, and `lab_init` refuses one that could pass the 23:00 hard stop (L1):
T2 73 min, T5 149 min (plus `net-up`'s upload, which checks its own), T4 42 min, T3 84 min,
`serial` 32 min; T6 adds its uploads. A normal run takes a fraction of that.

**Every test** starts from the stock system, found on its MAC with its pinned host key, finished
starting, verified by the stock verifier in this boot, with `BootNext`, `BootChainFwNext` and
`BootChainFwStatus` absent and `BootCurrent` the NVMe entry; it checks L2 (the plug, the MAC, the
verified backup, and from T4 on the network rescue serving this image to this MAC) and collects the
box's identifiers for the redaction. Each boot is one `boot_step`: the lock proven, the desktop
choice, at most two warm resets since the last verified boot (L6), the step's worst case before the
hard stop; then `efibootmgr -n` read back from the variable, `systemctl reboot` (or the panic), and
the old boot id gone. What comes up is told apart by its host key: the stock system
(`.lab/known_hosts`), the network rescue (`out/rescue/36.4.4/known_hosts`), the stock recovery with
the safety script (`.lab/b6/known_hosts`, a key `b6.sh` makes once) or the A5 rescue
(`.lab/b6/a5-known_hosts`, from `B6_A5_HOSTKEY_PUB`). Back on the stock system, the boot must be
verified again, `BootNext` consumed, and the boot state (`BootOrder`, `L4TDefaultBootMode`,
`RootfsStatusSlot*`, the chain variables, the PMC's slot registers) as before; T3 records changes
to the PMC's slot registers, which it measures, and stops on any change to a UEFI variable.

**The recovery path** is the same everywhere (L7): a boot that shows nothing at all gets exactly
one power cycle, which returns the box to its stock system (`BootNext` is gone by then), and the
run stops either way, with no second cycle; a stop with the box in the stock recovery removes
`BootNext` there if it is set, records the state and does the same one power cycle; anything else
unexpected stops at once, with the state recorded in the log, the details and the step's CSV line.
Every stop removes a `BootNext` it finds on the box (L5) and says when the network rescue is still
serving. A box left in RCM comes back with `shelly.sh cycle`.

| Test | Boots | Passes when | Leaves |
|---|---|---|---|
| T2 | `BootNext` to the NVMe entry, then to `UEFI PXEv4` with no rescue server (refused while `fjarr-net-rescue-dhcp` runs) | both boots consumed `BootNext` and came back on the NVMe entry; the PXE boot took 15 s or more longer than the NVMe boot, which shows `BootNext` was honoured (shorter: recorded as consumed only, and T5 shows it) | nothing |
| T5 | `BootNext` to `UEFI PXEv4`, then `UEFI HTTPv4`, the network rescue serving (`t5 --http`: HTTPv4 only, after a stop in the PXE step, which is not retried) | the rescue answers ssh, reads the NVMe (the GPT header hashes as the stock system read it; `APP` mounts `ro,noload`), has the Ethernet port up on `r8168`, `BootCurrent` is the entry booted; `reboot-recovery` reaches RCM (0955:7323); a power cycle brings back the stock system. At least one way in; a fall-through to the NVMe is recorded and the other way still tried. `--deadman`: the HTTP boot ends by the rescue's own dead-man instead | the network rescue serving, for the tests after it |
| T4 | `BootNext` to a new entry `fjarr-recovery`: L4TLauncher from the ESP with `bootmode=recovery`; `recovery` and `recovery-dtb` must hash as the backup's (NVIDIA's stock recovery) | the stock recovery runs the safety script and answers ssh; its log shows `write ok` for both variables (the efivarfs write T3's safety net relies on); `BootNext` consumed, `BootOrder` unchanged, `BootCurrent` the new entry; a power cycle brings back the stock system, and the entry is still there | the entry and `APP:/ota_work/`, for T6 and T3, until `clean` |
| T6 | A5's rescue written to `recovery` and `recovery-dtb`, then `BootNext` to the T4 entry | the A5 rescue answers ssh, its dead-man reaches RCM with nothing touching it, a power cycle brings back the stock system; then both partitions written back and their sha256 equal to the backup's | nothing (`t6 --restore` writes them back after a stop) |
| T3 | no `BootNext`: the watchdog and two panics; needs T4's pass with `write ok` and `recovery` as backed up (read from the box) | each reset comes back to the stock system and verifies, no UEFI variable of the boot state changed; landing in the stock recovery stops the run after recording it | the drop-in removed at the end |

**T2.** The box's boot order is `0001` (the NVMe), `0004` (HTTPv4), `0003`, `0002` (PXEv4), …
(B1). With `BootNext` at `0001` the boot looks like any other, so T2 shows that the variable was
consumed; the PXE boot without a server then shows the firmware honours it, by the time it spends
on the network before falling through to `0001`. B2 saw no other PXE server on the lab network; the
router's DHCP answers carry no boot file.

**T5** starts the network rescue if it is not serving (`net-up`: `net-rescue.sh`,
`net-rescue-http.py` and the image to `~/fjarr-net-rescue/` on the mini-PC, the image only when its
sha256 differs, then `net-rescue.sh --mac`; `--status` must then report this image and this MAC).
Through the rescue it touches the dead-man's file and records `/proc/cmdline`, the kernel log
(PCIe, NVMe, `r8168`, EFI), the disks, the boot state, the GPT header's hash and the NIC, plus the
mini-PC's journal of the proxy DHCP, TFTP and HTTP server for that boot. The network rescue then
stays up through T4, T6 and T3: L2 wants it serving for every write from here on, and its undo
refuses while a lab run holds the lock, so `net-down` runs on its own at the end of each session
(never overnight: its dnsmasq holds UDP 67 on the mini-PC); `net-up` again is cheap while the
image's sha256 is unchanged. Every stop says when it is still serving.

**T4 and the stock recovery.** The stock `recovery` partition (read from the backup's copy of it)
holds NVIDIA's OTA recovery: an Android boot image with the 36.4.4 kernel, `root=/dev/initrd`, and a
ramdisk whose `/init` loads `r8168` and runs `nv_recovery.sh` as PID 1. That script loads the NVMe
drivers, mounts `/dev/nvme0n1p1` (`APP`) at `/mnt`, and runs `/mnt/ota_work/nv_ota_run_tasks.sh`
when it is executable; otherwise it ends in a bash on the console. The ramdisk carries `sshd`
(OpenSSH 8.9p1), `dhclient`, `xxd`, `chattr` and `dd`, but no `od` and no efivarfs mount. T4 puts
the lab's safety script there (`APP:/ota_work/`, mode 0700, with its own `sshd_config`, the lab's
public keys and a host key `b6.sh` made for it): it mounts efivarfs, sets `RootfsStatusSlotA` back
to 0 and `L4TDefaultBootMode` back to 1 (the stock values B1 recorded) only where they differ,
and writes each even when it already holds that value, so that the log proves the write path
through efivarfs (`write ok`; the firmware stores nothing new for the same value, and still checks
the call); waits up to 60 s for a network interface with a device behind it (the Ethernet port appears only
once `nv_recovery.sh` has loaded `pcie_tegra194` for the NVMe; the kernel's own interfaces are there
from the start), starts DHCP on it with `/sbin` on its `PATH` (`nv_recovery.sh` leaves it off) and
its own sshd, keeps its network log on `APP` until it has an address or 90 s have passed, remounts `APP` read-only so that the power cycle that ends the test
cannot hurt it, and never returns, since the end of PID 1 would panic the kernel. Its log is
`/run/fjarr/log` and, until the remount, `/ota_work/fjarr-safety.log` on `APP`, which T4 reads back
from the stock system. Before writing, T4 checks that nothing in the stock system's systemd
directories names `ota_work`. The entry is `efibootmgr -C` (created outside `BootOrder`) on the
disk and partition of the partition labelled `esp` (p10 on the stock box), with the path the ESP's
own listing gives (`\EFI\BOOT\BOOTAA64.efi`, read by `fsck.vfat -n`, not through the mount), and
`bootmode=recovery` as UCS-2 optional data; T4 reads the variable back and finds both in it. The
stock recovery has no dead-man: it is reached only under these scripts, which leave it by one power
cycle, on a stop too.

**T6** needs A5's rescue: an Android boot image (`*recovery*.img` or `*rescue*.img`) and its
device tree (`*recovery*.dtb` or `*rescue*.dtb`) in `B6_A5_DIR`, or `B6_A5_IMG` and `B6_A5_DTB`, and
its host key (`B6_A5_HOSTKEY_PUB`). Without them `t6` records itself as skipped, and T3 may follow
T4. For B, A5 is built like the network rescue, on the stock box's own 36.4.4 kernel
(`rescue/build.sh --recovery`, [rescue/README.md](rescue/README.md#the-recovery-partition-rescue-a5)),
which is where `B6_A5_DIR` and `B6_A5_HOSTKEY_PUB` point by default; the Yocto recipe that fills
`recovery` for Fjarr's own image comes with D1. When it runs, it first checks that `recovery` and `recovery-dtb` on the box hash as the backup's copies,
copies both to `/var/lib/fjarr-b6/` on `APP` and checks those copies against the backup too, then
writes the A5 files padded to the partitions' sizes and reads them back. The restore writes the
copies back (uploading from the backup if they are gone) and requires the sha256 of each partition
to equal the backup's. T3 refuses while `recovery` holds A5's image, since the stock recovery is
its safety net.

**T3**, last, on the stock box, with the safety script and the entry in place:

1. A drop-in, `/etc/systemd/system.conf.d/zz-fjarr-b6-no-watchdog.conf` (`RuntimeWatchdogSec=0`; named to sort after the stock `watchdog.conf`, which sets 120 s),
   and `systemctl daemon-reexec`; systemd must report the watchdog off and nothing may hold
   `/dev/watchdog`. 150 s of watching show whether letting go of it reset the box.
2. `/dev/watchdog` opened, its timeout set to 10 s (`WDIOC_SETTIMEOUT`, from `python3`), closed
   without the magic close; then 60 s of watching. No reset: the close stopped it, or the driver
   feeds it itself; the kernel log tells which ("watchdog did not stop!" only in the second case).
3. `/dev/watchdog` held open by a detached `python3` with a 10 s timeout, fed once
   (`WDIOC_KEEPALIVE`), then not fed for 120 s; 60 s of watching. A reset: the watchdog fires when
   its holder stops feeding. No reset: the holder's end (the magic close) is waited for first.
4. `sysrq c` with `kernel.panic=0`: a reset by itself within `B6_HANG_S` (300 s) is recorded, else
   the box is hung and one power cycle brings it back. Then `sysrq c` with `kernel.panic=10`.
5. After every reset the stock verifier must have verified the new boot before the next one (L6);
   the details hold the boot state (`RootfsStatusSlotA`, the PMC's `rootfs_retry_count_*` and
   `reset_reason`), the verifier's log and `nvbootctrl -t rootfs dump-slots-info` after each.
6. The drop-in removed, `daemon-reexec`, and systemd's watchdog must be back on.

**The serial console** (`serial`, `LAB_DESKTOP_OK=1` only: an isolated controller binds no
driver). The box's micro-USB port shows L4T's USB gadget to the mini-PC, with a CDC ACM serial port
(`ttyACM0` there) that carries a login prompt. `serial` watches it as root on the mini-PC for
`B6_SERIAL_S` (300 s) around one reboot of the stock system, timestamping when the box leaves and
comes back on USB, when the tty appears and its first output, and sends one carriage return to
bring up the prompt (`B6_SERIAL_POKE=0` sends nothing); the summary gives these in seconds after
the reboot command. Since the gadget only exists once L4T's userspace has configured it, this port
cannot show the firmware or the kernel's early boot. ModemManager runs on the mini-PC
(`b6.sh check`, 2026-10-18) and may probe that tty with AT commands, which reach the box's login
prompt; that has been so on every boot since the box was connected.

**Results.** `results/<date>-b6.csv` gets one line per step (columns in
[results/README.md](results/README.md)), `results/<date>-b6-<test>.txt` the details with the box's
identifiers replaced (refused when one survives); the unredacted details stay in `.lab/b6/raw/`.

| Setting | Default | What |
|---|---|---|
| `B6_NET_TMO`, `B6_FALL_TMO`, `B6_REC_TMO` | 900, 900, 600 s | from the reboot to the network rescue on ssh, to the stock system after a failed network boot, to a recovery-partition system on ssh |
| `B6_HANG_S`, `B6_DEADMAN_S` | 300, 1500 s | how long a panic with `kernel.panic=0` may go without a reset; from the last touch to RCM by a rescue's dead-man |
| `B6_UPLOAD_TMO` | 3600 s | one upload to the mini-PC or the box |
| `B6_NET_EFI`, `B6_NET_KNOWN_HOSTS`, `B6_MPC_DIR` | `out/rescue/36.4.4/…`, `fjarr-net-rescue` | the network rescue and where it goes on the mini-PC |
| `B6_A5_DIR`, `B6_A5_IMG`, `B6_A5_DTB`, `B6_A5_HOSTKEY_PUB` | the Yocto deploy directory, found there, found there, `.lab/yocto/ssh/ssh_host_ed25519_key.pub` | T6's image and its host key |
| `B6_PUBKEYS` | `~/.ssh/id_*.pub` | the keys the stock recovery's sshd takes |
| `B6_SERIAL_S`, `B6_SERIAL_POKE` | 300 s, 1 | the serial console's watch |

Tested off the box (2026-10-18): shellcheck 0.11 is clean on `b6.sh` and on the scripts it carries
(the safety script, the mini-PC's serial watch, the boot-state reader in POSIX `sh`); the boot-state
reader ran read only on the workstation's own UEFI variables; the entry parsing on B1's
`efibootmgr` output, the variable decoders, the UCS-2 match, the serial summary on a made-up
capture, and the safety script's variable reset on a fake efivars directory (a set value changed,
an equal one left, an absent one left absent) gave what they should. `b6.sh check` ran against the
box and the mini-PC (read only, 2026-10-18 12:26) and found nothing missing. After the safety
review's fixes (2026-10-18 12:49 to 13:12): T2 and T5 passed, T4 stopped with the stock recovery
booted but not answering ssh. With its DHCP fixed (19:52 to 20:40): T4 passed, T6 recorded its skip,
T3 passed with the held-watchdog step added; with A5 built (21:07 to 21:31), T6 passed; `clean`
and `net-down` left the box and the mini-PC as before ([results/README.md](results/README.md#phase-b6-on-2026-10-18)).

## D2: NVIDIA's A/B semantics on the Fjarr image (`d2.sh`)

Phase D2 measures on the box what the applier takes from NVIDIA's source
([`applier/README.md`](applier/README.md), "From the source"), after D1 left the Fjarr image on
both slots. Every step writes only UEFI variables and the slot's own root, never the QSPI, so it
runs unattended behind the network rescue and the dead-man. Each test starts on slot A, committed
(verified at boot by `fjarr-boot-verify`), and ends there. Before and after every boot `d2.sh`
records the same state (`.lab/d2/<time>-<test>/<n>-<step>.txt`): which system answers (the slot, the
recovery rescue or the network rescue, told apart by their host keys), the boot id, the
boot-chain variables, `RootfsStatusSlotA`/`B`, `OsIndications`, `BootNext`, `SystemFwVersions`,
the PMC nodes (`rootfs_retry_count_a`/`_b`, `boot_chain_*`, `reset_reason`, `reset_level`), both
`nvbootctrl dump-slots-info` outputs and `bios_version`.

To see the firmware's own behaviour, a test masks `fjarr-boot-verify.service` on the slot it
boots, and unmasks it before it ends (also when it stops: L7 records first, then unmasks if the
slot answers). L6 bounds it: at most two warm resets in a row without a verify.

| Test | Steps | Measures |
|---|---|---|
| `net` | the network rescue built on 36.5.2 (`rescue/build.sh --l4t 36.5.2`) served; `BootNext` to `UEFI PXEv4`, a reboot; the rescue on ssh; `reboot -f`; then the same by `UEFI HTTPv4` | L2's network rescue boots on Fjarr's firmware; `BootNext` consumed, `BootOrder` unchanged (L5) |
| `count` | mask; a warm reboot; a second; a power cycle; `nvbootctrl verify`; unmask | the count per warm reset without a verify, what a cold boot restores, what `nvbootctrl verify` writes (variables, PMC nodes, `dump-slots-info`) |
| `switch` | mask on both slots; `nvbootctrl set-active-boot-slot 1`; a warm reboot to chain B; `nvbootctrl verify`; with `BootChainFwStatus` left as the switch set it, `set-active-boot-slot 0` and a reboot; then the status deleted (as the applier's `rollback-now` does), `set-active-boot-slot 0` and a reboot back to chain A; unmask on both | `BootChainFwNext` after `set-active-boot-slot`; `BootChainFwStatus` and `BootChainFwResetCount` after a switch, and whether Linux sees the count; whether `nvbootctrl verify` clears the status; whether a status left set stops the next switch, as the source says; both chains taking L4TLauncher from `esp` |
| `stale` | as `switch`, but without the verify on chain B: `set-active-boot-slot 0` while the switch's `BootChainFwStatus` is still set, a reboot; if still on B, `nvbootctrl verify`, `set-active-boot-slot 0`, a reboot | whether a status left set stops the next switch (`switch` found that `nvbootctrl verify` deletes it) |
| `seeded` | mask; a warm reboot (the register seeded, slot A at 2); the unfed hold; verify; a warm reboot; a panic; verify; unmask | whether a watchdog reset and a panic take one retry from a seeded register (1) or seed it afresh like a cold boot (2); `wdt` cannot tell, it starts from a verified, unseeded register |
| `wdt` | mask; systemd lets go of the watchdog (`busctl` `RuntimeWatchdogUSec 0`: a magic close, its 30 s timeout kept), a shell opens `/dev/watchdog0`, feeds it once and holds it unfed; the reset; verify; a panic (`/proc/sysrq-trigger`, `panic=10`); verify; then systemd crashed (`kill -SEGV 1`: its crash handler freezes it; `kill -STOP 1` does nothing, PID 1 takes only the signals it handles), and if nothing resets the box, its dead-man's RCM and a power cycle; verify; unmask | D2b: whether the driver resets an unfed watchdog, whether a watchdog reset and a panic count down like a warm reset or restore the count like a power cut (`reset_reason`), and whether a crashed systemd is reset, with the kernel's watchdog fixes; `wdt` again on the unpatched kernel (`yocto/build.sh --unpatched-kernel`, written by `d1-flash.sh` with `D1_SKIP_BOOTLOADER=1`, the NVMe only) measures it without them |

```bash
LAB_DESKTOP_OK=1 spikes/ota-jetson/d2.sh state        # read only
LAB_DESKTOP_OK=1 spikes/ota-jetson/d2.sh net|count|switch|wdt
```

## D3: the applier's rehearsal on the box (`d3.sh`)

Phase D3 runs the applier ([`applier/README.md`](applier/README.md)) on the box: whole updates
from a fresh flash of release 1.0 (`d1-flash.sh` with `D1_SKIP_BOOTLOADER=1 D1_ERASE_NVME=1`) to
release 1.2, a second build of the same image (`yocto/build.sh --image-version 1.2`) packed by
`mkswu.sh 1.2` into the applier's release directory (`fjarr_1.2.swu`, `fjarr_1.2.fw`, no
capsule). Both chains hold the same 36.5.2 firmware, so no case stages a capsule (capsules are
phase E, under Q4). Each case starts on 1.0 in slot A, committed, and ends there; the applier's
`state` (JSON) is recorded before and after every boot (`.lab/d3/<time>-<case>/`).

| Case | Steps | Expected |
|---|---|---|
| `setup` | the release directory to `/data/fjarr-update/stage/1.2`; chain B's marker seeded `fw=36.5.2 state=complete` (D1 wrote both chains with it and D2 booted chain B on it; only a verified boot on a chain writes its marker) | |
| `ab` (U1) | `install 1.2`; a reboot; `set-next 1.2`; a reboot; the trial confirmed; a reboot; `rollback-now` | 1.0 after the first reboot (installed, not active); 1.2 on slot B, `last_trial` `good`, still 1.2 after a reboot; 1.0 on slot A after `rollback-now` |
| `health` (U2) | `install`, `fail-health`, `set-next`, a reboot; then `install` again into the same slot, `set-next`, a reboot, `rollback-now` | the failed trial back on 1.0 in slot A at its second boot, `last_trial` `fell-back`; the next update into slot B boots and is confirmed |
| `panic` | `install`, `panic`, `set-next`, a reboot | the trial's panic, a warm reset; back on 1.0 at its second boot |
| `badroot` | `install`, slot B's ext4 superblock zeroed, `set-next`, a reboot | slot B never reaches userspace: L4TLauncher takes its three retries and falls back to slot A and chain A; `fjarr-trial` there ends the trial, `fell-back` |
| `powercut` (U4) | `install`, `hold-health`, `set-next`, a reboot; the trial on slot B, held; a power cycle | the cold boot is the trial's second: back on 1.0 in slot A, although the cold boot gave slot B its retries back |

```bash
spikes/ota-jetson/mkswu.sh 1.2 <1.2's tegraflash package>
LAB_DESKTOP_OK=1 spikes/ota-jetson/d3.sh setup|ab|health|panic|badroot|powercut|all
```

## D4: a trial kernel that hangs before userspace (`d4.sh`)

Phase D4 measures [docs/18](../../docs/18-open-questions.md) #48 on the box. Each case installs
1.2 into slot B from a stage without a capsule (`/data/fjarr-update/stage/d4`), then rewrites
slot B's `extlinux.conf` into a menu: entry 0, the default, the hang, with no initrd, a root that
does not exist (`root=/dev/fjarr-hang`) and `panic=0`; entry 1, the slot's own entry as
installed. Then `set-next` and a reboot. Nothing in userspace runs, so nothing opens a watchdog;
both kernels arm WDT0 at probe (120 s) and pet it from its interrupt.

| Case | The hang | Expected | Measured (2026-11-14) |
|---|---|---|---|
| `panic` | the release's kernel, with the watchdog fixes: the root cannot be opened, a panic | the panic stops the interrupt, the watchdog resets, three warm resets, L4TLauncher falls back to slot A | **hung**: no reset in 30 min. The panic never printed its last line, and a USB message came from another CPU 0.3 s after it |
| `panic-nv` | the same with NVIDIA's unpatched kernel (`setup` copies it from `build.sh --unpatched-kernel`) | the same | **hung**: no reset in 15 min, the same console |
| `live` | the release's kernel waiting for the root (`rootwait`), alive | no reset: the interrupt keeps the watchdog fed | **hung**: no reset in 5 min; after a power cut slot B's hang again, a cold boot giving it its count back, hung for 2 min more |

**The way out, without the button:** a power cut, then entry 1 at L4TLauncher's menu ("Press 0-1
to boot selection within 10.0 seconds"), which the mini-PC types on the box's console (the UART,
while the capture runs). Entry 1 is the slot's own boot: its trial confirms, then `rollback-now`.
It worked all three times. The button is needed only when the menu never comes (Q4:
`D4_PERSON_AT_BOX=1`).

```bash
LAB_DESKTOP_OK=1 spikes/ota-jetson/d4.sh setup
LAB_DESKTOP_OK=1 D4_PERSON_AT_BOX=1 spikes/ota-jetson/d4.sh panic|panic-nv|live
```

`D4_RESET_TMO` (1800 s) bounds the wait for the panic cases' fall-back; `D4_LIVE_S` and
`D4_LIVE2_S` (600 and 300 s) the live hang's watch before and after the power cut. The runs above
used 1800, 900, and 300 and 120 s.

## E: the bootloader capsule (`e-capsule.sh`)

Phase E stages a real capsule. The release is D3's 1.2 with the capsule of its build:
`MKSWU_CAP=<deploy>/tegra-bl.cap mkswu.sh 1.2 <package>` adds `fjarr_1.2.cap` only when
`capsule-check.py` passes. A capsule writes the QSPI, so L4 holds it to the firmware a flash
wrote and D0 passed: NVIDIA's blob in the capsule (V3, one image per QSPI partition) must hold,
image for image, the signed files `initrd-flash` wrote (`d1-flash.sh` keeps them in
`.lab/d1/flashed-<package>/`; the mini-PC's copy goes with the next flash). Three images a flash
makes for the board in hand may differ: the two secondary GPTs, only in their random GUIDs and
the CRCs over them, and `VER`, only in the board's FAB, the build time and its size and CRC line.
On 2026-11-14 the 1.2 build's capsule passed against D1's flash of 1.0: 27 images identical, the
three others as described. The release's firmware version is the capsule's own (`VER`, R36
revision 5.2: 36.5.2).

| Case | Steps | Expected |
|---|---|---|
| `setup` | the release with its capsule to `/data/fjarr-update/stage/1.2`, checked by sha256; two refusal releases beside it: 1.2's root with a file that is not a capsule, one saying firmware 36.4.4 | |
| `e3` | on 1.0 in slot A, each condition set, the verb run, the condition undone (also when the run stops): `BootChainFwStatus` 12 (I15), `BootChainFwNext` from `nvbootctrl` (I16), `BootNext` to the current entry (I17), `OsIndications` bit 2 (I19), all on `install`; on `set-next`, the 36.4.4 release (N13, the ESRT's lowest is 36.5.2 after D1) and a capsule changed since `install` (N12) | each refused (exit 2) for its own reason, nothing staged, no trial, no switch pending; at the end no variable left set and chain B's marker as before. No reboot; the refusal releases carry no capsule, so even a staged copy could not reach the QSPI. `BootChainFwResetCount` (I18) is left to the off-box tests: D2 never saw the variable |
| `e1` (Q4) | on 1.0 in slot A: `install 1.2`; chain B's marker set aside, so the applier cannot know the chain's firmware; `set-next` stages the capsule; a reboot | UEFI writes chain B and boots it with slot B; the trial confirmed; the capsule status 1, `BootChainFwCurrent` 1, `bios_version` v36.5.2, the ESRT's last attempt 0; chain B's marker `complete` 36.5.2; the apply time, reboot included, in the log; still 1.2 after a reboot |
| `e2` | after `e1`: `rollback-now`; then `install` and `set-next` again, a reboot, and `rollback-now` | chain A with slot A on 36.5.2, both markers `complete`; forward again without a capsule (chain B is known now) and confirmed; back on the baseline |

| `e4` (Q4) | on 0.9, a flash of the 36.4.4 build (`D1_ERASE_NVME=1`, so chain B has no marker), in slot A: `install 1.2`, `set-next` stages its 36.5.2 capsule, a reboot; `rollback-now`; then the ratchet (`e4r`) | chain B on 36.5.2 under 36.4.4's L4TLauncher, the ESP unchanged, the apply time in the log, the trial confirmed; chain A on 36.4.4 after `rollback-now`. **Passed 2026-11-17**: 137 s, the trial boot seeing capsule status 0 and no attempt in the ESRT (applier/README.md, "Findings") |
| `e4r` (Q4) | after `e4`, on 0.9 in slot A with chain B on 36.5.2: 0.9.1 (the 36.4.4 build again, with its own capsule: `MKSWU_CAP=… mkswu.sh 0.9.1`, checked against 0.9's flash) into slot B, `set-next` | refused by the applier or by UEFI, or applied: recorded. **2026-11-17: refused before staging** ("below the lowest supported firmware 36.5.2"): the capsule had raised the ESRT's lowest for the whole box |
| `e5` (Q4) | on 1.0 in slot A: release 1.2 with its capsule broken by `e5-break-capsule.py` (one byte in the middle of `cpu-bootloader`, chain B's UEFI; only that image differs), chain B's marker set aside, `set-next`, a reboot; then the good capsule (an `e1`), `rollback-now` | the fall-back to chain A, its statuses recorded; chain B repaired by the good capsule. The one exception to L4, with Q4. **2026-11-17: UEFI refused it before writing** (ESRT last attempt 0x1012, `IMAGE_AUTH_FAILURE`: the capsule's PKCS7 signature, with meta-tegra's edk2 test certificate); back on chain A in 42 s; the repair 133 s |

The 36.4.4 image is `yocto/build.sh --l4t 36.4.4 --image-version 0.9`; its package passed D0
on 2026-11-14 (`D0_FROM=fjarr`, from the Fjarr image). Its first flash lost the Ethernet: the
transmit queue of `r8168` (enP8p1s0) timed out every 10 s while it still received, so the lab
could not reach it, and the dead-man sent it to RCM (`D1_FROM=rcm` wrote 1.0 back). Through the
console (`uart-sh.sh`, below) the cause: `pci=pcie_bus_perf`, a 36.5 kernel argument, left the
root port's Max Payload Size at 256 bytes, above the RTL8168's 128, and only 36.5's `r8168` sets
it to 128 at probe. `kas-r36.4.4.yml` drops the flag. E5 (a broken chain) ran after E4, with Q4.

## The box's console (`uart-sh.sh`)

Lab images log root in on the debug UART's console (`fjarr-spike-lab`'s autologin; never in a
product image), and the mini-PC holds that UART, so a slot whose network fails can still be
looked at: `uart-sh.sh [-t <seconds>] '<command>'` types the command between two markers and
prints the box's answer. It refuses while a console capture runs (two readers would split the
bytes), so it runs between the lab scripts. D4's way out types on the same console.

```bash
MKSWU_CAP=out/yocto/build/tmp/deploy/images/zedbox-mini-orin-nx16/tegra-bl.cap \
  spikes/ota-jetson/mkswu.sh 1.2 out/pkg/1.2-n15/<the package>
LAB_DESKTOP_OK=1 spikes/ota-jetson/e-capsule.sh setup|e3
LAB_DESKTOP_OK=1 E_PERSON_AT_BOX=1 spikes/ota-jetson/e-capsule.sh e1
LAB_DESKTOP_OK=1 spikes/ota-jetson/e-capsule.sh e2
LAB_DESKTOP_OK=1 E_PERSON_AT_BOX=1 E_BASE=0.9 spikes/ota-jetson/e-capsule.sh e4|e4r
python3 -I spikes/ota-jetson/e5-break-capsule.py out/swu/1.2/fjarr_1.2.cap out/swu/e5/fjarr_1.2.cap
LAB_DESKTOP_OK=1 E_PERSON_AT_BOX=1 spikes/ota-jetson/e-capsule.sh e5
```

## F: power cuts through the plug (`f-powercut.sh`)

Phase F cuts the box's power at random moments of an update, 20 times per point, from the state
D3 ends in (1.0 in slot A, committed; release 1.2 staged), with no capsule, so every cut lands
on the NVMe, the ESP or the UEFI variables, never the QSPI (Q4 stays for E). Each cut is
`lab_power_cycle` (the plug's one-shot `toggle_after`, L8), then the box must answer on its MAC
with the image's host key, the applier's `state` is recorded, any trial is followed to its end,
and the box goes back to the baseline (`rollback-now` from a committed 1.2) before the next cut.
One CSV line per cut goes to `results/<date>-f-<point>.csv`.

| Point | The cut | Every outcome must be |
|---|---|---|
| `install` | 2–30 s into `applier install 1.2` (SWUpdate writing slot B) | 1.0 from slot A; slot B unbootable until a later install completes (8.0's gate) |
| `set-next` | 0–3 s after `applier set-next 1.2` | 1.0 from slot A with the trial ended, or the trial on slot B, confirmed; never 1.2 committed without its trial |
| `trial` | 5–45 s after the reboot into the trial (firmware, kernel, early userspace, health) | rolled back to 1.0 on slot A, or 1.2 confirmed if the cut came after `mark-good` |
| `mark-good` | 0–3 s after the held trial (`hold-health`) is released | confirmed, or rolled back; never a confirmed trial whose slot is unbootable |

A box that does not answer within ten minutes stops the run (L7), unless its dead-man has
entered RCM, which one power cycle leaves.

```bash
LAB_DESKTOP_OK=1 spikes/ota-jetson/f-powercut.sh install|set-next|trial|mark-good [count]
```

## G: NixOS from a slot (`nixos/`, `nix-run.sh`)

Phase G boots NixOS on 36.5.2 through path (i) (Q10): NVIDIA's root A/B with extlinux in the
slot, from a Yocto slot, with the same applier. `nixos/` is a flake on
[jetpack-nixos](https://github.com/anduril/jetpack-nixos) (MIT, pinned at L4T 36.5.2):

| File | What |
|---|---|
| `nixos/zedbox-mini.nix` | the board package (`../board/`) as jetpack-nixos takes it: the MB1 pinmux and GPIO patch and Fjarr's MB2 file in the flash script, the carrier device tree compiled against NVIDIA's includes |
| `nixos/lab.nix` | what the Yocto image gives a slot: `/dev/fjarr/root` from `BootChainOsCurrent` (the Yocto initrd's `booted-slot-is`), a root that never comes up resetting warm, `/data` and the ESP, the lab's host keys, key and console login, `/etc/nv_boot_control.conf`, the dead-man, the applier and its units with the Yocto health check; `system.build.fjarrSlot`, the slot's ext4 labelled `fjarr_<version>` |
| `nixos/flake.nix` | `zedbox-cross`, built on x86 for aarch64; the board and lab pieces as path inputs under `/work` |
| `nix-run.sh` | the spike's Nix: a pinned container, the store in `out/nix` |

`mkswu.sh` packs the slot like a Yocto release, its root from `MKSWU_ROOT` and the kernel
partitions from a 36.5.2 flash package (L4TLauncher's fallback only):

```bash
spikes/ota-jetson/nix-run.sh sh -c 'cd nixos && nix build -o /work/out/nix-slot-2.0 \
  .#nixosConfigurations.zedbox-cross.config.system.build.fjarrSlot'
MKSWU_ROOT=spikes/ota-jetson/out$(readlink spikes/ota-jetson/out/nix-slot-2.0) \
  spikes/ota-jetson/mkswu.sh 2.0 <a 36.5.2 tegraflash package>
LAB_DESKTOP_OK=1 D3_NEW=2.0 spikes/ota-jetson/d3.sh setup|ab|health|badroot
```

Not the product's slot: jetpack-nixos's `setup-jetson-efi-variables` is off (below), the console
logs root in, and the slot carries the lab's identity.

**Measured** (2026-11-20 and 2026-11-30):

- The build: the first cross build, from an empty store at 3 cores, took 225 min, nearly all of it the
  L4T kernel's full module set and NVIDIA's out-of-tree modules; a change to the lab's modules
  rebuilds the slot in 1–3 min. A native build under emulation was not measured.
- On the box: D3's `ab`, `badroot` and `health` from Yocto 1.0 in slot A to NixOS 2.0 in slot B all
  passed, each NixOS boot 43–44 s to ssh; the applier's `state`, `mark-good` and `rollback-now` work on
  NixOS unchanged. From a committed NixOS slot, `reboot --force forced-recovery` entered RCM
  (20 s), and a power cycle came back on NixOS. `badroot` fell back in 3.5 min, three warm
  resets of an initrd that cannot mount its root.
- Found on the way, fixed in `nixos/lab.nix`:
  - The first trial never found its root: a rewritten `booted-slot-is` read the variable with
    `hexdump -s 4`, and efivarfs files cannot seek. The slot now uses the Yocto script, which
    reads it whole.
  - That trial then waited in the initrd's emergency mode, feeding the watchdog, so it never
    fell back: D4's live hang, from userspace. The initrd now resets 30 s into emergency mode.
  - The applier kept `#!/bin/bash`, which NixOS lacks: `patchShebangs` finds no target bash in
    a cross build.
  - The Yocto health check sets an FHS `PATH`; the slot drops it.
  - jetpack-nixos's `setup-jetson-efi-variables` deletes `BootChainFwStatus`, the record of a
    failed capsule, and rewrites `TegraPlatformCompatSpec` with jetpack-nixos's board name
    (`p3509-a02-p3767-0000`) where the Yocto chain wrote `zedbox-mini-orin-nx16`: capsules are
    matched against it. The applier owns both, so the lab slot turns the unit off; a product
    slot needs the board name and the applier's ownership settled.
  - The slot image's ext4 UUID is make-ext4-fs's fixed one: two NixOS slots would share it.
    Nothing mounts by UUID today.
- **A way out without the button**, for a slot that hangs alive with one boot entry: a power
  cycle, `s` at UEFI's prompt for the Shell on the console, then the switch `rollback-now`
  makes (`dmpstore -d BootChainFwStatus`, `setvar BootChainFwNext … -bs -rt -nv =00000000`,
  `reset`). It brought the first trial back to Yocto in slot A.
