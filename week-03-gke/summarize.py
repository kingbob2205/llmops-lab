"""Table from GuideLLM results (JSON), with the same columns as week 1.
Run: python3 -I summarize.py results/<file>.json"""
import json, sys

d = json.load(open(sys.argv[1]))
print("| Concurrent | TTFT mean (ms) | TTFT p95 (ms) | ITL mean (ms) | Output tok/s | Req/s | OK | Failed |")
print("|---|---|---|---|---|---|---|---|")
for b in d["benchmarks"]:
    m = b["metrics"]
    s = lambda k: m[k]["successful"]
    tot = m["request_totals"]
    print(f"| {b['config']['strategy'].get('streams')} "
          f"| {s('time_to_first_token_ms')['mean']:.1f} "
          f"| {s('time_to_first_token_ms')['percentiles']['p95']:.1f} "
          f"| {s('inter_token_latency_ms')['mean']:.1f} "
          f"| {s('output_tokens_per_second')['mean']:.1f} "
          f"| {s('requests_per_second')['mean']:.2f} "
          f"| {tot['successful']} | {tot['errored']} |")
