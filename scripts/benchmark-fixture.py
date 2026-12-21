#!/usr/bin/env python3
"""Time a local synthetic import and preview render in disposable projects."""

import argparse
import json
import os
from pathlib import Path
import statistics
import subprocess
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--eday", type=Path, default=ROOT / ".build/debug/eday")
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    if not 1 <= args.runs <= 20:
        parser.error("--runs must be between 1 and 20")
    binary = args.eday.resolve()
    fixture = ROOT / "Tests/EditDayMediaTests/Fixtures/rotated.mp4"
    if not binary.is_file() or not fixture.is_file():
        parser.error("Build eday with swift build and check the committed fixture")
    timings = {"create": [], "ingest": [], "preview_render": []}
    for _ in range(args.runs):
        with tempfile.TemporaryDirectory(prefix="editday-benchmark-") as directory:
            root = Path(directory)
            env = dict(os.environ, EDITDAY_HOME=str(root / "home"))
            project = root / "projects/bench"

            def measure(name, arguments):
                start = time.perf_counter()
                subprocess.run([str(binary), *map(str, arguments)], env=env, check=True,
                               stdout=subprocess.DEVNULL, timeout=120)
                timings[name].append(time.perf_counter() - start)

            measure("create", ["new", "bench", "--projects-dir", root / "projects"])
            measure("ingest", ["ingest", fixture, "--copy", "--project", project])
            measure("preview_render", ["render", "--preview", "--project", project])
    medians = {name: round(statistics.median(values), 3) for name, values in timings.items()}
    if args.json:
        print(json.dumps({"runs": args.runs, "median_seconds": medians}, sort_keys=True))
    else:
        for name, seconds in medians.items():
            print(f"{name}: {seconds:.3f}s median ({args.runs} runs)")


if __name__ == "__main__":
    main()
