# llmops-lab

Hands-on AI infrastructure and LLMOps: serving, benchmarking and operating LLM inference on Kubernetes, from a $0 laptop setup to real GPUs on GKE. Built in public over 90 days, one measured step at a time.

Every number in this repo comes from a real run, and the raw output sits next to the chart it feeds.

| Stage | What | Status |
|---|---|---|
| Week 1 | vLLM simulator on Docker and kind, benchmarked with GuideLLM ($0) | ✅ Done |
| Week 2 | Load-aware routing with llm-d's endpoint picker (Gateway API Inference Extension), Prometheus + Grafana ($0) | ✅ Done |
| Next | KAI Scheduler: GPU queues and fair share between teams ($0) | Next |
| Weeks 3–4 | Terraform: zonal GKE + NVIDIA L4 on spot. Same benchmark against real vLLM | Planned |
| Month 2 | llm-d or KServe, autoscaling on vLLM metrics, DCGM, LiteLLM + Langfuse + OpenTelemetry, vLLM vs SGLang | Planned |
| Month 3 | GPU FinOps: cost per million tokens, L4 spot vs on-demand vs serverless GPU vs a commercial API | Planned |

---

## Week 1: a vLLM simulator on a laptop

[llm-d-inference-sim](https://github.com/llm-d/llm-d-inference-sim) mimics vLLM's OpenAI-compatible API and its Prometheus metrics (`vllm:num_requests_waiting`, `vllm:kv_cache_usage_perc`, …) without loading a model or needing a GPU. I ran it on Docker, then inside a [kind](https://kind.sigs.k8s.io/) cluster, and load-tested it with [GuideLLM](https://github.com/vllm-project/guidellm), all on an M1 MacBook with 16 GB.

### Result 1: the batching knee

![Output throughput and time to first token versus concurrent requests](week-01-local-sim/charts/knee.svg)

| Concurrent | TTFT mean (ms) | TTFT p95 (ms) | ITL mean (ms) | Output tok/s | Req/s |
|---:|---:|---:|---:|---:|---:|
| 1 | 207.3 | 217.7 | 22.0 | 42.5 | 0.3 |
| 2 | 203.2 | 207.8 | 22.1 | 84.7 | 0.6 |
| 4 | 203.3 | 209.8 | 22.1 | 169.5 | 1.2 |
| 5 | 203.5 | 205.5 | 22.1 | 212.4 | 1.5 |
| 8 | 1,808.5 | 3,261.4 | 22.2 | 211.6 | 1.5 |
| 16 | 5,615.6 | 9,224.1 | 22.1 | 212.5 | 1.5 |

256 input tokens, 128 output tokens, 30 seconds per stage. The table is generated from the raw GuideLLM JSON by `scripts/make_charts.py`.

**What it shows:** the simulator runs at most 5 sequences at once (`max-num-seqs=5`, its default). Up to 5 concurrent requests, throughput scales linearly and time to first token stays flat at the configured ~200 ms. Past 5, throughput stops growing and every extra request waits in a queue. Inter-token latency stays at 22 ms, so decoding isn't slower; the users are just waiting longer to start. At 16 concurrent users, TTFT is 5.6 s on average and 9.2 s at p95.

Throughput is what the server delivers. TTFT is what one user waits. A capacity plan needs both, and the knee tells you where one stops paying for the other.

> **Caveat:** the simulator doesn't run a model. The 200 ms TTFT and 20 ms inter-token latency are parameters I configured, so these numbers show scheduling and queueing behavior, not GPU performance. Weeks 3–4 repeat the same benchmark against vLLM on a real L4 GPU.

### Result 2: a memory limit set from measurement

![Pod memory working set during a 512-concurrency load test, against a 40Mi limit](week-01-local-sim/charts/memory.svg)

Before the load test I guessed the pod would need about 330Mi to hold 512 concurrent requests. The measured peak working set was **34.1 MiB** (`kubectl top`, every ~2 s). Queued requests are cheap; on a real vLLM server memory goes to the model weights and the KV cache, and the simulator has neither.

I set the limit to **40Mi** (~15% headroom over the peak). Under 512 concurrent requests: 0 restarts, no OOMKilled, 188.9 output tokens/s.

### Raw GuideLLM output

![GuideLLM console output: latency and throughput tables](week-01-local-sim/charts/guidellm-console.png)

Raw files: [`guidellm-concurrent.json`](week-01-local-sim/results/guidellm-concurrent.json), [`guidellm-concurrent.csv`](week-01-local-sim/results/guidellm-concurrent.csv), [`guidellm-console.txt`](week-01-local-sim/results/guidellm-console.txt), [`memory-512-limit40.tsv`](week-01-local-sim/results/memory-512-limit40.tsv).

### Things I learned the hard way

1. **Abandoned requests poison the next benchmark.** My first run used GuideLLM's `sweep` profile. Its 512-request throughput stage left 507 requests on the server that the client had already given up on. The server kept working through them, so all 8 constant-rate stages that followed completed **0** requests. Fix: drain the queue between runs, and check whether your server cancels work when a client disconnects.
2. **Gauges are snapshots.** After a single test request, `vllm:num_requests_waiting` and `vllm:kv_cache_usage_perc` both read 0, because a 13 ms request had already finished. They only move under load: during the 512-concurrency run there were 5 requests running and 462 waiting.
3. **`kind load docker-image` failed** with `content digest not found`. The node pulled the image from ghcr.io on its own, which is fine for a public image, but it's worth knowing before you rely on it for a local build.

### Run it yourself

On an Apple Silicon Mac:

```bash
brew install colima docker kind kubernetes-cli helm
colima start --cpu 4 --memory 6
```

The simulator on Docker:

```bash
docker run --rm -p 8000:8000 ghcr.io/llm-d/llm-d-inference-sim:v0.11.2 \
  --model Qwen/Qwen2.5-0.5B-Instruct --port 8000 \
  --time-to-first-token 200ms --inter-token-latency 20ms
```

```bash
curl -s http://localhost:8000/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"model":"Qwen/Qwen2.5-0.5B-Instruct","messages":[{"role":"user","content":"hi"}]}'
curl -s http://localhost:8000/metrics | grep -E "vllm:kv_cache_usage_perc|vllm:num_requests_waiting"
```

The benchmark:

```bash
pip install "guidellm[recommended]"
guidellm run --backend kind=openai_http,target=http://localhost:8000 \
  --profile kind=concurrent --override 'profile.streams' 1,2,4,5,8,16 \
  --constraint kind=max_duration,seconds=30 \
  --data kind=synthetic_text,prompt_tokens=256,output_tokens=128
```

The same thing on Kubernetes:

```bash
kind create cluster --name llmops
kubectl apply -f week-01-local-sim/k8s/vllm-sim.yaml
kubectl port-forward svc/vllm-sim 8000:8000
```

Rebuild the charts and the table from the raw results (Python 3, no dependencies):

```bash
python3 scripts/make_charts.py
```

[`k8s/vllm-sim.yaml`](week-01-local-sim/k8s/vllm-sim.yaml) is the [upstream manifest](https://github.com/llm-d/llm-d-inference-sim/blob/main/manifests/deployment.yaml) trimmed for an M1: the heavy tokenizer sidecar is removed, the image is pinned, and the resource limits come from the measurements above.

Versions: colima 0.10.3, Docker 29.10.1, kind 0.33.0 (node v1.37.0), kubectl 1.37.3, Helm 4.3.2, GuideLLM 0.8.1, llm-d-inference-sim v0.11.2.

---

## Week 2: load-aware routing, and monitoring that lies

Three simulator replicas behind two different front doors. Two are "strong" (`max-num-seqs=5`) and one is deliberately "weak" (`max-num-seqs=2`), so the pool has 12 concurrent slots. The same load, 12 concurrent streaming requests for 60 seconds, goes through each door:

- **A plain Kubernetes Service.** kube-proxy picks a random pod for every connection, blind to load.
- **llm-d's endpoint picker (EPP)**, in standalone mode. Envoy runs as a sidecar and asks the EPP over `ext_proc` which pod should take each request. The EPP scrapes every pod's `/metrics` every 50 ms and scores pods by queue depth, KV-cache utilization and prefix-cache affinity. The pool is a [Gateway API Inference Extension](https://github.com/kubernetes-sigs/gateway-api-inference-extension) `InferencePool`, and the router is [llm-d-router](https://github.com/llm-d/llm-d-router) v1.0.0.

### Result 1: the router decides the tail

![p90 time to first token, share of requests sent to the weak pod, and output throughput: Kubernetes Service versus llm-d endpoint picker](week-02-routing/charts/routing-comparison.png)

| Route | Requests OK | TTFT p50 | TTFT p90 | TTFT p99 | Over 1 s | Output tok/s | Requests per pod (strong / strong / weak) |
|---|---:|---:|---:|---:|---:|---:|---|
| Service | 247 | 204 ms | 4,593 ms | 7,635 ms | 36% | 215 | 74 / 82 / 91 |
| EPP | 319 | 225 ms | 1,033 ms | 3,611 ms | 10.3% | 276 | 136 / 128 / 55 |
| EPP, rerun¹ | 401 | 211 ms | 1,349 ms | 2,982 ms | 12% | 335 | 168 / 165 / 68 |

0 failed requests in every run. TTFT is measured by the client, from sending the request to the first streamed chunk. Requests per pod come from each pod's `vllm:request_success_total` counter, read before and after the run. Raw output: [`results/`](week-02-routing/results/).

¹ Run later, with Prometheus and Grafana installed, after I stopped my 1-second metric pollers (see surprise 3 below).

**What it shows:** the median barely moves (204 vs 225 ms; the extra hop through Envoy and the EPP costs about 20 ms). The tail is where routing matters. The Service gives each pod about a third of the requests, whatever its capacity. The weak pod has 17% of the slots but got 37% of the requests, so a queue built up there. The EPP sent it 17%, matching its capacity, and the same three replicas produced 28% more tokens.

**What the router costs:** under this load the EPP used 8–16% of a core and 25–27 MB, and Envoy 6–11% of a core and 17–18 MB ([`crictl stats`](week-02-routing/logs/epp-crictl-stats.log), 6 samples). That's about a quarter of a core and 44 MB for 28% more tokens from the same pool.

**Still open:** even with the EPP, 10% of requests waited more than a second. My hypothesis, not tested yet: the EPP doesn't know each pod's capacity, so it only sees a weak pod after a queue has formed there (`num_requests_waiting > 0`). It's also possible that `prefix-cache-scorer`, which has the highest default weight (3), pulls requests toward one pod, because all my prompts start with the same template.

### Result 2: three surprises from Prometheus and Grafana

[kube-prometheus-stack](https://github.com/prometheus-community/helm-charts/tree/main/charts/kube-prometheus-stack) 94.4.0, slimmed down for a 6 GB VM (no Alertmanager, node-exporter or default rules), a PodMonitor on the simulator pods, and a dashboard generated as code: [`make_dashboard.py`](week-02-routing/k8s/make_dashboard.py) writes a ConfigMap that the Grafana sidecar loads.

![Grafana dashboard: waiting and running requests per pod, finish rate, p90 queue time and p90 server-side TTFT](week-02-routing/charts/grafana-dashboard.jpg)

1. **A 30-second scrape misses short spikes.** Prometheus saw a peak of 6 waiting requests on the weak pod, while my 1-second sampler saw 8. On one strong pod Prometheus saw 0, and there were up to 2. A gauge only records the moment it's scraped. Counters and histograms accumulate every event in between, so they miss nothing. ([`waiting-1s-samples.log`](week-02-routing/logs/waiting-1s-samples.log))
2. **Server-side TTFT doesn't include queue time.** `vllm:time_to_first_token_seconds` stayed at about 235 ms on every pod while clients waited seconds. Queue time is a separate histogram, `vllm:request_queue_time_seconds`: over 10 minutes, the weak pod's p90 was 7,306 ms. A user feels queue time plus server TTFT, so the dashboard shows both.
3. **My own monitoring slowed the system down.** A second EPP run came out much worse: p50 781 ms, p90 4,889 ms, and only 113 requests. The kind node's load average hit 15 on 4 cores. At the time, two loops were reading all 3 pods' metrics every second through the API server ([`watch-queues.sh`](week-02-routing/watch-queues.sh) and my sampler). I stopped them and reran: load average 2–5, p90 1,349 ms, 401 requests ([`loadavg-epp-rerun.log`](week-02-routing/logs/loadavg-epp-rerun.log)). Reading metrics through the API server is expensive; Prometheus scrapes the pods directly, every 30 seconds. Not tested yet: why the EPP path suffered and the Service path didn't. My guess is that it has more CPU-bound parts (Envoy, a gRPC call to the EPP for every request, and scraping every 50 ms).

Resource use right after the load (one `crictl stats` sample): Grafana about 10% of a core and 324 MB, Prometheus about 4% and 218 MB, kube-apiserver about 26% and 613 MB.

> **Caveat:** as in week 1, the simulator doesn't run a model. These numbers show scheduling and queueing behavior, not GPU performance.

### Run week 2 yourself

On the kind cluster from week 1, the CRDs and the pool:

```bash
kubectl apply -f https://github.com/kubernetes-sigs/gateway-api-inference-extension/releases/download/v1.6.2/manifests.yaml
kubectl apply -f week-02-routing/k8s/sim-pool.yaml
```

The router (standalone chart, so no Gateway controller is needed):

```bash
git clone --depth 1 --branch v1.0.0 https://github.com/llm-d/llm-d-router.git
helm dependency build llm-d-router/config/charts/llm-d-router-standalone
helm upgrade -i router llm-d-router/config/charts/llm-d-router-standalone \
  -n llm-routing -f week-02-routing/k8s/router-values.yaml --wait
```

The load generator runs inside the cluster, because a port-forward to a Service sticks to one pod:

```bash
kubectl -n llm-routing create configmap loadgen --from-file=week-02-routing/loadgen/loadgen.py
kubectl apply -f week-02-routing/k8s/loadgen.yaml
kubectl -n llm-routing get pods -l app=vllm-pool -o wide
```

```bash
kubectl -n llm-routing exec loadgen -- python /scripts/loadgen.py --url http://vllm-pool:8000 \
  --concurrency 12 --duration 60 --pods <pod-ip-1>,<pod-ip-2>,<pod-ip-3> --label service
kubectl -n llm-routing exec loadgen -- python /scripts/loadgen.py --url http://router-epp:8081 \
  --concurrency 12 --duration 60 --pods <pod-ip-1>,<pod-ip-2>,<pod-ip-3> --label epp
```

Monitoring:

```bash
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm upgrade -i mon prometheus-community/kube-prometheus-stack --version 94.4.0 \
  -n monitoring --create-namespace -f week-02-routing/k8s/monitoring-values.yaml --wait
kubectl apply -f week-02-routing/k8s/podmonitor.yaml
python3 week-02-routing/k8s/make_dashboard.py && kubectl apply -f week-02-routing/k8s/dashboard-llm-routing.yaml
kubectl -n monitoring port-forward svc/mon-grafana 3000:80
```

Versions: Gateway API Inference Extension CRDs v1.6.2, llm-d-router v1.0.0 (commit b9393d1a), kube-prometheus-stack 94.4.0, llm-d-inference-sim v0.11.2.

---

## How I built this with Claude Code

[Claude Code](https://claude.com/claude-code) did the typing: installs, YAML, scripts, running commands and collecting output. I kept the parts that don't delegate well: predicting, deciding and diagnosing.

That split is deliberate. In a [controlled study by Anthropic](https://www.anthropic.com/research/AI-assistance-coding-skills), developers who learned a new library with AI assistance scored lower on a comprehension quiz than those who didn't, and the biggest gap was in debugging. Debugging is exactly what an infrastructure interview tests, so I set the workflow up to keep the thinking on my side.

Every step runs through the same loop:

1. **Predict.** Before each significant run, I write down what I expect to happen.
2. **Build.** Claude Code runs it and shows the raw output.
3. **Explain back.** I explain what happened and why in two sentences, and get corrected.
4. **Break and fix.** The agent breaks something without telling me what, and I diagnose it with my own commands.
5. **Quiz.** Interview-style questions on what I just built.

Decisions stay with me: resource limits, SLO targets, autoscaling thresholds, the cost-per-token formula, and model or quantization choices.

### Prediction log

I'm keeping my wrong predictions in, because they're where the learning happened.

| Step | My prediction | What actually happened |
|---|---|---|
| `colima start`, then `docker ps` | "No idea" | colima booted a Linux VM (Ubuntu 24.04, aarch64) through macOS Virtualization.framework. The `docker` CLI on the Mac talks to the daemon inside it over a socket. Empty table: nothing was running yet. |
| First request to the simulator | An error, since no model image was installed | HTTP 200 in 13 ms with random text. The simulator never loads a model. |
| More concurrent requests | Latency goes up, throughput goes down | Latency up ✓. Throughput went **up 5×** ✗, until `max-num-seqs`, then flat. |
| Where kind runs | On the colima VM | ✓, and the whole cluster is a single Docker container (`llmops-control-plane`). |
| Pod memory for 512 concurrent requests | ~330Mi | 38.6 MiB peak on the first run, 34.1 MiB with the 40Mi limit. |
| Week 2: Service vs EPP, with one weak pod | TTFT goes up a lot through the Service, since it can't see the weak pod. Lower through the EPP | ✓ on direction, but the difference was in the tail, not the median: p90 4.6 s → 1.0 s, p50 204 → 225 ms. |
| Week 2: Grafana vs a live 1-second view in the terminal | The graphs will look different | ✓. Prometheus scrapes every 30 s and missed short spikes: 6 waiting on the weak pod, where the 1-second view saw 8. |

**Break-and-fix drill:** the Docker context was silently switched to `default` while colima was running. It took me 13 minutes and one hint. I started with `ping` and `traceroute`; the error message itself named the socket path the client was trying to reach. Lesson: read the error before reaching for network tools.

---

## About

**Hazav Ogdan**, Cloud & DevOps Engineer · Google Cloud Professional Cloud Architect, building toward LLM inference and GPU FinOps on Kubernetes.
[LinkedIn](https://www.linkedin.com/in/hazav-ogdan/) · [GitHub](https://github.com/kingbob2205)

## License

[MIT](LICENSE)
