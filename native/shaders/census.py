"""Inventory Unity shader objects and extract their unique DXBC containers."""
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import struct

import lz4.block
import UnityPy
from UnityPy.files import SerializedFile


def segments(shader, platform_index):
    blob = bytes(shader["compressedBlob"])
    fields = ("offsets", "compressedLengths", "decompressedLengths")
    for offset, size, decoded_size in zip(
        *(shader[field][platform_index] for field in fields), strict=True
    ):
        yield lz4.block.decompress(blob[offset:offset + size],
                                   uncompressed_size=decoded_size) if size else b""


def containers(data):
    cursor = 0
    while (start := data.find(b"DXBC", cursor)) >= 0:
        cursor = start + 4
        if start + 32 > len(data):
            continue
        version, size, count = struct.unpack_from("<III", data, start + 20)
        if version != 1 or not 32 + count * 4 <= size <= len(data) - start:
            continue
        program = data[start:start + size]
        chunks = []
        for index in range(count):
            offset, = struct.unpack_from("<I", program, 32 + 4 * index)
            if not 32 + count * 4 <= offset <= size - 8:
                break
            tag, length = struct.unpack_from("<4sI", program, offset)
            if offset + 8 + length > size:
                break
            chunks.append(tag.decode("ascii", errors="replace"))
        else:
            if {"SHDR", "SHEX"}.intersection(chunks):
                yield program, chunks
                cursor = start + size


def input_files(root):
    for path in sorted(root.rglob("*")):
        if path.is_file() and (path.suffix in {".assets", ".bundle"} or
                               path.name in {"globalgamemanagers", "unity default resources",
                                             "unity_builtin_extra"} or
                               path.name in {f"level{i}" for i in range(7)}):
            yield path


def compute_info(shader):
    variants = []
    code = []
    for variant in shader["variants"]:
        kernels = []
        for kernel in variant["kernels"]:
            entries = kernel["uniqueVariants"]
            code.extend(bytes(entry["code"]) for entry in entries)
            kernels.append({
                "name": kernel["name"],
                "unique_variants": len(entries),
                "variant_indices": kernel["variantIndices"],
                "keyword_fields": {key: value for key, value in kernel.items()
                                   if "keyword" in key.lower()},
            })
        variants.append({"renderer": variant["targetRenderer"], "kernels": kernels})
    return variants, code


def graphics_info(shader):
    parsed = shader["m_ParsedForm"]
    names = parsed["m_KeywordNames"]
    variants = []
    for subshader_index, subshader in enumerate(parsed["m_SubShaders"]):
        for pass_index, shader_pass in enumerate(subshader["m_Passes"]):
            for stage, program in shader_pass.items():
                if not stage.startswith("prog"):
                    continue
                groups = [program["m_SubPrograms"], *program["m_PlayerSubPrograms"]]
                for group_index, group in enumerate(groups):
                    for entry in group:
                        variants.append({
                            "subshader": subshader_index, "pass": pass_index, "stage": stage,
                            "group": group_index - 1, "blob": entry["m_BlobIndex"],
                            "gpu_type": entry["m_GpuProgramType"],
                            "keyword_indices": entry["m_KeywordIndices"],
                        })
    return names, variants


def classify(path, name):
    if path.name in {"unity default resources", "unity_builtin_extra"}:
        return "Unity engine resource"
    if name.startswith(("Universal Render Pipeline/", "Hidden/Universal Render Pipeline/",
                        "Hidden/URP/", "Hidden/Universal/")):
        return "URP namespace"
    if name.startswith(("Quadrillion Carrots/", "QuadrillionCarrots/",
                        "Hidden/QuadrillionCarrots/", "Custom/")):
        return "custom namespace"
    if name.startswith(("Hidden/ProBuilder/", "ProBuilder6/", "TextMeshPro/", "Polyart/")):
        return "package or vendor namespace"
    return "unconfirmed"


def census(root, output):
    program_dir = output / "dxbc"
    program_dir.mkdir(parents=True, exist_ok=True)
    objects, programs, files = [], {}, []
    for path in input_files(root):
        env = UnityPy.load(str(path))
        platform_fields = [
            {"file": serialized.name, "platform": int(serialized.target_platform)}
            for serialized in env.assets if isinstance(serialized, SerializedFile)
        ]
        files.append({"path": str(path.relative_to(root)), "serialized": platform_fields})
        for obj in env.objects:
            kind = obj.type.name
            if kind not in {"Shader", "ComputeShader"}:
                continue
            shader = obj.read_typetree()
            if kind == "Shader":
                keywords, variants = graphics_info(shader)
                name = shader["m_ParsedForm"]["m_Name"] or shader["m_Name"]
                platforms = shader["platforms"]
                data = list(segments(shader, platforms.index(4))) if 4 in platforms else []
            else:
                variants, data = compute_info(shader)
                name = shader["m_Name"]
                keywords = {key: value for key, value in shader.items()
                            if "keyword" in key.lower()}
                platforms = [variant["renderer"] for variant in variants]
            hashes = []
            for entry in data:
                for program, chunks in containers(entry):
                    digest = hashlib.sha256(program).hexdigest()
                    hashes.append(digest)
                    if digest not in programs:
                        programs[digest] = chunks
                        (program_dir / f"{digest}.dxbc").write_bytes(program)
            objects.append({
                "file": str(path.relative_to(root)), "serialized_file": obj.assets_file.name,
                "path_id": obj.path_id, "type": kind, "name": name,
                "classification": classify(path, name), "platforms": platforms,
                "keywords": keywords, "variants": variants, "dxbc": hashes,
            })
    report = {"files": files, "objects": objects, "programs": programs}
    (output / "census.json").write_text(json.dumps(report, separators=(",", ":")) + "\n")
    print("Objects", dict(Counter(obj["type"] for obj in objects)))
    print("DXBC occurrences", sum(len(obj["dxbc"]) for obj in objects))
    print("Unique DXBC", len(programs), "with RDEF", sum("RDEF" in tags for tags in programs.values()))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("data", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    census(args.data, args.output)
