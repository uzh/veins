#!/usr/bin/env bash

# Tests the committed state of veins as opam-repository's CI does before a release is merged there: as an archive in
# an opam repository, installed by opam, without a database. Then uses the installed package from an application of its
# own (test/package).
#
# Usage: ./scripts/test-package.sh MODE [OCAML_VERSION]
#
#   with-test      install veins and run its tests
#   lower-bounds   the same with the oldest dependencies veins.opam allows
#   drivers        install veins without a driver, then add one driver after the other: each brings its library
#
# Installs into the current switch and leaves its opam repository there, meant for CI's throwaway containers. With
# OCAML_VERSION (e.g. 5.2.1) it compiles that OCaml in an opam root of its own, in a temporary directory it names at
# the end and doesn't remove.

set -euo pipefail

MODE=${1:-}
OCAML_VERSION=${2:-}

case "$MODE" in
  with-test | lower-bounds | drivers) ;;
  *)
    echo "Usage: $0 with-test|lower-bounds|drivers [OCAML_VERSION]"
    exit 1
    ;;
esac

cd "$(dirname "$0")/.."

WORK=$(mktemp -d)

export OPAMYES=1 OPAMCONFIRMLEVEL=unsafe-yes OPAMCOLOR=never

# opam-repository's CI has no database
unset MARIADB_URL MARIADB_READER_URL MARIADB_WRITER_URL MARIADB_MIGRATOR_URL
unset POSTGRES_URL POSTGRES_READER_URL POSTGRES_WRITER_URL POSTGRES_MIGRATOR_URL

if [[ -n "$OCAML_VERSION" ]]; then
  export OPAMROOT="$WORK/opam"
  unset OPAMSWITCH OPAM_SWITCH_PREFIX
  opam init --bare --no-setup --disable-sandboxing default https://opam.ocaml.org
  opam switch create package-test "ocaml-base-compiler.$OCAML_VERSION"
  export OPAMSWITCH=package-test
fi

VERSION=$(sed -n 's/^version: "\(.*\)"$/\1/p' veins.opam)
ARCHIVE="$WORK/veins-$VERSION.tar.gz"
PACKAGE="$WORK/repository/packages/veins/veins.$VERSION"

mkdir -p "$PACKAGE"
git -c safe.directory="$PWD" archive --format=tar.gz --prefix="veins-$VERSION/" -o "$ARCHIVE" HEAD
CHECKSUM=$(sha256sum "$ARCHIVE" | cut -d ' ' -f 1)
echo 'opam-version: "2.0"' > "$WORK/repository/repo"
{
  sed '/^version: /d' veins.opam
  echo 'url {'
  echo "  src: \"file://$ARCHIVE\""
  echo "  checksum: \"sha256=$CHECKSUM\""
  echo '}'
} > "$PACKAGE/opam"

opam lint "$PACKAGE/opam"
opam repository add --this-switch "veins-package-test" "$WORK/repository"

case "$MODE" in
  with-test)
    opam install --with-test "veins.$VERSION"
    test/package/check.sh mariadb postgresql
    ;;
  lower-bounds)
    # conf-mariadb only checks for the system's library, and its first version doesn't find it on Fedora and RHEL
    OPAMEXTERNALSOLVER=builtin-0install OPAMCRITERIA='+removed,+count[version-lag,solution]' \
      opam install --with-test "veins.$VERSION" "conf-mariadb>=2"
    opam list --installed --columns=name,version
    test/package/check.sh mariadb postgresql
    ;;
  drivers)
    opam install "veins.$VERSION"
    test/package/check.sh
    opam install caqti-driver-postgresql
    test/package/check.sh postgresql
    opam install caqti-driver-mariadb
    test/package/check.sh mariadb postgresql
    ;;
esac

echo "veins.$VERSION: $MODE passed (files in $WORK)."
