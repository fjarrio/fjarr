{
  # spec: docs/32-fleet-ota.md#jetson-test-image (phase G, Q10 path i); README.md, "G"
  description = "Fjarr OTA spike: NixOS on the ZED Box Mini (slice 8.0, phase G)";

  # jetpack-nixos master on L4T 36.5.2, the Yocto recipe's release (Q1); MIT.
  inputs.jetpack.url = "github:anduril/jetpack-nixos/139921fb0778f4107be75c74edf9f13902dc17e6";
  inputs.nixpkgs.follows = "jetpack/nixpkgs";
  # The shared board package (../board), outside this flake's directory: at /work/board in the
  # spike's Nix container (nix-run.sh), since Nix 2.24 refuses a relative path out of the flake.
  inputs.board = { url = "path:/work/board"; flake = false; };
  # The lab's slot pieces, each its own input (a path input copies its whole directory, and the
  # spike's directory holds out/ and .lab/'s backups): the identity yocto/build.sh made, the SWUpdate
  # test certificate, the applier, the rescues' dead-man, the Yocto image's health check and slot-root script.
  inputs.lab-id = { url = "path:/work/.lab/yocto"; flake = false; };
  inputs.lab-swu-crt = { url = "path:/work/.lab/swu.crt"; flake = false; };
  inputs.applier = { url = "path:/work/applier"; flake = false; };
  inputs.rescue = { url = "path:/work/rescue/rootfs/usr/sbin"; flake = false; };
  inputs.base = { url = "path:/work/yocto/meta-fjarr-spike/recipes-core/fjarr-spike-base/files"; flake = false; };
  inputs.slot-root = { url = "path:/work/yocto/meta-fjarr-spike/recipes-core/fjarr-slot-root/files"; flake = false; };

  outputs = { self, nixpkgs, jetpack, board, lab-id, lab-swu-crt, applier, rescue, base, slot-root }:
    let
      common = { lib, ... }: {
        nixpkgs.config.allowUnfree = true;
        boot.loader.grub.enable = false;
        boot.loader.generic-extlinux-compatible.enable = true; # path (i): extlinux in the slot
        fileSystems."/" = { device = "/dev/fjarr/root"; fsType = "ext4"; };
        system.stateVersion = lib.trivial.release;
      };
      native = { nixpkgs.buildPlatform.system = "aarch64-linux"; nixpkgs.hostPlatform.system = "aarch64-linux"; };
      cross = { nixpkgs.buildPlatform.system = "x86_64-linux"; nixpkgs.hostPlatform.system = "aarch64-linux"; };
      system = m: nixpkgs.lib.nixosSystem {
        specialArgs.board = board;
        specialArgs.lab = { id = lab-id; swuCrt = lab-swu-crt; inherit applier rescue base; slotRoot = slot-root; };
        modules = [ jetpack.nixosModules.default ./zedbox-mini.nix ./lab.nix common m ];
      };
    in
    {
      # The lab builds zedbox-cross (a native build under emulation was not measured).
      nixosConfigurations.zedbox-native = system native;
      nixosConfigurations.zedbox-cross = system cross;
    };
}
