"""Translate and compile DXBC with reflection, and inspect shipped Metal payloads."""
import argparse
from collections import Counter
import json
from pathlib import Path
import struct
import subprocess

import UnityPy

from census import segments


def translate(report_path, tool, output):
    report = json.loads(report_path.read_text())
    output.mkdir(parents=True, exist_ok=True)
    results = {}
    reasons = {2: "invalid_input_or_io", 3: "translation_failed",
               4: "no_metal_device", 5: "metal_compile_failed"}
    for digest, chunks in report["programs"].items():
        if "RDEF" not in chunks:
            results[digest] = {"status": "missing_rdef"}
            continue
        try:
            result = subprocess.run(
                [tool, report_path.parent / "dxbc" / f"{digest}.dxbc",
                 output / f"{digest}.metal"],
                capture_output=True, text=True, timeout=30,
            )
        except subprocess.TimeoutExpired:
            results[digest] = {"status": "timeout"}
            continue
        status = "library_compiled" if result.returncode == 0 else reasons.get(
            result.returncode, f"translator_exit_{result.returncode}")
        results[digest] = {"status": status, "functions": result.stdout.splitlines(),
                           "diagnostics": result.stderr}
    (output / "results.json").write_text(json.dumps(results, separators=(",", ":")) + "\n")
    print(dict(Counter(result["status"] for result in results.values())))


def shader_objects(path):
    return {obj.path_id: obj.read_typetree()
            for obj in UnityPy.load(str(path)).objects if obj.type.name == "Shader"}


def metal_programs(segments):
    table = segments[0]
    count, = struct.unpack_from("<I", table)
    for offset, length, segment in struct.iter_unpack("<III", table[4:4 + count * 12]):
        entry = segments[segment][offset:offset + length]
        marker = entry.find(b"\xfe\xca\x0d\xf0")
        if marker < 0:
            continue
        program_type, = struct.unpack_from("<I", entry, 4)
        name_offset, version, source_offset = struct.unpack_from("<III", entry, marker + 4)
        name = entry[marker + name_offset:marker + source_offset].rstrip(b"\0")
        source_length, = struct.unpack_from("<I", entry, marker - 4)
        source = entry[marker + source_offset:marker + source_length]
        if version != 7 or not (16 <= name_offset < source_offset < source_length
                                <= len(entry) - marker):
            raise ValueError("unexpected Metal payload header")
        yield program_type, name, source


def compare(windows, mac):
    win_objects, mac_objects = shader_objects(windows), shader_objects(mac)
    counts = Counter()
    for path_id, shader in mac_objects.items():
        reference = win_objects[path_id]
        apple = list(segments(shader, shader["platforms"].index(14)))
        bundled = list(segments(reference, reference["platforms"].index(14)))
        counts["identical" if apple == bundled else "different"] += 1
        programs = list(metal_programs(apple))
        counts.update(f"gpu_type_{kind}" for kind, _, _ in programs)
        print(path_id, shader["m_ParsedForm"]["m_Name"], len(programs),
              "Metal program records", "same segments" if apple == bundled else "different segments")
    print(dict(counts))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    subcommands = parser.add_subparsers(required=True)
    batch = subcommands.add_parser("translate")
    batch.add_argument("report_path", type=Path)
    batch.add_argument("tool", type=Path)
    batch.add_argument("output", type=Path)
    batch.set_defaults(run=translate)
    diff = subcommands.add_parser("compare")
    diff.add_argument("windows", type=Path)
    diff.add_argument("mac", type=Path)
    diff.set_defaults(run=compare)
    args = vars(parser.parse_args())
    args.pop("run")(**args)
