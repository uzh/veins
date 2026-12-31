#!/usr/bin/env bash

# Uses the veins installed in the current switch like an application does: its libraries, and a migration written by
# its veins-gen. The driver libraries must be installed for the named drivers, and only for those. Works on a copy in
# a temporary directory.
#
# Usage: ./test/package/check.sh [mariadb] [postgresql]

set -euo pipefail

SOURCE=$(cd "$(dirname "$0")" && pwd)
WORK=$(mktemp -d)

cp -R "$SOURCE/." "$WORK/"
cd "$WORK"

LIB=$(opam var lib)
TARGETS=(core)
for DRIVER in mariadb postgresql; do
  if [[ " $* " == *" $DRIVER "* ]]; then
    TARGETS+=("$DRIVER")
  elif [[ -e "$LIB/veins/$DRIVER" ]]; then
    echo "veins.$DRIVER is installed, but caqti-driver-$DRIVER isn't."
    exit 1
  fi
done

VEINS_MIGRATION_DIR=migrations opam exec -- veins-gen --steps 2 "package test"

opam exec -- dune build --root . "${TARGETS[@]/%/.exe}"
for TARGET in "${TARGETS[@]}"; do
  "./_build/default/$TARGET.exe"
done
