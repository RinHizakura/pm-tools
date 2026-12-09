#!/bin/sh
# Print rpm_scan.sh hits whose id is not in findings.json (exit 1 if any).
# Usage, from the kernel tree root: rpm_scan.sh drivers | rpm_check.sh
json=${1:-$(dirname "$0")/findings.json}
ids=$(jq -r 'keys[]' "$json") || exit 2
awk -v ids="$ids" '
BEGIN { n = split(ids, a, "\n"); for (i = 1; i <= n; i++) known[a[i]] }
!($1 in known) { print; bad = 1 }
END { exit bad }'
