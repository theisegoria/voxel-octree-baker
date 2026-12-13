"""Compare independent launches of a standalone macOS Release CLI.

Use --before with an older release to repeat the regular GPU gate on both.
All measurements keep the aqueduct fixture and compare the complete SVOB hash.
No history is written to the checkout.
"""
import argparse
import json
from pathlib import Path
import shutil
from statistics import median
import subprocess
import tempfile


def series(pairs, run):
    groups = [[], []]
    for i in range(pairs + 1):
        for arm in ([0, 1] if i % 2 else [1, 0]):
            value = run(i, arm)
            if i:
                groups[arm].append(value)
    a, b = groups
    changes = [y["first_ms"]-x["first_ms"] for x, y in zip(a, b)]
    stats = {key: [median(row[key] for row in arm) for arm in groups]
             for key in a[0] if key.endswith("_ms") and key != "warm_ms"}
    return {"first": a, "second": b, "medians": stats,
            "paired_change_ms": median(changes), "faster_pairs": sum(d < 0 for d in changes)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("current", type=Path)
    parser.add_argument("--before", type=Path)
    parser.add_argument("--pairs", type=int, default=16)
    args = parser.parse_args()
    if args.pairs % 2 or not 2 <= args.pairs <= 100:
        parser.error("Use an even number of pairs from 2 to 100.")
    result = {"retainedPairs": args.pairs, "discardedPairs": 1}
    hashes = set()
    with tempfile.TemporaryDirectory(prefix="svo-profile-") as work:
        folder = Path(work).resolve()
        native = shutil.copy2(args.current, folder/"current")
        if args.before:
            prior = shutil.copy2(args.before, folder/"prior")

            def gate(i, arm):
                output = folder/f"trial-{i}-{arm}.jsonl"
                subprocess.run([[prior,native][arm], "bench", "--gate", "gpu", "--out", output],
                               check=True, cwd=folder, stdout=subprocess.DEVNULL)
                records = [json.loads(line) for line in output.read_text().splitlines()]
                rows = {r["metric"]: r for r in records}
                hashes.add(rows["voxel.aqueduct.file"]["hash"])
                return {"first_ms": rows["voxel.aqueduct.surface"]["value"]}

            result["priorVsCurrent"] = series(args.pairs, gate)

        def profile(_, arm):
            command = [native, "profile-surface", "--json"]
            if not arm:
                command.append("--source")
            row = json.loads(subprocess.check_output(command, cwd=folder))
            if row["library"] != ("embedded" if arm else "source"):
                raise RuntimeError("Expected an Xcode Release build with embedded Metal coverage.")
            hashes.add(row["sha256"])
            return row

        result["sourceVsEmbedded"] = series(args.pairs, profile)
        if len(hashes) != 1 or None in hashes:
            raise RuntimeError("Octree bytes changed across launches.")
        result["svobSHA256"] = hashes.pop()
    print(json.dumps(result, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
