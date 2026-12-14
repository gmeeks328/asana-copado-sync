#!/usr/bin/env bash
# Deploys force-app to an org and runs every Apex test that ships with the sync.
#
#   scripts/deploy.sh <org alias> [--dry-run]
#
# --dry-run validates the deploy and runs the tests without saving anything.
#
# While polling or the nightly check is scheduled, Salesforce refuses to deploy the two scheduler
# classes (AsanaPollSchedule, AsanaNightlyCheckSchedule), even unchanged, and fails the whole
# deploy. They resolve their jobs by name, so nothing else depends on them being redeployed: when
# the org has Asana jobs scheduled, they are left out and everything else deploys as usual.
set -euo pipefail

ORG="${1:?usage: scripts/deploy.sh <org alias> [--dry-run]}"
MODE=start
if [ "${2:-}" = "--dry-run" ]; then
    MODE=validate
fi

cd "$(dirname "$0")/.."
DIR=force-app/main/default

SCHEDULED=$(sf data query --target-org "$ORG" --json \
    --query "SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name LIKE 'Asana%'" |
    node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>console.log(JSON.parse(s).result?.totalSize ?? 0))')

ARGS=()
if [ "$SCHEDULED" -gt 0 ]; then
    echo "The org has $SCHEDULED Asana job(s) scheduled: leaving AsanaPollSchedule and AsanaNightlyCheckSchedule out."
    for path in "$DIR"/*; do
        [ "$path" = "$DIR/classes" ] || ARGS+=(--source-dir "$path")
    done
    for cls in "$DIR"/classes/*.cls; do
        case "$cls" in
            */AsanaPollSchedule.cls | */AsanaNightlyCheckSchedule.cls) ;;
            *) ARGS+=(--source-dir "$cls") ;;
        esac
    done
else
    ARGS+=(--source-dir force-app)
fi

TESTS=()
for test in "$DIR"/classes/*Test.cls; do
    TESTS+=("$(basename "$test" .cls)")
done

sf project deploy "$MODE" "${ARGS[@]}" --target-org "$ORG" \
    --test-level RunSpecifiedTests --tests "${TESTS[@]}" --wait 30
