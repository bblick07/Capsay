#!/usr/bin/env python3
"""Creates `capsay-action:4b`, a text-only copy of `qwen3.5:4b`, in Ollama.

Stock qwen3.5:4b loads about 1 GB of image weights that Mac Control never uses.
This drops those tensors; the language weights are copied byte for byte.
Undo with: ollama rm capsay-action:4b
"""
import os, re, struct, subprocess, sys, tempfile

SOURCE, TARGET = "qwen3.5:4b", "capsay-action:4b"
SCALAR = {0: 1, 1: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 7: 1, 10: 8, 11: 8, 12: 8}


def run(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout


def strip(src, dst):
    with open(src, "rb") as f:
        def read(fmt):
            return struct.unpack("<" + fmt, f.read(struct.calcsize("<" + fmt)))[0]

        def string():
            return f.read(read("Q"))

        def skip(kind):
            if kind == 8:
                string()
            elif kind == 9:
                inner, n = read("I"), read("Q")
                if inner in SCALAR:
                    f.seek(SCALAR[inner] * n, 1)
                else:
                    for _ in range(n):
                        skip(inner)
            else:
                f.seek(SCALAR[kind], 1)

        assert f.read(4) == b"GGUF", "not a GGUF file"
        version, tensor_count, kv_count = read("I"), read("Q"), read("Q")
        align, kvs = 32, []
        for _ in range(kv_count):
            start = f.tell()
            key = string()
            kind = read("I")
            if key == b"general.alignment":
                align = struct.unpack("<I", f.read(4))[0]
            else:
                skip(kind)
            end = f.tell()
            if b".vision." not in key:
                f.seek(start)
                kvs.append(f.read(end - start))
        tensors = []
        for _ in range(tensor_count):
            name = string()
            dims = [read("Q") for _ in range(read("I"))]
            tensors.append([name, dims, read("I"), read("Q")])
        pad = lambda n: -n % align
        data = f.tell() + pad(f.tell())
        order = sorted(tensors, key=lambda t: t[3])
        size = os.fstat(f.fileno()).st_size
        ends = [t[3] for t in order[1:]] + [size - data]
        for t, end in zip(order, ends):
            t.append(end - t[3])  # includes padding up to the next tensor
        keep = [t for t in order if not t[0].startswith((b"v.", b"mm."))]
        print(f"keeping {len(keep)} of {len(tensors)} tensors")
        assert len(keep) < len(tensors), "no image tensors found"

        with open(dst, "wb") as out:
            out.write(b"GGUF" + struct.pack("<IQQ", version, len(keep), len(kvs)))
            for kv in kvs:
                out.write(kv)
            offset = 0
            for name, dims, kind, _, length in keep:
                out.write(struct.pack("<Q", len(name)) + name + struct.pack("<I", len(dims)))
                out.write(struct.pack(f"<{len(dims)}Q", *dims) + struct.pack("<IQ", kind, offset))
                offset += length + pad(length)
            out.write(b"\0" * pad(out.tell()))
            for _, _, _, start, length in keep:
                f.seek(data + start)
                left = length
                while left:
                    chunk = f.read(min(left, 16 << 20))
                    assert chunk, "source file is truncated"
                    out.write(chunk)
                    left -= len(chunk)
                out.write(b"\0" * pad(length))


def main():
    if TARGET in run("ollama", "list"):
        print(f"{TARGET} already exists.")
        return
    if SOURCE not in run("ollama", "list"):
        subprocess.run(["ollama", "pull", SOURCE], check=True)
    modelfile = run("ollama", "show", SOURCE, "--modelfile")
    blob = re.search(r"^FROM (/.+)$", modelfile, re.M).group(1)
    with tempfile.TemporaryDirectory() as tmp:
        gguf = os.path.join(tmp, "text.gguf")
        strip(blob, gguf)
        print(f"{os.path.getsize(blob) / 1e9:.2f} GB -> {os.path.getsize(gguf) / 1e9:.2f} GB")
        recipe = os.path.join(tmp, "Modelfile")
        rest = re.sub(r"^(#.*|FROM .*)\n", "", modelfile, flags=re.M)
        with open(recipe, "w") as f:
            f.write(f"FROM {gguf}\n{rest}")
        subprocess.run(["ollama", "create", TARGET, "-f", recipe], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    print(f"Created {TARGET}.")


if __name__ == "__main__":
    sys.exit(main())
