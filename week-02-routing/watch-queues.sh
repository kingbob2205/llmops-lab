#!/usr/bin/env bash
# Live view: running (█) and waiting (░) requests on each simulator pod, every second.
# Reads each pod's /metrics through the Kubernetes API (kubectl get --raw), no port-forward.
# These are gauges, a snapshot of the moment: with no load everything reads 0. Ctrl-C to stop.
# Warning: polling every second through the API server is expensive. In week 2 it pushed the kind node's load average to 15.
NS=llm-routing

bar() { local n=$1 ch=$2 s="" i; for ((i = 0; i < n; i++)); do s+="$ch"; done; printf '%s' "$s"; }

while true; do
  out="Live queue per pod   $(date +%T)   (█ running, ░ waiting)\n\n"
  pods=$(kubectl -n "$NS" get pods -l app=vllm-pool \
    -o jsonpath='{range .items[*]}{.metadata.name}={.metadata.labels.tier} {end}' 2>&1) || { echo "ERROR: $pods"; sleep 2; continue; }
  for entry in $pods; do
    pod=${entry%%=*}; tier=${entry#*=}
    if m=$(kubectl get --raw "/api/v1/namespaces/$NS/pods/$pod:8000/proxy/metrics" 2>&1); then
      r=$(awk '/^vllm:num_requests_running/{print int($2)}' <<<"$m")
      w=$(awk '/^vllm:num_requests_waiting/{print int($2)}' <<<"$m")
      out+=$(printf '%-7s %-27s running=%-2s waiting=%-3s %s%s' "$tier" "$pod" "${r:-?}" "${w:-?}" "$(bar "${r:-0}" █)" "$(bar "${w:-0}" ░)")"\n"
    else
      out+=$(printf '%-7s %-27s ERROR reading metrics: %s' "$tier" "$pod" "${m:0:60}")"\n"
    fi
  done
  clear
  printf '%b' "$out"
  sleep 1
done
