"""Exercise the pinned SVO kinds in a private, offline Studio Link channel."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile
import zlib


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--expect-v2", action="store_true")
    parser.add_argument("--cli", default=".build/release/svo-bake")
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
        run("edit-log", base, "--edit", "cut-brick,0.5,0.5,0.5,0.2", "--brick", "Examples/Knob.i16",
            "--out", work / "brick.svoedits")
        channel = work / "local"
        sent = []
        for version, filename in [(1, "base.svo"), (1, "cut.svoedits"), (2, "live.svo"), (2, "brick.svoedits")]:
            path = work / filename
            data = path.read_bytes()
            assert int.from_bytes(data[4:8], "little") == version
            result = subprocess.run([args.cli, "link", "send", path, "--channel", "local", "--id", "test"],
                                    capture_output=True, env=env, text=True)
            if version == 2 and not args.expect_v2:
                assert result.returncode and "formatVersion" in result.stderr, result
                assert not (channel / "ticket-3.json").exists()
                continue
            result.check_returncode()
            item = json.loads(result.stdout)
            assert item["seq"] == len(sent) + 1 and item["formatVersion"] == version
            assert item["assetKind"] == path.suffix[1:] and item["crc32"] == zlib.crc32(data)
            assert (channel / item["path"]).read_bytes() == data and item["bytes"] == len(data)
            sent.append(item["seq"])
        host = work / "receiver"
        subprocess.run(["cc", "-std=c99", "-IRuntime", "Examples/receiver.c", "-o", host], check=True)
        lines = subprocess.check_output([host, channel], text=True).splitlines()
        assert [int(line.split()[0]) for line in lines] == sent
        for seq in sent:
            ack = json.loads(run("link", "status", "--channel", "local", "--seq", str(seq)))
            assert ack["status"] == "rejected" and ack["message"] == "inspection only"
        print("Ordered C99 inspection and CRC checks passed", sent)


if __name__ == "__main__":
    main()
