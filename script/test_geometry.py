#!/usr/bin/env python3
"""Exercise real OBJ processing, both bakers and an independent SVOB reader.

Only the test runner needs Python. All production baking and inspection are
native. Work in a fresh directory and keep a JSON summary on standard output.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
TESTS = ROOT/'Tests/Runtime'
# Also check the input triangle counts. A broken generator must not make
# the test pass by quietly dropping the difficult part of a mesh.
CASES = {
    'Corner': ('6.25', 70_001),
    'Near': ('6.25', 70_001),
    'Mid': ('6.25', 70_001),
    'Needles': ('6.25', 34_001),
    'Layers': ('1', 166_400),
    'Trefoil': ('1', 46_080),
    'Pair': ('1', 184_320),
    'Weave': ('1', 995_328),
}


def checked(*args):
    result = subprocess.run(args, text=True, stdout=subprocess.PIPE)
    if result.returncode:
        print(result.stdout, file=sys.stderr)
        result.check_returncode()
    return result.stdout


def digest(file):
    value = hashlib.sha256()
    with file.open('rb') as source:
        for part in iter(lambda: source.read(1024*1024), b''):
            value.update(part)
    return value.hexdigest()


def check_mesh(cli, folder, name, metal):
    size, triangles = CASES[name]
    source = folder/(name+'.obj')

    def bake(backend):
        file = folder/(name+'-'+backend+'.svo')
        start = time.monotonic()
        checked(cli, 'bake', source, '--cell-cm', size, '--partitioned',
                '--'+backend, '--out', file)
        return file, round(1000*(time.monotonic()-start), 2)

    cpu, ms = bake('cpu')
    report = json.loads(checked(cli, 'coverage', source, '--cell-cm', size,
                                '--against', cpu, '--require-pass', '--json'))
    reference = json.loads(checked(folder/'coverage', source, cpu))
    checks = {
        'triangles': triangles,
        'depth': reference['depth'],
        'bakedCells': reference['cells'],
        'exactCells': reference['exact'],
        'matchedCells': reference['exact'],
        'missingCells': 0,
        'outsideCells': 0,
        'boundaryCells': reference['extra'],
        'passed': True,
    }
    if reference['triangles'] != triangles or not reference['exact']:
        raise RuntimeError(f'{name} has unexpected geometry: {reference}')
    for key, expected in checks.items():
        if report[key] != expected:
            raise RuntimeError(f'{name} {key}: expected {expected}, got {report[key]}')
    summary = dict(name=name, cellCM=float(size), sha256=digest(cpu),
                   bytes=cpu.stat().st_size, cpuMS=ms, **checks)
    if metal:
        gpu, summary['metalMS'] = bake('gpu')
        summary['metalSHA256'] = digest(gpu)
        if summary['metalSHA256'] != summary['sha256']:
            raise RuntimeError(f'{name} CPU and Metal differ: {summary}')
        gpu.unlink()
    print(f"{name}: {report['matchedCells']:,} covered, "
          f"{report['boundaryCells']:,} boundary extras", file=sys.stderr, flush=True)
    source.unlink()
    cpu.unlink()
    return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--cli', type=Path, default=ROOT/'.build/release/svo-bake')
    parser.add_argument('--large', action='store_true', help='include the 995,328-triangle weave')
    parser.add_argument('--metal', action='store_true', help='require identical Metal file digests')
    options = parser.parse_args()
    cli = options.cli.resolve()
    if not cli.is_file():
        parser.error('build svo-bake in Release first, or pass --cli PATH')
    with tempfile.TemporaryDirectory(prefix='svob-geometry-') as directory:
        folder = Path(directory)
        checked(os.environ.get('CXX', 'c++'), '-O2', '-std=c++20', '-ffp-contract=off',
                TESTS/'coverage.cpp', '-o', folder/'coverage')
        message = checked(sys.executable, '-B', TESTS/'geometry_fixtures.py', folder,
                          *(['--large'] if options.large else []))
        print(message, end='', file=sys.stderr)
        reports = [check_mesh(cli, folder, name, options.metal)
                   for name in CASES if options.large or name != 'Weave']
        print(json.dumps({'metal': options.metal, 'scenes': reports}, indent=2))


if __name__ == '__main__':
    main()
