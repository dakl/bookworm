# /// script
# requires-python = ">=3.12"
# dependencies = ["lizard==1.24.1", "vulture==2.16"]
# ///
"""Code metrics for the app and the engine, as absolute counts.

    uv run --script tools/metrics.py [--root DIR] [--out metrics.json]
    uv run --script tools/metrics.py report metrics.json [--base base.json]

The numbers are sensors, not targets: they show what a change did, and nothing
here fails a build. They are counts rather than averages or percentages,
because deleting clean code moves a ratio the wrong way. Duplication needs node
(jscpd comes from npx at a pinned version). Taken from dakl/sprocket.
"""

import argparse
import ast
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

import lizard
import vulture

JSCPD = "jscpd@5.4.0"

# A function over either limit counts once. lizard's own warning limits (CCN 15,
# 1000 lines, 100 parameters) are too loose to ever move on a codebase this size.
CCN_HIGH = 10
CCN_VERY_HIGH = 15
LONG_NLOC = 50
MANY_PARAMS = 5

PARTS = {
    "app": {"language": "swift", "dirs": ["app/Sources"]},
    "engine": {"language": "python", "dirs": ["engine"]},
}
SUFFIX = {"python": ".py", "swift": ".swift"}
SKIP_DIRS = {"__pycache__", ".build", ".venv"}
# Copied from craitech/tontaube, so its style is not ours to change.
SKIP_FILES = {"markers.py"}

ROWS = [
    ("functions", "Functions"),
    ("nloc", "Lines of code (NLOC)"),
    ("ccn_over_10", f"Functions with CCN > {CCN_HIGH}"),
    ("ccn_over_15", f"Functions with CCN > {CCN_VERY_HIGH}"),
    ("max_ccn", "Highest CCN"),
    ("long_functions", f"Functions over {LONG_NLOC} NLOC"),
    ("many_params", f"Functions with > {MANY_PARAMS} parameters"),
    ("duplicated_lines", "Duplicated lines"),
    ("clones", "Clones"),
    ("unused_code", "Unused code (vulture)"),
]


def source_files(root, part):
    suffix = SUFFIX[part["language"]]
    files = []
    for top in part["dirs"]:
        for dirpath, dirnames, filenames in os.walk(root / top):
            dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS)
            files += [
                Path(dirpath) / f for f in sorted(filenames) if f.endswith(suffix) and not f.startswith("test_") and f not in SKIP_FILES
            ]
    return files


def counts(ccns, nlocs, params, nloc):
    if not ccns:
        sys.exit("found no functions, so the parse failed")
    return {
        "functions": len(ccns),
        "nloc": nloc,
        "ccn_over_10": sum(c > CCN_HIGH for c in ccns),
        "ccn_over_15": sum(c > CCN_VERY_HIGH for c in ccns),
        "max_ccn": max(ccns),
        "long_functions": sum(n > LONG_NLOC for n in nlocs),
        "many_params": sum(p > MANY_PARAMS for p in params),
    }


def swift_for_lizard(text):
    """Swift with the things lizard misreads blanked out, line for line.

    lizard takes `private(set)`, a `.set(` call, a `get:` or `set:` label and
    `.init`, called or passed as a function, for the start of an accessor or an
    initialiser, and the function then runs on to some later brace. It also
    drops the rest of a line from a `#`, as a C directive, so a `}` after a
    `#selector(…)` is lost. Lines stay where they were.

    lizard also skips computed properties, and SwiftUI keeps most of its code in
    `var body`, so each one is read as a function.
    """
    text = re.sub(r"\bvar (\w+): [^={}\n]+\{(?! *get\b)", r"func \1() {", text)
    text = re.sub(r"\b(private|fileprivate|internal|public|package)\(set\)", lambda m: m.group(1) + " " * 5, text)
    text = re.sub(r"\.set\(", ".se_(", text)
    text = re.sub(r"\b([gs]e)t:", r"\1_:", text)
    text = re.sub(r"#(?=[a-z]\w*\()", " ", text)
    return re.sub(r"\.init\b", ".ini_", text)


def python_ends(text):
    """Each function's last line, keyed by its `def` line and its first decorator's."""
    ends = {}
    for node in ast.walk(ast.parse(text)):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            ends[node.lineno] = node.end_lineno
            if node.decorator_list:
                ends[node.decorator_list[0].lineno] = node.end_lineno
    return ends


def swift_end(lines, start):
    """The line where the braces opened at or after `start` close again.

    Braces inside parentheses are closures in an argument, such as a default
    value in the signature, so they neither open nor close the body.
    """
    depth, parens, opened = 0, 0, False
    for number, line in enumerate(lines[start - 1:], start):
        code = re.sub(r'"(?:\\.|[^"\\])*"', '""', line.split("//")[0])
        for char in code:
            if not opened:
                parens += {"(": 1, ")": -1}.get(char, 0)
            if parens:
                continue
            depth += {"{": 1, "}": -1}.get(char, 0)
            opened = opened or char == "{"
            if opened and depth == 0:
                return number
    return None


def complexity_lizard(files, scratch, language):
    """lizard's counts, after checking every span against a second reading.

    A misread span is how lizard goes wrong, and the counts read normal when it
    does, so a span that disagrees stops the run instead of being reported.
    """
    infos, wrong = [], []
    for f in files:
        text = f.read_text()
        path = f
        if language == "swift":
            path = scratch / "swift" / f.name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(swift_for_lizard(text))
        info = lizard.analyze_file(str(path))
        infos.append(info)
        ends = python_ends(text) if language == "python" else None
        lines = text.splitlines()
        for fn in info.function_list:
            end = ends.get(fn.start_line) if ends is not None else swift_end(lines, fn.start_line)
            if end != fn.end_line:
                wrong.append(f"{f.name}:{fn.start_line} {fn.name} ends at {fn.end_line}, not {end}")
    if wrong:
        sys.exit("lizard misread these spans:\n" + "\n".join(wrong))
    functions = [fn for info in infos for fn in info.function_list]
    numbers = counts(
        [fn.cyclomatic_complexity for fn in functions],
        [fn.nloc for fn in functions],
        [fn.parameter_count for fn in functions],
        sum(info.nloc for info in infos),
    )
    # Named without line numbers, so a function that only moved is not a new one.
    numbers["over_limit"] = [
        {"name": f"{Path(info.filename).name} {fn.name}", "ccn": fn.cyclomatic_complexity, "nloc": fn.nloc}
        for info in infos for fn in info.function_list
        if fn.cyclomatic_complexity > CCN_HIGH or fn.nloc > LONG_NLOC or fn.parameter_count > MANY_PARAMS
    ]
    return numbers


def duplication(files, scratch):
    """jscpd over one part's files, so a clone never spans two languages."""
    out = scratch / "jscpd-report"
    subprocess.run(
        ["npx", "--yes", JSCPD, "--silent", "--reporters", "json", "--output", str(out),
         "--min-tokens", "50", *map(str, files)],
        check=True, stdout=subprocess.DEVNULL,
    )
    total = json.loads((out / "jscpd-report.json").read_text())["statistics"]["total"]
    if not total["sources"]:
        sys.exit(f"jscpd read none of {len(files)} files")
    return {"duplicated_lines": total["duplicatedLines"], "clones": total["clones"]}


def unused_python(files):
    scan = vulture.Vulture()
    scan.scavenge([str(f) for f in files])
    return {"unused_code": len(scan.get_unused_code(min_confidence=60))}


def measure(root):
    metrics = {}
    with tempfile.TemporaryDirectory() as tmp:
        scratch = Path(tmp)
        for name, part in PARTS.items():
            files = source_files(root, part)
            numbers = complexity_lizard(files, scratch, part["language"])
            numbers |= duplication(files, scratch / name)
            if part["language"] == "python":
                numbers |= unused_python(files)
            metrics[name] = {"language": part["language"], "files": len(files), **numbers}
    return metrics


def worse(head, base):
    """The functions over a limit that are new there, or further over it than in the base."""
    found = []
    for part, numbers in head.items():
        before = {}
        for fn in base.get(part, {}).get("over_limit", []):
            before.setdefault(fn["name"], []).append(fn)
        for fn in numbers["over_limit"]:
            old = before[fn["name"]].pop(0) if before.get(fn["name"]) else None
            if old is None:
                found.append(f"- `{fn['name']}`: CCN {fn['ccn']}, {fn['nloc']} lines, newly over a limit")
                continue
            # Only a measure that is over its limit: a line more in a short function is not worse.
            if fn["ccn"] > max(old["ccn"], CCN_HIGH):
                found.append(f"- `{fn['name']}`: CCN {old['ccn']} to {fn['ccn']}")
            if fn["nloc"] > max(old["nloc"], LONG_NLOC):
                found.append(f"- `{fn['name']}`: {old['nloc']} to {fn['nloc']} lines")
    return ["", "**Functions this PR made worse**", "", *found] if found else []


def report(head, base=None):
    names = list(head)
    lines = [
        "| Metric | " + " | ".join(f"{n} ({head[n]['language']})" for n in names) + " |",
        "|---" * (len(names) + 1) + "|",
    ]
    for key, label in ROWS:
        cells = []
        for n in names:
            value = head[n].get(key)
            if value is None:
                cells.append("–")
                continue
            before = (base or {}).get(n, {}).get(key)
            if before is None or before == value:
                cells.append(str(value))
            else:
                cells.append(f"{value} ({value - before:+d})")
        lines.append(f"| {label} | " + " | ".join(cells) + " |")
    if base:
        lines += worse(head, base)
        moved = sum(
            head[n].get(key) != base.get(n, {}).get(key)
            for n in names for key, _ in ROWS if head[n].get(key) is not None
        )
        note = f"{moved} numbers moved against the base, shown in brackets. " if moved else "No number moved against the base. "
    else:
        note = ""
    lines.append("")
    lines.append(
        f"{note}Counts, not targets: a number that moves the wrong way gets a sentence "
        "in the PR, not a refactor."
    )
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="command")
    show = sub.add_parser("report", help="print a markdown table from a metrics.json")
    show.add_argument("head")
    show.add_argument("--base")
    parser.add_argument("--root", default=".", help="the checkout to measure")
    parser.add_argument("--out", default="metrics.json")
    args = parser.parse_args()

    if args.command == "report":
        head = json.loads(Path(args.head).read_text())
        base = json.loads(Path(args.base).read_text()) if args.base else None
        print(report(head, base))
        return

    metrics = measure(Path(args.root).resolve())
    Path(args.out).write_text(json.dumps(metrics, indent=2) + "\n")
    print(report(metrics))


if __name__ == "__main__":
    main()
