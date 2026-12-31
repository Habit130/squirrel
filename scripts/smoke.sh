#!/bin/sh
# Local required checks for agov, run from a clean export of the commit.
#   --probes     compile and run the isolated frontend seam probes
#   --contracts  check dependency pins, update channel, recipes, the reranker contract and live.py
set -eu
cd "$(dirname "$0")/.."

case "${1-}" in
  --probes)
    out=$(mktemp -d)
    trap 'rm -rf "$out"' EXIT
    count=0
    # Each line of probes/smoke.list: probe name, seam source, extra compiler flags.
    while read -r name seam flags; do
      # The flags are separate words.
      # shellcheck disable=SC2086
      swiftc -parse-as-library "sources/$seam.swift" "probes/${name}_probe.swift" $flags \
        -o "$out/$name" </dev/null
      "$out/$name" </dev/null
      count=$((count + 1))
    done <probes/smoke.list
    [ "$count" -gt 0 ] || { echo "probes/smoke.list is empty" >&2; exit 1; }
    ;;
  --contracts)
    bash package/pin_build_deps_test.sh
    bash package/check_update_channel
    bash package/check_bundled_recipes
    python3 -I -B scripts/check-reranker-public-contract.py
    python3 -B scripts/live_test.py
    ;;
  *)
    echo "usage: scripts/smoke.sh --probes | --contracts" >&2
    exit 2
    ;;
esac
