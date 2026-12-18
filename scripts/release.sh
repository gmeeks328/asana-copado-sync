#!/usr/bin/env bash
# Builds a version of the "Asana Copado Sync" unlocked package from force-app and prints its
# install links. See docs/PACKAGING.md.
#
#   scripts/release.sh <dev hub alias>                 build a beta version (with code coverage)
#   scripts/release.sh <dev hub alias> --promote 04t…  promote a beta version to released
#
# A build takes 10 to 30 minutes: Salesforce installs the Copado dependency into a build org and
# runs every Apex test there. Only versions built with code coverage (75% or more) can be promoted.
# Promoted versions install in production and can never be deleted; later versions supersede them.
set -euo pipefail

HUB="${1:?usage: scripts/release.sh <dev hub alias> [--promote <04t version id>]}"
PACKAGE="Asana Copado Sync"

cd "$(dirname "$0")/.."

links() {
    echo "Install in production or a Developer Edition org:"
    echo "  https://login.salesforce.com/packaging/installPackage.apexp?p0=$1"
    echo "Install in a sandbox:"
    echo "  https://test.salesforce.com/packaging/installPackage.apexp?p0=$1"
}

if [ "${2:-}" = "--promote" ]; then
    VERSION="${3:?usage: scripts/release.sh <dev hub alias> --promote <04t version id>}"
    sf package version promote --package "$VERSION" --target-dev-hub "$HUB" --no-prompt
    links "$VERSION"
    exit 0
fi

RESULT=$(sf package version create --package "$PACKAGE" --installation-key-bypass --code-coverage \
    --target-dev-hub "$HUB" --wait 60 --json) || {
    echo "$RESULT"
    exit 1
}
VERSION=$(echo "$RESULT" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>console.log(JSON.parse(s).result.SubscriberPackageVersionId))')

sf package version report --package "$VERSION" --target-dev-hub "$HUB" --verbose |
    grep -Ei 'version number|code coverage|coverage met|validation' || true
links "$VERSION"
echo
echo "sfdx-project.json now lists this version under packageAliases: commit it."
echo "Promote it once it is verified:  scripts/release.sh $HUB --promote $VERSION"
