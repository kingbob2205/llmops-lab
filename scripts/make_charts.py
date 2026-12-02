#!/usr/bin/env python3
"""Build the week-1 charts straight from the raw results (no third-party deps).

Inputs (all real measurements, committed next to the charts):
  week-01-local-sim/results/guidellm-concurrent.json   GuideLLM 0.8.1 raw output
  week-01-local-sim/results/memory-512-limit40.tsv     kubectl top samples, ~2 s apart

Outputs:
  week-01-local-sim/charts/knee.svg
  week-01-local-sim/charts/memory.svg
and a markdown table of the GuideLLM numbers on stdout.

Usage:  python3 scripts/make_charts.py
"""
import json
import sys
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WEEK = ROOT / "week-01-local-sim"
RES = WEEK / "results"
OUT = WEEK / "charts"

MAX_NUM_SEQS = 5          # simulator default, the knee we expect
MEM_LIMIT_MIB = 40        # resources.limits.memory in k8s/vllm-sim.yaml
MEM_REQUEST_MIB = 12      # resources.requests.memory
LOAD_START = "22:52:14"   # GuideLLM log: "Starting benchmark for strategy: concurrent@512"
LOAD_END = "22:52:54"     # GuideLLM log: "concurrent@512): completed"

# Palette: slots 1-2 of a validated categorical palette, light + dark steps.
STYLE = """
<style>
  .bg{fill:#fcfcfb} .t1{fill:#0b0b0b} .t2{fill:#52514e} .t3{fill:#8a8984}
  .grid{stroke:#e6e5e0} .axis{stroke:#b9b8b2} .ref{stroke:#8a8984}
  .s1{stroke:#2a78d6} .s1f{fill:#2a78d6} .s2{stroke:#eb6834} .s2f{fill:#eb6834}
  .ring{stroke:#fcfcfb}
  .halo{paint-order:stroke;stroke:#fcfcfb;stroke-width:4px;stroke-linejoin:round}
  @media (prefers-color-scheme: dark){
    .bg{fill:#1a1a19} .t1{fill:#f0efec} .t2{fill:#c3c2b7} .t3{fill:#8f8e86}
    .grid{stroke:#2e2e2c} .axis{stroke:#55544f} .ref{stroke:#8f8e86}
    .s1{stroke:#3987e5} .s1f{fill:#3987e5} .s2{stroke:#d95926} .s2f{fill:#d95926}
    .ring{stroke:#1a1a19} .halo{stroke:#1a1a19}
  }
  text{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Helvetica,Arial,sans-serif}
</style>
"""


def esc(s):
    return str(s).replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def text(x, y, s, cls="t2", size=12, anchor="start", weight=400):
    return (f'<text x="{x:.1f}" y="{y:.1f}" class="{cls}" font-size="{size}" '
            f'text-anchor="{anchor}" font-weight="{weight}">{esc(s)}</text>')


def line(x1, y1, x2, y2, cls, width=1, dash=None):
    d = f' stroke-dasharray="{dash}"' if dash else ""
    return (f'<line x1="{x1:.1f}" y1="{y1:.1f}" x2="{x2:.1f}" y2="{y2:.1f}" '
            f'class="{cls}" stroke-width="{width}"{d}/>')


def polyline(pts, cls):
    p = " ".join(f"{x:.1f},{y:.1f}" for x, y in pts)
    return (f'<polyline points="{p}" fill="none" class="{cls}" stroke-width="2" '
            f'stroke-linejoin="round" stroke-linecap="round"/>')


def dots(pts, fill_cls, tips):
    out = []
    for (x, y), tip in zip(pts, tips):
        out.append(f'<g><title>{esc(tip)}</title>'
                   f'<circle cx="{x:.1f}" cy="{y:.1f}" r="4.5" class="{fill_cls} ring" stroke-width="2"/>'
                   f'<circle cx="{x:.1f}" cy="{y:.1f}" r="12" fill="transparent"/></g>')
    return "".join(out)


def nice_ticks(vmax, n=4):
    raw = vmax / n
    mag = 10 ** len(str(int(raw))) / 10
    for m in (1, 2, 2.5, 5, 10):
        step = m * mag
        if step >= raw:
            break
    ticks, v = [], 0
    while v <= vmax + 1e-9:
        ticks.append(v)
        v += step
    if ticks[-1] < vmax:
        ticks.append(v)
    return ticks


def panel(x0, y0, w, h, xs, series, title, unit, xmax, xlabel, refs_x=(), refs_y=(), fmt="{:,.0f}"):
    """One small-multiple panel. series = [(values, stroke_cls, fill_cls, label, tips)]."""
    out = []
    pad_l, pad_b, pad_t = 52, 46, 30
    pw, ph = w - pad_l - 10, h - pad_b - pad_t
    px0, py0 = x0 + pad_l, y0 + pad_t
    vmax = max(max(v) for v, *_ in series)
    ticks = nice_ticks(vmax)
    ymax = ticks[-1]
    xmin = min(xs + [0])

    def sx(v):
        return px0 + (v - xmin) / (xmax - xmin) * pw

    def sy(v):
        return py0 + ph - v / ymax * ph

    out.append(text(x0, y0 + 14, title, "t1", 13, weight=600))
    out.append(text(x0 + w - 10, y0 + 14, unit, "t3", 11, "end"))
    for t in ticks:
        out.append(line(px0, sy(t), px0 + pw, sy(t), "grid"))
        out.append(text(px0 - 8, sy(t) + 4, fmt.format(t), "t3", 11, "end"))
    out.append(line(px0, sy(0), px0 + pw, sy(0), "axis"))
    for xv, lab in refs_x:
        out.append(line(sx(xv), py0, sx(xv), py0 + ph, "ref", 1, "4 3"))
        out.append(text(sx(xv) + 5, py0 + 11, lab, "t2", 11))
    for yv, lab in refs_y:
        out.append(line(px0, sy(yv), px0 + pw, sy(yv), "ref", 1, "4 3"))
        out.append(text(px0 + pw, sy(yv) - 5, lab, "t2", 11, "end"))
    return out, sx, sy, (px0, py0, pw, ph)


def knee_chart(rows):
    W, H = 880, 340
    xs = [r["c"] for r in rows]
    out = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}" '
           f'role="img" aria-label="Throughput and time to first token versus concurrent requests">',
           STYLE, f'<rect class="bg" width="{W}" height="{H}" rx="10"/>']

    # Panel A: throughput
    tput = [r["out_tps"] for r in rows]
    o, sx, sy, (px0, py0, pw, ph) = panel(
        20, 18, 420, 305, xs, [(tput, "s1", "s1f", "", [])],
        "Output throughput", "tokens / s", 16, "Concurrent requests",
        refs_x=[(MAX_NUM_SEQS, f"max-num-seqs = {MAX_NUM_SEQS}")], fmt="{:,.0f}")
    out += o
    pts = [(sx(x), sy(v)) for x, v in zip(xs, tput)]
    out.append(polyline(pts, "s1"))
    out.append(dots(pts, "s1f", [f"{x} concurrent: {v:.1f} tokens/s" for x, v in zip(xs, tput)]))
    for x, v in zip(xs, tput):
        out.append(text(sx(x), py0 + ph + 18, x, "t3", 11, "middle"))
    out.append(text(pts[0][0] + 8, pts[0][1] - 8, f"{tput[0]:.1f}", "t2 halo", 11))
    k = xs.index(MAX_NUM_SEQS)
    out.append(text(pts[k][0] - 8, pts[k][1] - 10, f"{tput[k]:.1f}", "t1 halo", 11, "end", 600))
    out.append(text(pts[-1][0], pts[-1][1] - 10, f"{tput[-1]:.1f}", "t2 halo", 11, "end"))
    out.append(text(px0 + pw / 2, py0 + ph + 36, "Concurrent requests", "t3", 11, "middle"))

    # Panel B: TTFT mean + p95 (same unit, same axis)
    mean = [r["ttft_mean"] for r in rows]
    p95 = [r["ttft_p95"] for r in rows]
    o, sx, sy, (px0, py0, pw, ph) = panel(
        450, 18, 420, 305, xs, [(mean, "s1", "s1f", "mean", []), (p95, "s2", "s2f", "p95", [])],
        "Time to first token", "ms", 16, "Concurrent requests",
        refs_x=[(MAX_NUM_SEQS, "")], fmt="{:,.0f}")
    out += o
    for vals, sc, fc, lab in ((p95, "s2", "s2f", "p95"), (mean, "s1", "s1f", "mean")):
        pts = [(sx(x), sy(v)) for x, v in zip(xs, vals)]
        out.append(polyline(pts, sc))
        out.append(dots(pts, fc, [f"{x} concurrent: TTFT {lab} {v:,.1f} ms" for x, v in zip(xs, vals)]))
        out.append(text(pts[-1][0] - 10, pts[-1][1] + (4 if lab == "mean" else -2),
                        f"{lab} {vals[-1]:,.0f}", "t2 halo", 11, "end"))
    for x in xs:
        out.append(text(sx(x), py0 + ph + 18, x, "t3", 11, "middle"))
    out.append(text(px0 + pw / 2, py0 + ph + 36, "Concurrent requests", "t3", 11, "middle"))
    out.append(text(sx(1), sy(mean[0]) - 22, f"flat ~{mean[3]:.0f} ms up to {MAX_NUM_SEQS}", "t2 halo", 11))
    # legend (2 series)
    lx, ly = px0 + 8, py0 + 30
    for i, (fc, lab) in enumerate((("s1f", "mean"), ("s2f", "p95"))):
        out.append(f'<rect x="{lx + i * 64}" y="{ly - 8}" width="14" height="4" rx="2" class="{fc}"/>')
        out.append(text(lx + 20 + i * 64, ly - 3, lab, "t2", 11))
    out.append("</svg>")
    return "\n".join(out)


def memory_chart(samples):
    W, H = 880, 310
    t0 = datetime.strptime(LOAD_START, "%H:%M:%S")
    xs = [(datetime.strptime(t, "%H:%M:%S") - t0).total_seconds() for t, _ in samples]
    ys = [v for _, v in samples]
    end_s = (datetime.strptime(LOAD_END, "%H:%M:%S") - t0).total_seconds()
    out = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}" '
           f'role="img" aria-label="Pod memory working set during a 512-concurrency load test">',
           STYLE, f'<rect class="bg" width="{W}" height="{H}" rx="10"/>']
    xmin, xmax = min(xs), max(xs)
    pad_l, pad_b, pad_t, x0, y0, w, h = 52, 46, 30, 20, 18, 850, 272
    pw, ph = w - pad_l - 10, h - pad_b - pad_t
    px0, py0 = x0 + pad_l, y0 + pad_t
    ymax = 50

    def sx(v):
        return px0 + (v - xmin) / (xmax - xmin) * pw

    def sy(v):
        return py0 + ph - v / ymax * ph

    out.append(text(x0, y0 + 14, "vllm-sim pod memory (working set) under 512 concurrent requests", "t1", 13, weight=600))
    out.append(text(x0 + w - 10, y0 + 14, "MiB", "t3", 11, "end"))
    for t in range(0, ymax + 1, 10):
        out.append(line(px0, sy(t), px0 + pw, sy(t), "grid"))
        out.append(text(px0 - 8, sy(t) + 4, t, "t3", 11, "end"))
    out.append(line(px0, sy(0), px0 + pw, sy(0), "axis"))
    out.append(line(px0, sy(MEM_LIMIT_MIB), px0 + pw, sy(MEM_LIMIT_MIB), "ref", 1.5, "6 3"))
    out.append(text(px0 + 6, sy(MEM_LIMIT_MIB) - 6, f"limit {MEM_LIMIT_MIB} Mi", "t1 halo", 11, weight=600))
    out.append(line(px0, sy(MEM_REQUEST_MIB), px0 + pw, sy(MEM_REQUEST_MIB), "ref", 1, "2 3"))
    out.append(text(px0 + pw - 4, sy(MEM_REQUEST_MIB) + 14, f"request {MEM_REQUEST_MIB} Mi", "t2 halo", 11, "end"))
    for xv, lab in ((0, "load starts"), (end_s, "load ends")):
        out.append(line(sx(xv), py0 + 14, sx(xv), py0 + ph, "ref", 1, "4 3"))
        out.append(text(sx(xv), py0 + 8, lab, "t2", 11, "middle"))
    pts = [(sx(x), sy(v)) for x, v in zip(xs, ys)]
    out.append(polyline(pts, "s1"))
    out.append(dots(pts, "s1f", [f"t={x:+.0f}s: {v:.1f} MiB" for x, v in zip(xs, ys)]))
    peak = max(ys)
    pi = ys.index(peak)
    out.append(text(pts[pi][0] - 8, pts[pi][1] - 10, f"peak {peak:.1f} MiB", "t1 halo", 11, "end", 600))
    out.append(text(pts[0][0] + 6, pts[0][1] + 20, f"idle {ys[0]:.1f} MiB", "t2 halo", 11))
    for t in range(-5, int(xmax) + 1, 5):
        if xmin <= t <= xmax:
            out.append(text(sx(t), py0 + ph + 18, f"{t:+d}" if t else "0", "t3", 11, "middle"))
    out.append(text(px0 + pw / 2, py0 + ph + 36, "seconds since load start (samples every ~2 s, kubectl top)", "t3", 11, "middle"))
    out.append("</svg>")
    return "\n".join(out)


def main():
    raw = json.loads((RES / "guidellm-concurrent.json").read_text())
    rows = []
    for b in raw["benchmarks"]:
        m = b["metrics"]
        rows.append({
            "c": b["config"]["strategy"]["streams"],
            "ttft_mean": m["time_to_first_token_ms"]["successful"]["mean"],
            "ttft_p95": m["time_to_first_token_ms"]["successful"]["percentiles"]["p95"],
            "itl_mean": m["inter_token_latency_ms"]["successful"]["mean"],
            # "total" = all requests, matching GuideLLM's "Server Throughput (All Requests)" table
            "out_tps": m["output_tokens_per_second"]["total"]["mean"],
            "rps": m["requests_per_second"]["total"]["mean"],
        })
    rows.sort(key=lambda r: r["c"])

    samples = []
    for ln in (RES / "memory-512-limit40.tsv").read_text().splitlines()[1:]:
        t, v = ln.split("\t")
        samples.append((t, float(v)))

    OUT.mkdir(exist_ok=True)
    (OUT / "knee.svg").write_text(knee_chart(rows))
    (OUT / "memory.svg").write_text(memory_chart(samples))

    print("| Concurrent | TTFT mean (ms) | TTFT p95 (ms) | ITL mean (ms) | Output tok/s | Req/s |")
    print("|---:|---:|---:|---:|---:|---:|")
    for r in rows:
        print(f"| {r['c']} | {r['ttft_mean']:,.1f} | {r['ttft_p95']:,.1f} | {r['itl_mean']:.1f} | "
              f"{r['out_tps']:.1f} | {r['rps']:.1f} |")
    print(f"\nmemory peak: {max(v for _, v in samples):.1f} MiB (limit {MEM_LIMIT_MIB} Mi)", file=sys.stderr)


if __name__ == "__main__":
    main()
