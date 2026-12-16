#!/usr/bin/env bash
# Vaccination spike demo: runs the load test and records pods and nodes every 15 seconds
# into demo/evidence/spike-<time>.csv so you have numbers to show.
#
#   scripts/spike-demo.sh            # dev, peak 400 users
#   PEAK=800 scripts/spike-demo.sh dev
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENV="${1:-dev}"
K="kubectl --context vetcare-$ENV"
command -v k6 >/dev/null || { echo "install k6: brew install k6"; exit 1; }

HOST=$($K -n vetcare get ingress vetcare-api -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
[[ -z "$HOST" ]] && { echo "No load balancer yet. Is vetcare-api deployed?"; exit 1; }

mkdir -p "$ROOT/demo/evidence"
OUT="$ROOT/demo/evidence/spike-$(date +%Y%m%d-%H%M).csv"
echo "time,ready_pods,hpa_desired,nodes_total,nodes_spot,nodes_arm64" > "$OUT"

record() {
  while true; do
    ready=$($K -n vetcare get pods -l app.kubernetes.io/name=vetcare-api --no-headers 2>/dev/null | grep -c ' 1/1 ' || true)
    desired=$($K -n vetcare get hpa vetcare-api -o jsonpath='{.status.desiredReplicas}' 2>/dev/null || echo 0)
    nodes=$($K get nodes --no-headers | wc -l | tr -d ' ')
    spot=$($K get nodes -l karpenter.sh/capacity-type=spot --no-headers 2>/dev/null | wc -l | tr -d ' ')
    arm=$($K get nodes -l kubernetes.io/arch=arm64 --no-headers 2>/dev/null | wc -l | tr -d ' ')
    echo "$(date +%T),$ready,$desired,$nodes,$spot,$arm" | tee -a "$OUT"
    sleep 15
  done
}
record &
RECORDER=$!
trap 'kill $RECORDER 2>/dev/null' EXIT

echo "Load testing http://$HOST  (open the Grafana dashboard 'VetCare - Vaccination spike')"
k6 run -e BASE_URL="http://$HOST" -e PEAK="${PEAK:-400}" --summary-export "${OUT%.csv}-k6.json" "$ROOT/load-test/vaccination-spike.js"

echo "Evidence saved: $OUT and ${OUT%.csv}-k6.json"
