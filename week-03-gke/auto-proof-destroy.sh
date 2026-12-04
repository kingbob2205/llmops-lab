#!/usr/bin/env bash
# Waits for a GPU node, saves proof (nvidia-smi), and destroys everything. Nobody needs to be at the laptop.
# Written 2026-12-04, after an L4 node came up on 2026-12-03 and I missed it by 40 minutes.
# Usage: caffeinate -i ./auto-proof-destroy.sh "2026-12-04 23:00:00"
#   - Waits for the gpu-smoke pod to finish (Succeeded/Failed), or until the deadline.
#   - If it finished: saves its log, the pod and the nodes to logs/gpu-smoke-proof-<date>.log.
#   - Either way: live check, ./tf.sh destroy, live check after, and switches kubectl back to kind-llmops.
# Progress: logs/auto-<date>.log (one line per event).
set -uo pipefail
cd "$(dirname "$0")"
DEADLINE="${1:?usage: $0 \"YYYY-MM-DD HH:MM:SS\"}"
DAY=$(date +%Y-%m-%d)
LOG="logs/auto-$DAY.log"
PROOF="logs/gpu-smoke-proof-$DAY.log"
P=(--project=hazav-ai-infra-lab --billing-project=hazav-ai-infra-lab)
end=$(date -j -f "%Y-%m-%d %H:%M:%S" "$DEADLINE" +%s) || exit 2
say() { echo "$(date +%H:%M:%S) $*" | tee -a "$LOG"; }
mask() { sed -E 's/[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\/32/<IP>\/32/g'; }

live() {
  for r in "container clusters" "compute instances" "compute disks" "compute instance-groups managed" "compute addresses"; do
    # shellcheck disable=SC2086
    n=$(gcloud $r list "${P[@]}" --format="value(name)" 2>&1 | grep -c . )
    say "LIVE $1 $r: $n"
  done
}

say "START waiting for GPU, deadline $DEADLINE, context $(kubectl config current-context)"
result=timeout
seen=""
while [ "$(date +%s)" -lt "$end" ]; do
  phase=$(kubectl get pod gpu-smoke -o jsonpath='{.status.phase}' 2>&1)
  run=$(gcloud compute instances list "${P[@]}" --filter="(name~-l4- OR name~-t4-) AND status=RUNNING" \
        --format="value(name,zone.basename())" 2>/dev/null | tr '\n' ' ')
  if [ -n "$run" ] && [ "$run" != "$seen" ]; then say "GPU_VM_RUNNING $run"; seen="$run"; fi
  case "$phase" in
    Succeeded|Failed) result=$phase; break ;;
    *NotFound*) result=pod_gone; break ;;
  esac
  sleep 20
done
say "RESULT $result"

if [ "$result" = Succeeded ] || [ "$result" = Failed ]; then
  {
    echo "=== kubectl logs gpu-smoke ==="; kubectl logs gpu-smoke
    echo "=== pod ==="; kubectl get pod gpu-smoke -o wide
    kubectl get pod gpu-smoke -o jsonpath='created={.metadata.creationTimestamp} started={.status.startTime} finished={.status.containerStatuses[0].state.terminated.finishedAt} node={.spec.nodeName}{"\n"}'
    echo "=== nodes ==="
    kubectl get nodes -L cloud.google.com/gke-nodepool,topology.kubernetes.io/zone
    kubectl get nodes -o custom-columns='NAME:.metadata.name,CREATED:.metadata.creationTimestamp,GPU:.status.allocatable.nvidia\.com/gpu'
    echo "=== events ==="
    kubectl get events --field-selector involvedObject.name=gpu-smoke --sort-by=.lastTimestamp
  } > "$PROOF" 2>&1
  say "PROOF saved $PROOF: $(grep -m1 -oE 'NVIDIA [A-Za-z0-9]+[A-Za-z0-9 -]*' "$PROOF" | head -1)"
fi

live before
raw=$(mktemp)
for try in 1 2; do
  say "DESTROY try $try"
  ./tf.sh destroy -auto-approve -no-color > "$raw" 2>&1
  rc=$?
  mask < "$raw" > "logs/destroy-$DAY.log"
  say "DESTROY exit $rc: $(grep -E 'Destroy complete|Error' "logs/destroy-$DAY.log" | head -2 | tr '\n' ' ')"
  [ "$rc" -eq 0 ] && break
  sleep 120
done
live after
kubectl config use-context kind-llmops >/dev/null 2>&1 && say "kubectl context: $(kubectl config current-context)"
say "DONE result=$result destroy_rc=$rc"
