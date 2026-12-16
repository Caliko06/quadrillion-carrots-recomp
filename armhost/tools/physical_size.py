"""Bytes actually allocated on disk by trees or files. APFS clones share blocks, so du over-counts them.
usage: physical_size.py label=path [label=path ...]   each label counts only blocks not already counted."""
import fcntl, os, stat, struct, sys

F_LOG2PHYS_EXT = 65


def extents(path):
    fd = os.open(path, os.O_RDONLY)
    try:
        size, off = os.fstat(fd).st_size, 0
        while off < size:
            out = fcntl.fcntl(fd, F_LOG2PHYS_EXT, struct.pack("<Iqq", 0, size - off, off))
            _, run, dev = struct.unpack("<Iqq", out)
            if run <= 0:
                break
            if dev >= 0:
                yield dev, dev + run
            off += run
    except OSError:
        return
    finally:
        os.close(fd)


def files(root):
    if os.path.isfile(root):
        yield root
    for dp, _, names in os.walk(root, followlinks=False):
        for n in names:
            yield os.path.join(dp, n)


def union(spans):
    total, end = 0, -1
    for a, b in sorted(spans):
        total += max(0, b - max(a, end))
        end = max(end, b)
    return total


seen, before = [], 0
for arg in sys.argv[1:]:
    label, root = arg.split("=", 1)
    logical = 0
    for f in files(root):
        if stat.S_ISREG(os.lstat(f).st_mode):
            logical += os.lstat(f).st_size
            seen.extend(extents(f))
    after = union(seen)
    print(f"{label:8s} {(after - before) / 1e9:7.3f} GB on disk   ({logical / 1e9:6.3f} GB of files)")
    before = after
print(f"{'total':8s} {before / 1e9:7.3f} GB on disk")
