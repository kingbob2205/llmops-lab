#!/usr/bin/env bash
# Week 3, step 2, fully automated end to end: waits for a GPU, brings up vLLM, runs GuideLLM, saves results and destroys everything.
# Written 2026-12-04, after an L4 was grabbed at 18:40 and destroyed before I got to run vLLM on it.
# Usage (after ./tf.sh apply and get-credentials): caffeinate -i ./auto-step2.sh "2026-12-04 23:00:00"
# Progress: logs/auto-step2-<date>.log. Results: results/.
set -uo pipefail
cd "$(dirname "$0")"
DEADLINE="${1:?usage: $0 \"YYYY-MM-DD HH:MM:SS\"}"
DAY=$(date +%Y-%m-%d)
LOG="logs/auto-step2-$DAY.log"
mkdir -p results
P=(--project=hazav-ai-infra-lab --billing-project=hazav-ai-infra-lab)
end=$(date -j -f "%Y-%m-%d %H:%M:%S" "$DEADLINE" +%s) || exit 2
say() { echo "$(date +%H:%M:%S) $*" | tee -a "$LOG"; }
mask() { sed -E 's/[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\/32/<IP>\/32/g'; }
live() {
  for r in "container clusters" "compute instances" "compute disks" "compute instance-groups managed" "compute addresses"; do
    # shellcheck disable=SC2086
    say "LIVE $1 $r: $(gcloud $r list "${P[@]}" --format="value(name)" 2>&1 | grep -c .)"
  done
}
smi() { kubectl exec deploy/vllm -- /usr/local/nvidia/bin/nvidia-smi 2>&1; }

ctx=$(kubectl config current-context)
case "$ctx" in gke_hazav-ai-infra-lab_*) ;; *) say "ERROR wrong kubectl context: $ctx"; exit 3 ;; esac
say "START step2, deadline $DEADLINE, context $ctx"
kubectl apply -f k8s/vllm.yaml 2>&1 | tee -a "$LOG"

# --- 1. Wait for vLLM to be Ready (includes: free GPU, ~11GB image pull, model download) ---
stage=wait_gpu; seen=""; last_phase=""
while [ "$(date +%s)" -lt "$end" ]; do
  run=$(gcloud compute instances list "${P[@]}" --filter="(name~-l4- OR name~-t4-) AND status=RUNNING" \
        --format="value(name,zone.basename())" 2>/dev/null | tr '\n' ' ')
  [ -n "$run" ] && [ "$run" != "$seen" ] && { say "GPU_VM_RUNNING $run"; seen="$run"; }
  ph=$(kubectl get pods -l app=vllm -o jsonpath='{.items[0].status.phase}/{.items[0].status.containerStatuses[0].state}' 2>&1 | cut -c1-120)
  [ "$ph" != "$last_phase" ] && { say "VLLM_POD $ph"; last_phase="$ph"; }
  if [ "$(kubectl get deploy vllm -o jsonpath='{.status.readyReplicas}' 2>/dev/null)" = "1" ]; then stage=ready; break; fi
  # Safety: if vLLM keeps crashing, don't leave a GPU running until the deadline
  rs=$(kubectl get pods -l app=vllm -o jsonpath='{.items[0].status.containerStatuses[0].restartCount}' 2>/dev/null)
  if [ "${rs:-0}" -ge 3 ]; then stage=crashloop; kubectl logs deploy/vllm --previous --tail=80 > "results/vllm-crash-$DAY.log" 2>&1; break; fi
  sleep 20
done
say "STAGE $stage"

if [ "$stage" = ready ]; then
  node=$(kubectl get pods -l app=vllm -o jsonpath='{.items[0].spec.nodeName}')
  say "VLLM_READY on $node ($(kubectl get node "$node" -o jsonpath='{.metadata.labels.cloud\.google\.com/gke-nodepool} {.metadata.labels.topology\.kubernetes\.io/zone} {.metadata.labels.cloud\.google\.com/gke-accelerator}'))"
  { echo "=== node ==="; kubectl get node "$node" -L cloud.google.com/gke-nodepool,topology.kubernetes.io/zone,cloud.google.com/gke-accelerator
    echo "=== pod ==="; kubectl get pods -l app=vllm -o wide
    echo "=== nvidia-smi (idle, model loaded) ==="; smi
    echo "=== vllm log (tail) ==="; kubectl logs deploy/vllm --tail=40; } > "results/vllm-ready-$DAY.log" 2>&1
  say "PROOF results/vllm-ready-$DAY.log: $(grep -m1 -oE 'NVIDIA [A-Z][A-Za-z0-9]+' "results/vllm-ready-$DAY.log")"

  # --- 2. GuideLLM ---
  kubectl delete job guidellm --ignore-not-found >/dev/null 2>&1
  kubectl apply -f k8s/guidellm-job.yaml 2>&1 | tee -a "$LOG"
  say "GUIDELLM started"
  sleep 150
  { echo "=== nvidia-smi under load ($(date +%H:%M:%S)) ==="; smi; } >> "results/vllm-ready-$DAY.log" 2>&1
  for _ in $(seq 1 120); do
    st=$(kubectl get job guidellm -o jsonpath='{.status.succeeded}/{.status.failed}' 2>/dev/null)
    case "$st" in 1/*|*/1) break ;; esac
    sleep 15
  done
  say "GUIDELLM job status succeeded/failed = $st"
  kubectl logs job/guidellm > "results/guidellm-raw-$DAY.log" 2>&1
  sed -n '/===CSV_BEGIN===/,/===CSV_END===/p' "results/guidellm-raw-$DAY.log" | sed '1d;$d' > "results/week3-l4-$DAY.csv"
  sed -n '/===JSON_GZ_B64_BEGIN===/,/===JSON_GZ_B64_END===/p' "results/guidellm-raw-$DAY.log" | sed '1d;$d' \
    | base64 -d 2>/dev/null | gunzip > "results/week3-l4-$DAY.json" 2>/dev/null
  if python3 -I summarize.py "results/week3-l4-$DAY.json" > "results/week3-l4-$DAY.md" 2>&1; then
    say "RESULTS results/week3-l4-$DAY.md"; cat "results/week3-l4-$DAY.md" >> "$LOG"
  else
    say "ERROR no parsable results, see results/guidellm-raw-$DAY.log"
  fi
  sed -n '/===METRICS_AFTER===/,/===CSV_BEGIN===/p' "results/guidellm-raw-$DAY.log" >> "$LOG"
  kubectl logs deploy/vllm --tail=60 > "results/vllm-after-$DAY.log" 2>&1
fi

# --- 3. Destroy ---
live before
raw=$(mktemp)
for try in 1 2; do
  say "DESTROY try $try"
  ./tf.sh destroy -auto-approve -no-color > "$raw" 2>&1
  rc=$?
  mask < "$raw" > "logs/destroy-step2-$DAY.log"
  say "DESTROY exit $rc: $(grep -E 'Destroy complete|Error' "logs/destroy-step2-$DAY.log" | head -2 | tr '\n' ' ')"
  [ "$rc" -eq 0 ] && break
  sleep 120
done
live after
kubectl config use-context kind-llmops >/dev/null 2>&1 && say "kubectl context: $(kubectl config current-context)"
say "DONE stage=$stage destroy_rc=$rc"
