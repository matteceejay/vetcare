#!/usr/bin/env bash
# DORA numbers from GitHub for the last N days (default 30). Needs the gh CLI, logged in.
#   Deployment frequency : successful app-ci runs on main (each one deploys to dev)
#   Lead time for changes: PR merged -> the app-ci run for that commit finished
#   Change failure rate  : see the Grafana "DORA and FinOps" dashboard (Argo Rollouts rollbacks)
#   MTTR                 : issues labelled "incident" (opened by the incident summarizer), open -> closed
set -euo pipefail
DAYS="${1:-30}"
REPO="$(grep -E '^GITHUB_REPO=' "$(dirname "$0")/../config.env" | cut -d= -f2 | awk '{print $1}')"
SINCE=$(python3 -c "import datetime as d;print((d.datetime.now(d.UTC)-d.timedelta(days=$DAYS)).strftime('%Y-%m-%dT%H:%M:%SZ'))")

runs=$(gh run list -R "$REPO" --workflow app-ci.yml --branch main --status success --limit 500 \
        --json headSha,updatedAt,createdAt --jq "[.[] | select(.createdAt >= \"$SINCE\")]")
prs=$(gh pr list -R "$REPO" --state merged --limit 500 --json mergedAt,mergeCommit --jq "[.[] | select(.mergedAt >= \"$SINCE\")]")
incidents=$(gh issue list -R "$REPO" --label incident --state closed --limit 500 --json createdAt,closedAt --jq "[.[] | select(.createdAt >= \"$SINCE\")]")

python3 - "$DAYS" "$runs" "$prs" "$incidents" <<'EOF'
import json, sys, statistics
from datetime import datetime
days, runs, prs, incidents = int(sys.argv[1]), *map(json.loads, sys.argv[2:])
t = lambda s: datetime.fromisoformat(s.replace("Z", "+00:00"))
done = {r["headSha"]: t(r["updatedAt"]) for r in runs}
lead = [(done[p["mergeCommit"]["oid"]] - t(p["mergedAt"])).total_seconds() / 60
        for p in prs if p.get("mergeCommit") and p["mergeCommit"]["oid"] in done]
mttr = [(t(i["closedAt"]) - t(i["createdAt"])).total_seconds() / 60 for i in incidents]
print(f"Last {days} days")
print(f"  Deployments to dev      : {len(runs)}  ({len(runs)/days:.1f} per day)")
print(f"  Lead time (median)      : {statistics.median(lead):.0f} min" if lead else "  Lead time               : no data")
print(f"  MTTR (median)           : {statistics.median(mttr):.0f} min over {len(mttr)} incidents" if mttr else "  MTTR                    : no closed incidents")
print("  Change failure rate     : see Grafana > DORA and FinOps")
EOF
