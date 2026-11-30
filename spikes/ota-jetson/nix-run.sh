#!/usr/bin/env bash
# nix-run.sh: the spike's Nix, for phase G's NixOS slot (nixos/).
# spec: docs/32-fleet-ota.md#jetson-test-image (phase G); README.md, "G"
#
#   nix-run.sh <command>      e.g. nix-run.sh sh -c 'cd nixos && nix build .#...'
#
# A pinned Nix container, so the workstation needs only Docker: the store under out/nix, the
# spike's directory at /work (the flake's path inputs name it), flakes on. aarch64 is built by
# cross-compiling (the flake's zedbox-cross); extra-platforms only lets the native configuration
# evaluate. Builds run at 3 cores, 4 jobs: the workstation is a laptop.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
image=nixos/nix:2.24.9
mkdir -p "$here/out/nix" "$here/out/nix-home"
# The first run seeds out/nix with the image's own store: mounted empty, it would hide Nix itself.
if [[ ! -d $here/out/nix/var/nix/db ]]; then
  docker run --rm -v "$here/out/nix:/seed" "$image" sh -c 'cp -a /nix/. /seed/'
fi
exec docker run --rm ${NIX_IT:+-it} --name "fjarr-nix-$$" \
  -v "$here/out/nix:/nix" -v "$here:/work" -v "$here/out/nix-home:/root" -w /work \
  -e NIX_CONFIG="experimental-features = nix-command flakes
extra-platforms = aarch64-linux
max-jobs = 4
cores = 3
sandbox = false" \
  "$image" "$@"
