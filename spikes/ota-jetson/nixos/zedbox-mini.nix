# The ZED Box Mini (Orin NX 16 GB on Stereolabs' carrier) for jetpack-nixos, from the shared board
# package (../board/), as the Yocto recipe takes it (../yocto/meta-fjarr-spike).
# spec: docs/32-fleet-ota.md#jetson-test-image (the board package, phase G); README.md, "G"
{ config, lib, pkgs, board, ... }:

let
  pinmux = "tegra234-mb1-bct-pinmux-p3767-hdmi-a03";
  gpio = "tegra234-mb1-bct-gpio-p3767-hdmi-a03";
  mb2 = "tegra234-mb2-bct-misc-p3767-0000-zedbox-mini.dts";
  dtbName = "tegra234-p3768-0000+p3767-0000-zedbox-mini.dtb";

  # Fjarr's carrier device tree: NVIDIA's tree for the module, included whole, plus the carrier's
  # changes, compiled against the kernel's own device-tree source with NVIDIA's include paths
  # (jetpack-nixos's dtboBuildExtraIncludePaths for JetPack 6, from generic-dts/Makefile).
  dtbs = pkgs.runCommand "zedbox-mini-dtbs" {
    nativeBuildInputs = [ pkgs.buildPackages.dtc pkgs.buildPackages.stdenv.cc ];
  } ''
    mkdir -p $out
    cp -r ${config.hardware.deviceTree.dtbSource}/. $out/
    chmod -R u+w $out
    t=${config.hardware.deviceTree.dtbSource.src}/hardware/nvidia
    cpp -nostdinc -undef -D__DTS__ -x assembler-with-cpp -DLINUX_VERSION=600 -DTEGRA_HOST1X_DT_VERSION=2 \
      -I $t/tegra/nv-public -I $t/t23x/nv-public/include/kernel -I $t/t23x/nv-public/include/nvidia-oot \
      -I $t/t23x/nv-public/include/platforms -I $t/t23x/nv-public/nv-platform -I $t/t23x/nv-public \
      -I ${config.boot.kernelPackages.kernel.dev}/lib/modules/*/source/include \
      ${board}/dt/tegra234-p3768-0000+p3767-0000-zedbox-mini.dts -o carrier.dts
    dtc -@ -I dts -O dtb -o $out/${dtbName} carrier.dts
  '';
in
{
  hardware.nvidia-jetpack = {
    enable = true;
    som = "orin-nx";
    carrierBoard = "xavierNxDevkit"; # p3509-a02-p3767-0000, the base Stereolabs' carrier follows
    super = false;
    configureCuda = false; # 8.0 needs no CUDA
    firmware.autoUpdate = false; # the applier stages capsules, never nixos-rebuild

    # Fjarr's bootloader files, as the Yocto recipe's tegra-bootfiles bbappend installs them:
    # Stereolabs' MB1 pinmux and GPIO settings (the board's LF patch, so NVIDIA's CRLF files are
    # converted first; no fuzz), and Fjarr's MB2 file without the carrier EEPROM read, which NVIDIA's
    # p3509 MB2 stops at.
    flashScriptOverrides.postPatch = ''
      for f in bootloader/generic/BCT/${pinmux}.dtsi bootloader/${gpio}.dtsi; do
        sed -i 's/\r$//' "$f"
      done
      patch -p1 -F0 --no-backup-if-mismatch < ${board}/bct/zedbox-mini-mb1-pinmux-gpio.patch
      cp ${board}/bct/${mb2} bootloader/generic/BCT/${mb2}
      grep -q '^PINMUX_CONFIG="${pinmux}.dtsi";' p3509-a02-p3767-0000.conf
      echo 'MB2_BCT="${mb2}";' >> p3509-a02-p3767-0000.conf
    '';
  };

  # The carrier's tree in the slot (extlinux FDT), as the Yocto image's UBOOT_EXTLINUX_FDT.
  hardware.deviceTree.package = lib.mkForce dtbs;
  hardware.deviceTree.name = dtbName;
}
