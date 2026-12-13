"""Time the CLI and its local brush phase separately. Requires a Release CLI."""
import json
import os
from pathlib import Path
import statistics
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / ".build/release/svo-bake"
OUT = ROOT / "build/validation"


def kib(folder):
    return int(subprocess.check_output(["du", "-sk", folder]).split()[0])


def invoke(*args):
    start = time.perf_counter_ns()
    report = subprocess.check_output([CLI, *args], text=True)
    return report, (time.perf_counter_ns() - start) / 1e6


def measure(folder, gpu):
    lines = []
    for line in (ROOT / "Examples/Cube.obj").read_text().splitlines():
        if line.startswith("v "):
            _, x, y, z = line.split()
            line = f"v {5*float(x)} {0.2*float(y)} {5*float(z)}"
        lines.append(line)
    mesh = folder / "slab.obj"
    mesh.write_text("\n".join(lines) + "\n")
    base = folder / "slab.svoproject"
    invoke("recipe", mesh, "--solid", "--cell-cm", "2", "--out", base)
    samples = []
    for radius in [0.5, 1.0, 2.0]:
        for index in range(3):
            key = f"{radius}-{index}"
            area = f"2.5,0.1,2.5,{radius}"
            paint = "roughness," + area + ",32"
            out = folder / ("paint" + key + ".svo")
            report, _ = invoke("repaint", base, "--edit", paint, "--out", out, "--json")
            row = json.loads(report)
            row.update(radius_m=radius, iteration=index)
            full = folder / ("full" + key + ".svo")
            _, row["full_paint_process_ms"] = invoke("bake", base, "--edit", paint, "--out", full)
            if full.read_bytes() != out.read_bytes():
                raise ValueError("Paint differs from a fresh bake")
            cpu = folder / ("cut" + key + ".svo")
            _, row["cut_process_ms"] = invoke("bake", base, "--edit", "cut," + area, "--out", cpu)
            if gpu:
                metal = folder / ("metal" + key + ".svo")
                _, row["metal_surface_cut_process_ms"] = invoke("bake", base, "--gpu", "--edit", "cut," + area, "--out", metal)
                if metal.read_bytes() != cpu.read_bytes():
                    raise ValueError("Metal surface and CPU bakes differ")
            samples.append(row)
        print("Radius", radius, "m", {k: round(statistics.median(s[k] for s in samples[-3:]), 3)
                                     for k in row if k.endswith("_ms")})
    return samples


def main():
    if OUT.is_symlink() or OUT.parent.is_symlink() or not CLI.is_file():
        raise SystemExit("Use a local build directory and build the Release CLI first.")
    df = subprocess.check_output(["df", "-Pk", ROOT], text=True)
    print(df)
    if int(df.splitlines()[1].split()[3]) < 40 * 1024 * 1024:
        raise SystemExit("Less than 40 GiB free.")
    OUT.mkdir(parents=True, exist_ok=True)
    used = kib(OUT)
    if used + 512 * 1024 >= 30 * 1024 * 1024:
        raise SystemExit("Insufficient evidence space.")
    run = Path(tempfile.mkdtemp(prefix="brush.", dir=OUT))
    print("Evidence in", run)
    (run / "preflight.log").write_text(df + f"Previous validation {used} KiB. Estimated additional space under 512 MiB.\n")
    work = run / "generated"
    work.mkdir()
    try:
        samples = measure(work, os.getenv("SVO_METAL_SURFACE") == "1")
        (run / "results.json").write_text(json.dumps(samples, indent=2) + "\n")
    finally:
        # Each tool invocation has returned before its generated files are eligible.
        check = subprocess.run(["lsof", "+D", work], capture_output=True)
        if check.returncode == 1 and not check.stdout and not check.stderr and not work.is_symlink():
            before = kib(run)
            for item in work.iterdir():
                if item.is_file() and not item.is_symlink() and item.suffix in (".obj", ".svo", ".svoproject"):
                    item.unlink()
            work.rmdir()
            (run / "cleanup.log").write_text(f"Removed this run’s slab and temporary bakes. Before {before} KiB, after {kib(run)} KiB.\n")
        else:
            (run / "cleanup.log").write_text("Could not confirm outputs idle. Kept the generated files.\n")


if __name__ == "__main__":
    main()
