#!/usr/bin/env python3
"""Render SVG percentile plots from swift-benchmark exports.

Usage:
    1. Capture the baselines (runs the benchmarks and stores the results under
       Benchmarks/.benchmarkBaselines; run each on the matching checkout):
       swift package --package-path Benchmarks \
           --allow-writing-to-directory Benchmarks/.benchmarkBaselines/ \
           benchmark baseline update pull_request --target FerroniRegexBenchmarks \
           --no-progress --quiet
       swift package --package-path Benchmarks \
           --allow-writing-to-directory Benchmarks/.benchmarkBaselines/ \
           benchmark baseline update base --target FerroniRegexBenchmarks \
           --no-progress --quiet
    2. Export the percentiles from the stored baselines:
       swift package --package-path Benchmarks benchmark baseline read \
           base pull_request --target FerroniRegexBenchmarks \
           --format histogramPercentiles --path <data-dir>
    3. Render:
       python3 Benchmarks/plot-benchmarks.py <data-dir> <plot-dir>

One SVG is written per metric (wallClock.svg, cpuTotal.svg, ...), with one
panel per benchmark. The pull_request line is solid and the base line dashed.
Each panel carries the p50 comparison, and summary.md holds the same numbers
as a markdown table.
"""

import math
import os
import re
import sys

BASELINE_COLORS = {
    "pull_request": "#2563eb",
    "base": "#ea580c",
}

BASELINE_LABELS = {
    "pull_request": "pull request",
    "base": "base",
}

FASTER_COLOR = "#059669"
SLOWER_COLOR = "#dc2626"

TEXT = "#111827"
MUTED = "#6b7280"
GRID = "#e5e7eb"
AXIS = "#9ca3af"
PANEL_BG = "#ffffff"
PAGE_BG = "#ffffff"

FONT = (
    "-apple-system, BlinkMacSystemFont, 'Segoe UI', Helvetica, Arial, sans-serif"
)

TARGET = "FerroniRegexBenchmarks"

# Known benchmarks, in display order. The export file names sanitize the
# benchmark names, so matching goes through normalize(). Unknown benchmarks
# still render, after the known ones.
BENCHMARK_ORDER = [
    "Regex compile",
    "Regex firstMatch",
    "Regex matches",
    "Scanner compile",
    "Scanner findNextMatch UTF-8",
    "Scanner findNextMatch UTF-16",
]

# Baselines exported together are drawn in the same panel. pull_request is
# the code under test and is drawn solid on top; base is the reference and is
# drawn dashed.
BASELINE_ORDER = ["pull_request", "base"]

# Metrics exported from the baseline, in output order. The names must match
# the metric identifiers embedded in the export file names.
METRICS = ["wallClock", "cpuTotal", "mallocCountTotal", "throughput"]

METRIC_NAMES = {
    "wallClock": "Time (wall clock)",
    "cpuTotal": "Time (total CPU)",
    "mallocCountTotal": "Malloc (total)",
    "throughput": "Throughput",
}

# Throughput is a rate, so a higher value is better; all other metrics are
# durations or counts where a lower value is better.
BIGGER_IS_BETTER = {"throughput"}


def normalize(name):
    """Reduce a benchmark name to the form the export file names use."""
    return re.sub(r"[^a-z0-9]+", "_", name.lower()).strip("_")


BENCHMARK_NAMES = {normalize(name): name for name in BENCHMARK_ORDER}


def benchmark_rank(name):
    try:
        return (0, BENCHMARK_ORDER.index(name), name)
    except ValueError:
        return (1, 0, name)


def display_benchmark(sanitized):
    return BENCHMARK_NAMES.get(normalize(sanitized), sanitized.replace("_", " "))


def line_dash(baseline):
    if baseline == "pull_request":
        return None
    if baseline == "base":
        return "5 3"
    return "2 3"


def esc(text):
    return (
        text.replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
        .replace('"', "&quot;")
    )


def fmt_value(value):
    if value >= 1000:
        return f"{value:,.0f}"
    if value >= 100:
        return f"{value:.0f}"
    if value >= 10:
        return f"{value:.0f}"
    if value >= 1:
        return f"{value:.1f}".rstrip("0").rstrip(".")
    return f"{value:.3g}"


def fmt_ratio(ratio):
    if ratio >= 10:
        return f"{ratio:.0f}x"
    return f"{ratio:.2f}".rstrip("0").rstrip(".") + "x"


def ratio_of(baseline_values, reference_values, bigger_is_better, percentile=50):
    """pull_request over base at a percentile, oriented so > 1 is better."""
    current = baseline_values.get(percentile)
    reference = reference_values.get(percentile)
    if current is None or reference is None:
        return None
    if bigger_is_better:
        if reference <= 0:
            return None
        return current / reference
    if current <= 0:
        return None
    return reference / current


def parse_export(path):
    match = re.match(
        r"(?P<base>[^.]+)\.(?P<target>[^.]+)\.(?P<bench>.+)"
        r"\.(?P<metric>[^.]+)\.histogram\.percentiles\.tsv$",
        os.path.basename(path),
    )
    if not match:
        return None
    baseline = match.group("base")
    if baseline not in BASELINE_ORDER:
        return None
    if match.group("target") != TARGET:
        return None
    metric = match.group("metric")
    if metric not in METRICS:
        return None
    bench = display_benchmark(match.group("bench"))

    with open(path, encoding="utf-8") as handle:
        lines = handle.read().splitlines()
    # Header: "Percentile<TAB><metric description> (<unit>) *"; some metrics
    # (e.g. Malloc (total)) have no unit at all.
    header = lines[0].split("\t", 1)[-1]
    rest = header.replace(METRIC_NAMES[metric], "", 1)
    unit_matches = re.findall(r"\(([^()]*)\)", rest)
    unit = unit_matches[-1] if unit_matches else ""
    values = {}
    for line in lines[1:]:
        if not line.strip():
            continue
        percentile, value = line.split("\t")
        values[int(percentile)] = float(value)
    return bench, baseline, metric, unit, values


def load(data_dir):
    groups = {}
    for name in sorted(os.listdir(data_dir)):
        if not name.endswith(".histogram.percentiles.tsv"):
            continue
        parsed = parse_export(os.path.join(data_dir, name))
        if parsed is None:
            continue
        bench, baseline, metric, unit, values = parsed
        entry = groups.setdefault(bench, {"metrics": {}})
        metric_entry = entry["metrics"].setdefault(
            metric, {"unit": unit, "baselines": {}}
        )
        metric_entry["baselines"][baseline] = values
    return groups


def nice_step(span, target=5):
    raw = span / target
    magnitude = 10 ** math.floor(math.log10(raw))
    for multiple in (1, 2, 2.5, 5, 10):
        if raw <= multiple * magnitude:
            return multiple * magnitude
    return 10 * magnitude


def linear_ticks(lo, hi):
    span = hi - lo
    step = nice_step(span, 5)
    start = math.ceil(lo / step) * step
    ticks = []
    value = start
    while value <= hi + step * 1e-9:
        ticks.append(value)
        value += step
    return ticks


def log_ticks(lo, hi):
    ticks = []
    decade = 10 ** math.floor(math.log10(lo))
    while decade <= hi * 1.0000001:
        for multiple in (1, 2, 5):
            value = multiple * decade
            if lo * 0.999 <= value <= hi * 1.001:
                ticks.append(value)
        decade *= 10
    return ticks


def render_panel(x, y, width, height, title, metric_name, unit, bigger_is_better, series):
    """series: list of (baseline, color, values dict percentile -> value)."""
    left, right, bottom = 66, 18, 40

    by_baseline = {baseline: values for baseline, _, values in series}
    pull_request = by_baseline.get("pull_request")
    base = by_baseline.get("base")

    summary = ""
    ratio = None
    if pull_request is not None and base is not None:
        ratio = ratio_of(pull_request, base, bigger_is_better)
    if ratio is not None:
        if abs(ratio - 1) < 0.005:
            ratio_text = f'<tspan font-weight="600" fill="{MUTED}">unchanged</tspan>'
        else:
            color = FASTER_COLOR if ratio >= 1 else SLOWER_COLOR
            ratio_text = (
                f'<tspan font-weight="600" fill="{color}">{fmt_ratio(ratio)} '
                f'{"better" if ratio >= 1 else "worse"}</tspan>'
            )
        summary = (
            f'<tspan fill="{MUTED}">p50 base {fmt_value(base[50])} '
            f"&#8594; pull request {fmt_value(pull_request[50])} &#183; </tspan>"
            f"{ratio_text}"
        )

    top = 62
    plot_w = width - left - right
    plot_h = height - top - bottom

    all_values = [v for _, _, values in series for v in values.values()]
    lo_value = min(all_values)
    hi_value = max(all_values)

    use_log = hi_value / max(lo_value, 1e-9) > 10 and lo_value > 0
    if use_log:
        lo = 10 ** math.floor(math.log10(lo_value))
        hi = 10 ** math.ceil(math.log10(hi_value))
        ticks = log_ticks(lo, hi)

        def scale(v):
            return top + plot_h * (
                1
                - (math.log10(max(v, lo)) - math.log10(lo))
                / (math.log10(hi) - math.log10(lo))
            )

    else:
        lo = 0.0
        hi = hi_value * 1.08
        ticks = linear_ticks(lo, hi)
        if ticks:
            hi = max(hi, ticks[-1])

        def scale(v):
            return top + plot_h * (1 - (v - lo) / (hi - lo))

    def x_scale(p):
        return left + plot_w * p / 100.0

    parts = []
    parts.append(
        f'<g><rect x="{x}" y="{y}" width="{width}" height="{height}" rx="10" '
        f'fill="{PANEL_BG}" stroke="{GRID}"/>'
    )
    parts.append(
        f'<text x="{x + 18}" y="{y + 26}" font-size="14" font-weight="600" '
        f'fill="{TEXT}">{esc(title)}</text>'
    )
    if summary:
        parts.append(
            f'<text x="{x + 18}" y="{y + 45}" font-size="11" fill="{MUTED}">'
            f"{summary}</text>"
        )

    # Legend, right to left: pull request first on the left.
    legend_x = x + width - right
    for baseline in reversed([b for b in BASELINE_ORDER if b in by_baseline]):
        label = BASELINE_LABELS[baseline]
        text_width = 8 + len(label) * 6.2
        legend_x -= text_width
        dash = line_dash(baseline)
        dash_attr = f' stroke-dasharray="{dash}"' if dash else ""
        parts.append(
            f'<line x1="{legend_x:.1f}" y1="{y + 21}" x2="{legend_x + 14:.1f}" '
            f'y2="{y + 21}" stroke="{BASELINE_COLORS[baseline]}" '
            f'stroke-width="2.5"{dash_attr}/>'
        )
        parts.append(
            f'<text x="{legend_x + 18:.1f}" y="{y + 25}" font-size="11" '
            f'fill="{MUTED}">{esc(label)}</text>'
        )
        legend_x -= 12

    gx0, gy0 = x + left, y + top
    gx1, gy1 = gx0 + plot_w, gy0 + plot_h

    for tick in ticks:
        ty = y + scale(tick)
        if ty < gy0 - 0.5 or ty > gy1 + 0.5:
            continue
        parts.append(
            f'<line x1="{gx0}" y1="{ty:.1f}" x2="{gx1}" y2="{ty:.1f}" '
            f'stroke="{GRID}" stroke-width="1"/>'
        )
        parts.append(
            f'<text x="{gx0 - 8}" y="{ty + 3.5:.1f}" font-size="10" '
            f'text-anchor="end" fill="{MUTED}">{fmt_value(tick)}</text>'
        )

    for percentile in (0, 25, 50, 75, 100):
        tx = x + x_scale(percentile)
        parts.append(
            f'<line x1="{tx:.1f}" y1="{gy1}" x2="{tx:.1f}" y2="{gy1 + 4}" '
            f'stroke="{AXIS}"/>'
        )
        parts.append(
            f'<text x="{tx:.1f}" y="{gy1 + 17}" font-size="10" '
            f'text-anchor="middle" fill="{MUTED}">p{percentile}</text>'
        )

    parts.append(
        f'<line x1="{gx0}" y1="{gy1}" x2="{gx1}" y2="{gy1}" stroke="{AXIS}"/>'
    )
    axis_label = f"{metric_name} ({unit})" if unit else metric_name
    parts.append(
        f'<text x="{x + 14}" y="{gy0 + plot_h / 2:.1f}" font-size="10" '
        f'fill="{MUTED}" text-anchor="middle" '
        f'transform="rotate(-90 {x + 14} {gy0 + plot_h / 2:.1f})">'
        f"{esc(axis_label)}{' - log scale' if use_log else ''}</text>"
    )

    for baseline, color, values in series:
        points = []
        for percentile in range(0, 101):
            if percentile not in values:
                continue
            px = x + x_scale(percentile)
            py = y + scale(values[percentile])
            points.append(f"{px:.1f},{py:.1f}")
        dash = line_dash(baseline)
        dash_attr = f' stroke-dasharray="{dash}" stroke-opacity="0.8"' if dash else ""
        parts.append(
            f'<polyline points="{" ".join(points)}" fill="none" stroke="{color}"'
            f'{dash_attr} stroke-width="2" stroke-linejoin="round" '
            f'stroke-linecap="round"/>'
        )

    parts.append("</g>")
    return "".join(parts)


def figure(width, height, title, subtitle, body):
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" '
        f'viewBox="0 0 {width} {height}" font-family="{FONT}" role="img">'
        f"<title>{esc(title)}</title>"
        f'<rect width="{width}" height="{height}" fill="{PAGE_BG}"/>'
        f'<text x="32" y="46" font-size="24" font-weight="700" fill="{TEXT}">'
        f"{esc(title)}</text>"
        f'<text x="32" y="70" font-size="13" fill="{MUTED}">{esc(subtitle)}</text>'
        f"{body}</svg>"
    )


def metric_svgs(groups):
    """Render one SVG per metric: [(file name, svg text), ...]."""
    outputs = []

    for metric in METRICS:
        metric_entries = [
            (bench, entry["metrics"][metric])
            for bench, entry in sorted(groups.items(), key=lambda item: benchmark_rank(item[0]))
            if metric in entry["metrics"]
        ]
        if not metric_entries:
            continue

        metric_name = METRIC_NAMES[metric]
        bigger_is_better = metric in BIGGER_IS_BETTER
        panels = []
        columns = 2
        panel_w, panel_h = 620, 320
        gap = 20
        rows = math.ceil(len(metric_entries) / columns)
        width = 32 * 2 + columns * panel_w + gap * (columns - 1)
        top = 92
        height = top + rows * panel_h + gap * (rows - 1) + 28

        for index, (bench, metric_entry) in enumerate(metric_entries):
            column = index % columns
            row = index // columns
            px = 32 + column * (panel_w + gap)
            py = top + row * (panel_h + gap)
            series = []
            # Draw base first so pull_request stays on top.
            for baseline in reversed(BASELINE_ORDER):
                if baseline in metric_entry["baselines"]:
                    series.append(
                        (
                            baseline,
                            BASELINE_COLORS[baseline],
                            metric_entry["baselines"][baseline],
                        )
                    )
            panels.append(
                render_panel(
                    px,
                    py,
                    panel_w,
                    panel_h,
                    bench,
                    metric_name,
                    metric_entry["unit"],
                    bigger_is_better,
                    series,
                )
            )

        direction = "higher" if bigger_is_better else "lower"
        subtitle = (
            "solid: pull request, dashed: base - "
            + f"{metric_name} - x: percentile p0-p100 - y: unit reported for each benchmark - "
            + f"{direction} is better - chip: pull request vs base at p50"
        )
        outputs.append(
            (
                f"{metric}.svg",
                figure(
                    width,
                    height,
                    f"FerroniRegex performance - {metric_name}",
                    subtitle,
                    "".join(panels),
                ),
            )
        )
    return outputs


def summary_markdown(groups):
    lines = [
        "### Benchmark p50 comparison",
        "",
        "| Benchmark | Metric | base p50 | pull request p50 | Ratio |",
        "| --- | --- | ---: | ---: | ---: |",
    ]

    for bench in sorted(groups, key=benchmark_rank):
        entry = groups[bench]
        for metric in METRICS:
            metric_entry = entry["metrics"].get(metric)
            if not metric_entry:
                continue
            baselines = metric_entry["baselines"]
            base = baselines.get("base")
            pull_request = baselines.get("pull_request")
            if base is None or pull_request is None:
                continue
            ratio = ratio_of(
                pull_request,
                base,
                metric in BIGGER_IS_BETTER,
            )
            if ratio is None:
                continue
            unit = metric_entry["unit"]

            def cell(values):
                return f"{fmt_value(values[50])} {unit}".strip()

            ratio_text = (
                "unchanged"
                if abs(ratio - 1) < 0.005
                else f"{fmt_ratio(ratio)} {'better' if ratio >= 1 else 'worse'}"
            )
            lines.append(
                f"| {bench} | {METRIC_NAMES[metric]} | {cell(base)} "
                f"| {cell(pull_request)} | {ratio_text} |"
            )

    lines.append("")
    return "\n".join(lines)


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 1
    data_dir = sys.argv[1]
    out_dir = sys.argv[2] if len(sys.argv) > 2 else "."
    os.makedirs(out_dir, exist_ok=True)

    groups = load(data_dir)
    if not groups:
        print(f"no percentile exports found in {data_dir}", file=sys.stderr)
        return 1

    written = []
    for name, svg in metric_svgs(groups):
        path = os.path.join(out_dir, name)
        with open(path, "w", encoding="utf-8") as handle:
            handle.write(svg)
        written.append(path)

    summary_path = os.path.join(out_dir, "summary.md")
    with open(summary_path, "w", encoding="utf-8") as handle:
        handle.write(summary_markdown(groups))
    written.append(summary_path)

    for path in written:
        print(path)
    return 0


if __name__ == "__main__":
    sys.exit(main())
