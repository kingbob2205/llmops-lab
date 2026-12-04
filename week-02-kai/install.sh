#!/usr/bin/env bash
# Week 2, step 3: KAI Scheduler on kind, with fake GPUs (an M1 has no real GPU).
# 1. run:ai's fake-gpu-operator advertises 2 fake Tesla-K80 cards on the node (nvidia.com/gpu=2).
# 2. KAI Scheduler schedules by queues with quotas, and can reclaim resources from a queue that took more than its quota.
set -euo pipefail
NODE=llmops-control-plane

echo "== 1/3 fake GPUs"
kubectl label node "$NODE" run.ai/simulated-gpu-node-pool=default --overwrite
helm upgrade -i gpu-operator oci://ghcr.io/run-ai/fake-gpu-operator/fake-gpu-operator \
  --namespace gpu-operator --create-namespace --version 0.2.1 --wait --timeout 12m

echo "== 2/3 KAI Scheduler"
helm upgrade -i kai-scheduler oci://ghcr.io/kai-scheduler/kai-scheduler/kai-scheduler \
  -n kai-scheduler --create-namespace --version 0.19.1 --wait --timeout 12m

echo "== 3/3 check"
for i in $(seq 1 30); do
  gpus=$(kubectl get node "$NODE" -o jsonpath='{.status.allocatable.nvidia\.com/gpu}')
  [ -n "$gpus" ] && break
  sleep 5
done
echo "GPUs on $NODE: ${gpus:-NONE}"
kubectl get pods -n gpu-operator
kubectl get pods -n kai-scheduler
kubectl get queues.scheduling.run.ai
