"""Check both voxel versions, a v1-only host and corruption in a private queue."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import zlib


# Exact canonical tickets captured at f30ae83, before enabling the new formats.
V1_TICKETS = (
    "bf99b73801ba015acabb3bc71a8db5afce3e298c988871a597b82df1a9058972",
    "e36e6982ccb3214a99d725c1f5c88965d7ded084a33e20169800fcce1cd23050",
)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--cli", default=".build/release/svo-bake")
    parser.add_argument("--expect-v2", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    os.chdir(root)
    (root / "build").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=root / "build", prefix="svo-link.") as name:
        work = Path(name)
        env = dict(os.environ, STUDIO_LINK_ROOT=name)

        def run(*command):
            return subprocess.check_output([args.cli, *command], env=env, text=True)

        base = work / "source.svoproject"
        run("recipe", "Examples/Cube.obj", "--solid", "--cell-cm", "5", "--out", base)
        run("bake", base, "--out", work / "base.svo")
        run("stream", base, "--out", work / "live.svo")
        run("edit-log", base, "--edit", "cut,0.5,0.5,0.5,0.2", "--out", work / "cut.svoedits")
        brush = ["--edit", "cut-brick,0.5,0.5,0.5,0.2", "--brick", "Examples/Knob.i16"]
        run("edit-log", base, *brush, "--out", work / "brick.svoedits")
        report = json.loads(run("stream", base, *brush, "--previous", work / "live.svo",
                                "--incremental", "--out", work / "edited.svo", "--json"))
        assert report["generation"] == 2
        run("flatten", work / "edited.svo", "--out", work / "flat.svo")
        run("replay", base, work / "brick.svoedits", "--expect-count", "1", "--out", work / "replay.svo")
        assert (work / "flat.svo").read_bytes() == (work / "replay.svo").read_bytes()
        channel = work / "local"
        sequence = [(1, "base.svo"), (1, "cut.svoedits"), (2, "edited.svo"), (2, "brick.svoedits"), (1, "base.svo")]
        for seq, (version, filename) in enumerate(sequence, 1):
            path = work / filename
            data = path.read_bytes()
            assert int.from_bytes(data[4:8], "little") == version
            item = json.loads(run("link", "send", path, "--channel", "local", "--id", "test"))
            ticket = (channel / f"ticket-{seq}.json").read_bytes()
            assert json.loads(ticket) == item
            if seq <= len(V1_TICKETS):
                assert hashlib.sha256(ticket).hexdigest() == V1_TICKETS[seq-1], ticket
            assert item["seq"] == seq and item["formatVersion"] == version
            assert item["assetKind"] == path.suffix[1:] and item["crc32"] == zlib.crc32(data)
            assert (channel / item["path"]).read_bytes() == data and item["bytes"] == len(data)

        # No channel name is embedded in a ticket. Give each host the exact same queue.
        shutil.copytree(channel, work / "legacy")
        shutil.copytree(channel, work / "damaged")
        with (work / "damaged" / "asset-3.svo").open("r+b") as file:
            original = file.read(1)[0]
            file.seek(0)
            file.write(bytes([original ^ 1]))

        for name, missing in [("local", {}), ("legacy", {3: "svo", 4: "svoedits"}), ("damaged", {3: "CRC"})]:
            host = work / "receiver"
            flags = ["-DSL_SVO_MAX_VERSION=1"] if name == "legacy" else []
            subprocess.run(["cc", "-std=c99", "-Wall", "-Wextra", "-Werror", "-pedantic", *flags,
                            "-IRuntime", "Examples/receiver.c", "-o", host], check=True)
            result = subprocess.run([host, work / name], capture_output=True, text=True)
            assert result.returncode == int(bool(missing)), result
            received = [int(line.split()[0]) for line in result.stdout.splitlines()]
            assert received == [seq for seq in range(1, 6) if seq not in missing], result
            for seq in range(1, 6):
                ack = json.loads(run("link", "status", "--channel", name, "--seq", str(seq)))
                assert ack["status"] == "rejected" and ack["seq"] == seq
                if seq not in missing:
                    assert ack["message"] == "inspection only"
                elif name == "legacy":
                    assert ack["message"] == f"unsupported {missing[seq]} formatVersion 2 (maximum 1)"
                else:
                    assert ack["message"] == "CRC32 mismatch"
            assert subprocess.check_output([host, work / name]) == b""
            print(name, "C99 inspected", received, "rejected before inspection", sorted(missing))


if __name__ == "__main__":
    main()
