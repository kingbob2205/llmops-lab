#!/usr/bin/env python3
"""Week 3 chart: the vLLM simulator on a laptop (week 1) vs real vLLM on an NVIDIA L4 (week 3).

Inputs (raw GuideLLM 0.8.1 output, same load: 256 in / 128 out tokens, 30 s per stage):
  week-01-local-sim/results/guidellm-concurrent.json
  week-03-gke/results/week3-l4-2026-12-04.json
Output:
  week-03-gke/charts/sim-vs-l4.svg

Usage:  python3 scripts/make_week3_chart.py   (no third-party deps)
"""
import json
import math
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SIM = ROOT / "week-01-local-sim/results/guidellm-concurrent.json"
L4 = ROOT / "week-03-gke/results/week3-l4-2026-12-04.json"
OUT = ROOT / "week-03-gke/charts/sim-vs-l4.svg"


def load(path):
    rows = []
    for b in json.loads(path.read_text())["benchmarks"]:
        m = b["metrics"]
        s = lambda k: m[k]["successful"]["mean"]
        rows.append((b["config"]["strategy"]["streams"], s("time_to_first_token_ms"), s("output_tokens_per_second")))
    return sorted(rows)


sim, l4 = load(SIM), load(L4)
SIM_C, L4_C = "#8a8a8a", "#2a6fdb"

W, H = 900, 380
PW, PH = 340, 240          # plot size
PANELS = [(70, "Time to first token, mean (ms, log scale)", 1, 10, 10000),
          (520, "Output tokens per second (log scale)", 2, 10, 10000)]
XS = [1, 2, 4, 8, 16, 32, 64]


def x_of(c, x0):
    return x0 + PW * math.log2(c) / math.log2(64)


def y_of(v, lo, hi, y0=60):
    return y0 + PH - PH * (math.log10(v) - math.log10(lo)) / (math.log10(hi) - math.log10(lo))


svg = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" font-family="system-ui,-apple-system,Segoe UI,sans-serif" font-size="12">',
       f'<rect width="{W}" height="{H}" fill="#ffffff"/>',
       '<text x="450" y="24" text-anchor="middle" font-size="16" font-weight="600" fill="#222">Same benchmark, simulator on a laptop vs real vLLM on an NVIDIA L4</text>',
       '<text x="450" y="44" text-anchor="middle" fill="#555">Qwen2.5-0.5B-Instruct · GuideLLM 0.8.1 · 256 in / 128 out tokens · 30 s per stage · 0 failed requests</text>']

for x0, title, idx, lo, hi in PANELS:
    svg.append(f'<text x="{x0}" y="{60 + PH + 44}" fill="#333" font-weight="600">{title}</text>')
    for p in range(int(math.log10(lo)), int(math.log10(hi)) + 1):
        v = 10 ** p
        y = y_of(v, lo, hi)
        svg.append(f'<line x1="{x0}" x2="{x0 + PW}" y1="{y:.1f}" y2="{y:.1f}" stroke="#eee"/>')
        svg.append(f'<text x="{x0 - 6}" y="{y + 4:.1f}" text-anchor="end" fill="#666">{v:,}</text>')
    for c in XS:
        x = x_of(c, x0)
        svg.append(f'<text x="{x:.1f}" y="{60 + PH + 16}" text-anchor="middle" fill="#666">{c}</text>')
    svg.append(f'<text x="{x0 + PW / 2}" y="{60 + PH + 30}" text-anchor="middle" fill="#888">concurrent requests</text>')
    for rows, color, dash in ((sim, SIM_C, "5 4"), (l4, L4_C, "")):
        pts = " ".join(f"{x_of(r[0], x0):.1f},{y_of(r[idx], lo, hi):.1f}" for r in rows)
        svg.append(f'<polyline points="{pts}" fill="none" stroke="{color}" stroke-width="2.5" stroke-dasharray="{dash}"/>')
        for r in rows:
            svg.append(f'<circle cx="{x_of(r[0], x0):.1f}" cy="{y_of(r[idx], lo, hi):.1f}" r="3.5" fill="{color}"><title>{r[0]} concurrent: {r[idx]:,.1f}</title></circle>')
    # direct labels at the last point of each series
    for rows, color, name in ((sim, SIM_C, "simulator (week 1)"), (l4, L4_C, "vLLM on L4 (week 3)")):
        r = rows[-1]
        svg.append(f'<text x="{x_of(r[0], x0) - 6:.1f}" y="{y_of(r[idx], lo, hi) - 9:.1f}" text-anchor="end" fill="{color}" font-weight="600">{name}</text>')

svg.append("</svg>")
OUT.parent.mkdir(parents=True, exist_ok=True)
OUT.write_text("\n".join(svg) + "\n")
print(f"wrote {OUT.relative_to(ROOT)}  sim points={len(sim)} l4 points={len(l4)}")
