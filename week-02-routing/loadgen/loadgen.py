"""Small load generator for the routing experiment. Standard library only, so it runs in a python:alpine pod with no installs.

Runs inside the cluster, because a port-forward to a Service sticks to one pod and doesn't spread load.
Every request opens a new connection, so kube-proxy picks a pod again each time (no keep-alive).
TTFT is measured from sending the request to the first SSE chunk with content.

Usage:
  python loadgen.py --url http://vllm-pool:8000 --concurrency 12 --duration 60 \
      --pods 10.244.0.5,10.244.0.6,10.244.0.7
"""
import argparse
import http.client
import json
import statistics
import threading
import time
import urllib.parse
import urllib.request

MODEL = "Qwen/Qwen2.5-0.5B-Instruct"


def one_request(host, port, max_tokens, i):
    body = json.dumps({
        "model": MODEL,
        "messages": [{"role": "user", "content": f"request {i}: tell me something"}],
        "max_tokens": max_tokens,
        "stream": True,
    })
    t0 = time.perf_counter()
    conn = http.client.HTTPConnection(host, port, timeout=120)
    conn.request("POST", "/v1/chat/completions", body, {"Content-Type": "application/json"})
    resp = conn.getresponse()
    if resp.status != 200:
        conn.close()
        return {"ok": False, "status": resp.status}
    ttft, chunks = None, 0
    for raw in resp:
        line = raw.decode().strip()
        if not line.startswith("data:"):
            continue
        data = line[5:].strip()
        if data == "[DONE]":
            break
        delta = json.loads(data)["choices"][0].get("delta", {})
        if delta.get("content"):
            chunks += 1
            if ttft is None:
                ttft = time.perf_counter() - t0
    total = time.perf_counter() - t0
    conn.close()
    return {"ok": True, "ttft": ttft, "total": total, "chunks": chunks}


def pod_counts(pods):
    """Counts finished requests per pod from the vllm:request_success_total counter."""
    out = {}
    for ip in pods:
        text = urllib.request.urlopen(f"http://{ip}:8000/metrics", timeout=5).read().decode()
        n = 0.0
        for line in text.splitlines():
            if line.startswith("vllm:request_success_total"):
                n += float(line.rsplit(" ", 1)[1])
        out[ip] = n
    return out


def pct(values, p):
    values = sorted(values)
    k = max(0, min(len(values) - 1, round(p / 100 * (len(values) - 1))))
    return values[k]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", required=True)
    ap.add_argument("--concurrency", type=int, default=12)
    ap.add_argument("--duration", type=int, default=60)
    ap.add_argument("--max-tokens", type=int, default=128)
    ap.add_argument("--pods", default="", help="comma-separated pod IPs, to count requests per pod")
    ap.add_argument("--label", default="")
    a = ap.parse_args()

    u = urllib.parse.urlparse(a.url)
    pods = [p for p in a.pods.split(",") if p]
    before = pod_counts(pods) if pods else {}

    results, lock, counter = [], threading.Lock(), [0]
    deadline = time.perf_counter() + a.duration

    def worker():
        while time.perf_counter() < deadline:
            with lock:
                counter[0] += 1
                i = counter[0]
            try:
                r = one_request(u.hostname, u.port or 80, a.max_tokens, i)
            except Exception as e:  # not silenced: every failure is counted and printed at the end
                r = {"ok": False, "status": repr(e)}
            with lock:
                results.append(r)

    t_start = time.perf_counter()
    threads = [threading.Thread(target=worker) for _ in range(a.concurrency)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    elapsed = time.perf_counter() - t_start

    ok = [r for r in results if r["ok"] and r["ttft"] is not None]
    bad = [r for r in results if not (r["ok"] and r["ttft"] is not None)]
    ttft = [r["ttft"] * 1000 for r in ok]
    summary = {
        "label": a.label,
        "url": a.url,
        "concurrency": a.concurrency,
        "duration_s": round(elapsed, 1),
        "requests_ok": len(ok),
        "requests_failed": len(bad),
        "ttft_ms_p50": round(pct(ttft, 50)) if ttft else None,
        "ttft_ms_p90": round(pct(ttft, 90)) if ttft else None,
        "ttft_ms_p99": round(pct(ttft, 99)) if ttft else None,
        "ttft_ms_max": round(max(ttft)) if ttft else None,
        "ttft_ms_mean": round(statistics.mean(ttft)) if ttft else None,
        "share_ttft_over_1s": round(sum(t > 1000 for t in ttft) / len(ttft), 3) if ttft else None,
        "tokens_per_s": round(sum(r["chunks"] for r in ok) / elapsed, 1),
        "avg_chunks_per_req": round(statistics.mean(r["chunks"] for r in ok), 1) if ok else None,
    }
    if pods:
        after = pod_counts(pods)
        summary["requests_per_pod"] = {ip: int(after[ip] - before[ip]) for ip in pods}
    if bad:
        summary["failures_sample"] = [r.get("status") for r in bad[:5]]
    print(json.dumps(summary, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
