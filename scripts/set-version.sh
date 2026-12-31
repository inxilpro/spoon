#!/bin/sh
# Writes a version into the four places Spoon keeps it: `version` in package.blood, the
# command's version in src/main.blood, AGENT_VERSION in src/agent.blood (the companion the app
# downloads) and VERSION in scripts/install-companion.sh. The release workflow runs it with the
# version it picked; feature work never edits these lines.
#
# Usage: scripts/set-version.sh X.Y.Z
set -eu

VERSION="${1:-}"
case "$VERSION" in
  [0-9]*.[0-9]*.[0-9]*) ;;
  *) echo "usage: $0 X.Y.Z" >&2; exit 2 ;;
esac
cd "$(dirname "$0")/.."

perl -pi -e 's/^(\s*version:\s*")[^"]+(")/${1}'"$VERSION"'${2}/' package.blood
perl -pi -e 's/^(\@cli\.Command\(name: "spoon", version: ")[^"]+(")/${1}'"$VERSION"'${2}/' src/main.blood
perl -pi -e 's/^(pub const AGENT_VERSION: str = ")[^"]+(")/${1}'"$VERSION"'${2}/' src/agent.blood
perl -pi -e 's/^(VERSION=")[^"]+(")/${1}'"$VERSION"'${2}/' scripts/install-companion.sh

grep -q "^    version: \"$VERSION\"" package.blood
grep -q "version: \"$VERSION\", about:" src/main.blood
grep -q "^pub const AGENT_VERSION: str = \"$VERSION\"" src/agent.blood
grep -q "^VERSION=\"$VERSION\"" scripts/install-companion.sh
