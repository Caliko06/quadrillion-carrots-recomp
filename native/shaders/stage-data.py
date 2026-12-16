"""Stage a local data copy with the official macOS engine resource file."""
import argparse
from pathlib import Path
import shutil
import subprocess

import UnityPy


def object_index(path):
    return {obj.path_id: obj.type.name for obj in UnityPy.load(str(path)).objects}


def stage(data, resource, output):
    data, resource, output = (path.resolve() for path in (data, resource, output))
    if output.is_relative_to(data) or output.exists():
        raise ValueError("output must be a new directory outside the original game data")
    relative = Path("Resources/unity default resources")
    old_index = object_index(data / relative)
    new_index = object_index(resource)
    if not old_index or old_index != new_index:
        raise ValueError("the engine resource object indexes differ")
    if shutil.disk_usage(output.parent).free < 3 * 1024**3:
        raise ValueError("less than 3 GiB free")
    subprocess.run(["cp", "-cR", data, output], check=True)
    target = output / relative
    with target.with_name(target.name + ".macos").open("xb") as copied:
        with resource.open("rb") as shipped:
            shutil.copyfileobj(shipped, copied)
    target.with_name(target.name + ".macos").replace(target)
    print(f"{len(new_index)} matching object IDs and types in {target}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("data", type=Path)
    parser.add_argument("resource", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    stage(args.data, args.resource, args.output)
