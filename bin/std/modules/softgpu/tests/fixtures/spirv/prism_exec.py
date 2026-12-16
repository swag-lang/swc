#!/usr/bin/env python3
"""Builds the tests that run real Prism compute shaders against independent numpy references.

    python3 prism_exec.py

Each case below prepares the input buffers of one Prism shader, computes the expected output with
numpy in float32 (the operation order of the GLSL, one rounding per operation), compiles the
shader the way the Vulkan device of Prism does (prelude of prism-all.py, glslangValidator) into
prism/<name>.spv, and writes ../../cases/functional/spirv.prismexec.swg with the inputs and the
expected words.
"""
import importlib.util, os, struct, subprocess, sys
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
PRISM_SRC = os.path.join(HERE, "..", "..", "..", "..", "prism", "src")

def load_prism_all():
    """Loads the expansion function of prism-all.py without running its driver."""
    text = open(os.path.join(HERE, "prism-all.py"), encoding="utf-8").read()
    head = text.split("def main():")[0]
    namespace = {}
    exec(compile(head, "prism-all.py", "exec"), namespace)
    return type("PrismAll", (), namespace)


prism_all = load_prism_all()
f32 = np.float32


def fb(x):
    return struct.unpack('<I', struct.pack('<f', float(f32(x))))[0]


def bf(u):
    return f32(struct.unpack('<f', struct.pack('<I', u & 0xFFFFFFFF))[0])


def u32(v):
    return v & 0xFFFFFFFF


def read_source(relative):
    return open(os.path.join(PRISM_SRC, relative), encoding="utf-8").read()


def compile_shader(name, text, stage="comp"):
    """Expands the Prism prelude exactly as the Vulkan device does and compiles to prism/<name>.spv; keeps the GLSL."""
    expanded = prism_all.expand(text, "c")
    base = os.path.join(HERE, "prism", name)
    open(base + ".glsl", "w", encoding="utf-8", newline="\n").write(expanded)
    src = base + "." + stage
    open(src, "w", encoding="utf-8", newline="\n").write(expanded)
    subprocess.check_call(["glslangValidator", "-V", "--target-env", "vulkan1.3", "--amb", "--aml", "-S", stage, src,
                           "-o", base + ".spv"], stdout=subprocess.DEVNULL)
    os.remove(src)


def hexlist(words, per=8, indent="        "):
    rows = []
    for i in range(0, len(words), per):
        rows.append(indent + ", ".join("0x%08X" % u32(w) for w in words[i:i + per]))
    return ",\n".join(rows)


TESTS = []


def array(name, words):
    return "    var %s: [%d] u32 = [\n%s]\n" % (name, len(words), hexlist(words))


def check(out_name, got_expr, expected, comment):
    return ("    let %s = [%s]\n" % (out_name, got_expr), expected, comment)


# ---------------------------------------------------------------- joint palette
def case_jointpalette():
    rng = np.random.RandomState(7)
    records = [(0, 5, 0), (15, 3, 15), (24, 70, 24)]            # first joint element, joint count, first inverse bind element
    elements = []
    total = 24 + 70 * 3
    poses = rng.uniform(-2, 2, size=(total, 4)).astype(f32)
    binds = rng.uniform(-1.5, 1.5, size=(total, 4)).astype(f32)
    out = poses.copy()
    for first, count, bind in records:
        for j in range(count):
            b0, b1, b2 = binds[bind + j * 3: bind + j * 3 + 3]
            for c in range(3):
                p = poses[first + j * 3 + c]
                with np.errstate(all='ignore'):
                    v = (((b0 * p[0] + b1 * p[1]) + b2 * p[2]) + np.array([0, 0, 0, p[3]], dtype=f32))
                out[first + j * 3 + c] = v.astype(f32)
    frame = [fb(x) for x in poses.reshape(-1)]
    inverse = [fb(x) for x in binds.reshape(-1)]
    expected = [fb(x) for x in out.reshape(-1)]
    recs = []
    for r in records:
        recs += [r[0], r[1], r[2], 0]
    compile_shader("jointpalette.comp", read_source("renderer/world/shaders/jointpalette.comp"))
    body = ("    var frame: [%d] u32 = [\n%s]\n    var inverse: [%d] u32 = [\n%s]\n    var records: [%d] u32 = [\n%s]\n"
            "    var expected: [%d] u32 = [\n%s]\n" % (len(frame), hexlist(frame), len(inverse), hexlist(inverse),
                                                        len(recs), hexlist(recs), len(expected), hexlist(expected)))
    body += """    var binds = TestBindings{}
    let frameBuffer = binds.addBuffer(0, 2, 0, frame)
    discard binds.addBuffer(0, 2, 1, inverse)
    discard binds.addBuffer(0, 2, 2, records)
    binds.setPush([0, 1, 2, 3])
    discard runCompute(ref binds, "prism/jointpalette.comp.spv", [3, 1, 1])
    for i in %d
    {
        Swag.require(binds.word(frameBuffer, cast(u32, i)) == expected[i])
    }
""" % len(expected)
    TESTS.append(("The joint palette shader completes the joint matrices of three instances in place; the reference is numpy float32.", body))


# ---------------------------------------------------------------- light clusters
def case_lightclusters():
    rng = np.random.RandomState(11)
    tilesX, tilesY, slices = 5, 4, 3
    clusters = tilesX * tilesY * slices
    xs = np.linspace(-2.0, 2.0, tilesX + 1).astype(f32)
    ys = np.linspace(-1.5, 1.5, tilesY + 1).astype(f32)
    depths = np.array([0.5, 2.0, 6.0, 20.0], dtype=f32)
    lights = []
    for i in range(14):
        c = [rng.uniform(-2.5, 2.5), rng.uniform(-2.0, 2.0), rng.uniform(0.6, 18.0)]
        r = rng.uniform(0.3, 2.5)
        plane = [0, 0, 0, 0]
        if i % 3 == 1:
            n = rng.uniform(-1, 1, 3)
            n /= np.linalg.norm(n)
            plane = [n[0], n[1], n[2], rng.uniform(-2, 2)]
        lights.append((np.array(c, dtype=f32), f32(r), np.array(plane, dtype=f32), 100 + i))
    # Per slice: the lights whose z range overlaps it, with a tile rectangle that covers every tile.
    pairs, slice_pairs = [], []
    for s in range(slices):
        first = len(pairs)
        for li, (c, r, plane, gpu) in enumerate(lights):
            if c[2] + r >= depths[s] and c[2] - r <= depths[s + 1]:
                c0 = max(0, int(np.searchsorted(xs, c[0] - r) - 1)); c1 = min(tilesX - 1, int(np.searchsorted(xs, c[0] + r)))
                r0 = max(0, int(np.searchsorted(ys, c[1] - r) - 1)); r1 = min(tilesY - 1, int(np.searchsorted(ys, c[1] + r)))
                pairs.append((li, c0 | (c1 << 8) | (r0 << 16) | (r1 << 24)))
        slice_pairs.append((first, len(pairs) - first))

    header = [0] * 16
    header[8], header[9], header[10] = tilesX, tilesY, slices
    inputWord = 16
    inputs = []
    for s in range(slices):
        inputs += [fb(depths[s]), fb(depths[s + 1]), slice_pairs[s][0], slice_pairs[s][1]]
    for s in range(slices):
        for x in range(tilesX):
            inputs += [fb(xs[x]), fb(xs[x + 1])]
        for y in range(tilesY):
            inputs += [fb(ys[y]), fb(ys[y + 1])]
    for c, r, plane, gpu in lights:
        inputs += [fb(c[0]), fb(c[1]), fb(c[2]), fb(r)] + [fb(p) for p in plane] + [gpu]
    for li, rect in pairs:
        inputs += [li, rect]
    clustersTexel = (inputWord + len(inputs) + 3) // 4
    clusterWords = clusters * 2
    indicesTexel = clustersTexel + (clusterWords + 3) // 4
    header[14], header[15] = clustersTexel, indicesTexel
    maxIndices = len(pairs) * tilesX * tilesY
    total_words = indicesTexel * 4 + maxIndices + 4
    words = header + inputs
    words += [0] * (total_words - len(words))

    # Reference: operation order of the shader, each operation rounded to float32.
    boundCount = len(lights)
    boundsWord = inputWord + slices * 4 + slices * (tilesX + tilesY) * 2
    counts, lists = [], []
    for cluster in range(clusters):
        tiles = tilesX * tilesY
        s, tile = cluster // tiles, cluster % tiles
        x, y = tile % tilesX, tile // tilesX
        near, far = depths[s], depths[s + 1]
        minX, maxX, minY, maxY = xs[x], xs[x + 1], ys[y], ys[y + 1]
        hit = []
        first, count = slice_pairs[s]
        for pair in range(first, first + count):
            li, rect = pairs[pair]
            if x < (rect & 0xFF) or x > ((rect >> 8) & 0xFF) or y < ((rect >> 16) & 0xFF) or y > (rect >> 24):
                continue
            c, r, plane, gpu = lights[li]
            with np.errstate(all='ignore'):
                dz = max(max(f32(near - c[2]), f32(c[2] - far)), f32(0)); dzs = f32(dz * dz)
                rs = f32(r * r)
                dy = max(max(f32(minY - c[1]), f32(c[1] - maxY)), f32(0)); dys = f32(dy * dy)
                dx = max(max(f32(minX - c[0]), f32(c[0] - maxX)), f32(0))
                dist = f32(f32(f32(dx * dx) + dys) + dzs)
                if dist > rs:
                    continue
                if plane[0] != 0 or plane[1] != 0 or plane[2] != 0 or plane[3] != 0:
                    de = far if plane[2] > 0 else near
                    front = f32(f32(f32(f32((maxX if plane[0] > 0 else minX) * plane[0]) + f32((maxY if plane[1] > 0 else minY) * plane[1])) + f32(de * plane[2])) + plane[3])
                    if front < 0:
                        continue
            hit.append(gpu)
        counts.append(len(hit))
        lists.append(hit)
    expected = list(words)
    run = 0
    for cluster in range(clusters):
        expected[clustersTexel * 4 + cluster * 2] = run
        expected[clustersTexel * 4 + cluster * 2 + 1] = counts[cluster]
        for k, gpu in enumerate(lists[cluster]):
            expected[indicesTexel * 4 + run + k] = gpu
        run += counts[cluster]
    assert run > 0 and max(counts) > 1, "the scene must light some clusters"

    src = read_source("lighting/shaders/lightclusters.comp")
    for variant, define in (("count", "LIGHT_CLUSTERS_COUNT"), ("offsets", "LIGHT_CLUSTERS_OFFSETS"), ("list", "LIGHT_CLUSTERS_LIST")):
        compile_shader("lightclusters." + variant + ".comp", "#version 450\n#define %s\n%s" % (define, src))

    body = array("words", words) + array("expected", expected)
    body += """    var binds = TestBindings{}
    let buffer = binds.addBuffer(0, 2, 0, words)
    binds.setPush([0, %d, %d, 0])
    let groups = %d
    discard runCompute(ref binds, "prism/lightclusters.count.comp.spv", [groups, 1, 1])
    discard runCompute(ref binds, "prism/lightclusters.offsets.comp.spv", [1, 1, 1])
    discard runCompute(ref binds, "prism/lightclusters.list.comp.spv", [groups, 1, 1])
    var mismatches = 0
    for i in %d
    {
        if binds.word(buffer, cast(u32, i)) != expected[i]
        {
            mismatches += 1
        }
    }

    Swag.require(mismatches == 0)
""" % (inputWord, boundCount, (clusters + 63) // 64, len(expected))
    TESTS.append(("The light grid build counts, places and lists the lights of %d clusters through its three passes; the reference repeats its float32 arithmetic in numpy." % clusters, body))


def main():
    case_jointpalette()
    case_lightclusters()
    out = ["#global namespace SoftGpuTests\n\nusing Swag, Core\n\n// Generated by tests/fixtures/spirv/prism_exec.py; do not edit by hand.\n"]
    for comment, body in TESTS:
        out.append("// %s\n#test\n{\n%s}\n" % (comment, body))
    path = os.path.join(HERE, "..", "..", "cases", "functional", "spirv.prismexec.swg")
    open(path, "w").write("\n".join(out))


main()
