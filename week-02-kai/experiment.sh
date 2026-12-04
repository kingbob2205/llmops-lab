#!/usr/bin/env bash
# The KAI reclaim experiment, in two clear stages. Output is saved to logs/experiment.log.
set -uo pipefail
cd "$(dirname "$0")"
mkdir -p logs
exec > >(tee logs/experiment.log) 2>&1

show() {
  kubectl -n kai-lab get pods -o custom-columns='POD:.metadata.name,TEAM:.metadata.labels.kai\.scheduler/queue,STATUS:.status.phase' --sort-by=.metadata.name
}

echo "### Queues: team-a and team-b, 1 guaranteed GPU each. The node has 2 GPUs."
kubectl apply -f k8s/queues.yaml

echo
echo "### STAGE 1 ($(date +%T)): Team A starts a batch job: 2 pods, 1 GPU each (preemptible)"
kubectl apply -f k8s/team-a.yaml
# Wait until both Team A pods exist AND are Ready (kubectl wait fails if the pods don't exist yet).
for i in $(seq 1 60); do
  ready=$(kubectl -n kai-lab get pods -l app=team-a-batch -o jsonpath='{range .items[*]}{.status.containerStatuses[0].ready}{"\n"}{end}' 2>/dev/null | grep -c true)
  [ "$ready" -eq 2 ] && break
  sleep 3
done
[ "$ready" -eq 2 ] || { echo "STOP: Team A has $ready/2 ready pods after 3 minutes"; show; kubectl -n kai-lab get events | tail -10; exit 1; }
show

echo
echo "### STAGE 2 ($(date +%T)): Team B starts live inference: 1 pod, 1 GPU. Watching for 90 seconds..."
kubectl apply -f k8s/team-b.yaml
for i in $(seq 1 18); do
  sleep 5
  echo "--- $(date +%T)"
  show
done

echo
echo "### What the scheduler did (events in kai-lab):"
kubectl -n kai-lab get events --sort-by=.lastTimestamp -o custom-columns='TIME:.lastTimestamp,REASON:.reason,OBJECT:.involvedObject.name,MESSAGE:.message' | tail -15
