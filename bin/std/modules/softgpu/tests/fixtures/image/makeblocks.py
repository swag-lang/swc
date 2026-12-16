#!/usr/bin/env python3
"""Generates the known-answer block tables of image.compressed.*.swg.

    python3 makeblocks.py <output-directory>

Requires numpy, Pillow (BC1-BC5 and BC7 reference), texture2ddecoder (ETC2 reference) and
astc-encoder-py (ASTC reference, the Arm astcenc decoder). Random blocks are seeded, so the output
is reproducible. BC6H has no external 8-bit oracle that is exact, so its tables come from
bc6h_reference() below, a direct transcription of the Direct3D 11 functional specification.
"""
import io
import struct
import sys
from pathlib import Path

import numpy as np
from PIL import Image


def dds(width, height, fourcc, dxgi, data):
    flags = 0x1 | 0x2 | 0x4 | 0x1000 | 0x80000
    header = b'DDS ' + struct.pack('<7I', 124, flags, height, width, len(data), 0, 1) + b'\0' * 44
    pixel_format = struct.pack('<2I4s5I', 32, 4, b'DX10' if dxgi else fourcc, 0, 0, 0, 0, 0)
    caps = struct.pack('<5I', 0x1000, 0, 0, 0, 0)
    out = header + pixel_format + caps
    if dxgi:
        out += struct.pack('<5I', dxgi, 3, 0, 1, 0)
    return out + data


def pillow_decode(block, fourcc=None, dxgi=None):
    image = Image.open(io.BytesIO(dds(4, 4, fourcc, dxgi, block)))
    image.load()
    return np.array(image.convert('RGBA'), dtype=np.uint8).reshape(16, 4)


def swag_array(values, per_line=16):
    lines = []
    for start in range(0, len(values), per_line):
        lines.append('    ' + ', '.join(f'{v:#04x}' for v in values[start:start + per_line]) + ',')
    return '\n'.join(lines)


def emit(name, blocks, expected, size):
    flat = []
    for block, texels in zip(blocks, expected):
        flat += list(block) + list(texels.reshape(-1))
    return f'const {name}: [{len(flat)}] u8 = [\n{swag_array(flat)}\n]\n'


def main():
    out = Path(sys.argv[1])
    rng = np.random.default_rng(20260101)
    text = {}

    def random_blocks(count, size):
        return [bytes(rng.integers(0, 256, size, dtype=np.uint8)) for _ in range(count)]

    # BC1: random blocks cover both palettes.
    blocks = random_blocks(24, 8)
    text['Bc1'] = emit('Bc1Blocks', blocks, [pillow_decode(b, b'DXT1') for b in blocks], 8)

    # BC2 and BC3 color blocks always use the four-color palette, whatever the order of the endpoints.
    blocks = random_blocks(24, 16)
    text['Bc2'] = emit('Bc2Blocks', blocks, [pillow_decode(b, b'DXT3') for b in blocks], 16)
    blocks = random_blocks(24, 16)
    text['Bc3'] = emit('Bc3Blocks', blocks, [pillow_decode(b, b'DXT5') for b in blocks], 16)

    blocks = random_blocks(24, 8)
    expected = []
    for b in blocks:
        t = pillow_decode(b, None, 80)
        t[:, 1] = 0
        t[:, 2] = 0
        t[:, 3] = 255
        expected.append(t)
    text['Bc4'] = emit('Bc4Blocks', blocks, expected, 8)

    blocks = random_blocks(24, 16)
    expected = []
    for b in blocks:
        t = pillow_decode(b, None, 83)
        t[:, 2] = 0
        t[:, 3] = 255
        expected.append(t)
    text['Bc5'] = emit('Bc5Blocks', blocks, expected, 16)

    # BC7: twelve random blocks per mode, the mode forced through its unary prefix.
    blocks = random_blocks(96, 16)
    for mode in range(8):
        for k in range(12):
            block = bytearray(blocks[mode * 12 + k])
            block[0] = (block[0] & ~((1 << (mode + 1)) - 1) & 0xFF) | (1 << mode)
            blocks[mode * 12 + k] = bytes(block)
    text['Bc7'] = emit('Bc7Blocks', blocks, [pillow_decode(b, None, 98) for b in blocks], 16)

    import texture2ddecoder as t2d
    def etc2_mode(b):
        if not b[3] & 2:
            return 'individual'
        for index, name in enumerate(('T', 'H', 'planar')):
            high = b[index] >> 3
            delta = b[index] & 7
            delta = delta - 8 if delta >= 4 else delta
            if not 0 <= high + delta <= 31:
                return name
        return 'differential'

    blocks = random_blocks(64, 8)
    wanted = {'T': 12, 'H': 12, 'planar': 12}
    while any(wanted.values()):
        b = bytearray(random_blocks(1, 8)[0])
        b[3] |= 2
        mode = etc2_mode(b)
        if wanted.get(mode):
            wanted[mode] -= 1
            blocks.append(bytes(b))
    expected = []
    for b in blocks:
        bgra = np.frombuffer(t2d.decode_etc2(b, 4, 4), dtype=np.uint8).reshape(16, 4)
        expected.append(bgra[:, [2, 1, 0, 3]].copy())
    text['Etc2Rgb'] = emit('Etc2RgbBlocks', blocks, expected, 8)

    blocks = random_blocks(48, 16)
    expected = []
    for b in blocks:
        bgra = np.frombuffer(t2d.decode_etc2a8(b, 4, 4), dtype=np.uint8).reshape(16, 4)
        expected.append(bgra[:, [2, 1, 0, 3]].copy())
    text['Etc2Rgba'] = emit('Etc2RgbaBlocks', blocks, expected, 16)

    # BC6H: reference decoder, four blocks per defined mode and one per reserved mode.
    import bc6h_reference
    rng6 = np.random.default_rng(6)
    for name, signed in (('Bc6hU', False), ('Bc6hS', True)):
        flat = []
        for mode in range(32):
            count = 4 if bc6h_reference.MODES[mode][2] else 1
            for _ in range(count):
                b = bytearray(rng6.integers(0, 256, 16, dtype=np.uint8))
                if mode < 2:
                    b[0] = (b[0] & ~3) | mode
                else:
                    b[0] = (b[0] & ~0x1F) | mode
                texels = bc6h_reference.decode(bytes(b), signed)
                flat += list(b)
                for i in range(16):
                    px = texels[i] + [0x3C00] if texels else [0, 0, 0, 0]
                    for h in px:
                        flat += [h & 255, h >> 8]
        text[name] = f'const {name}Blocks: [{len(flat)}] u8 = [\n{swag_array(flat)}\n]\n'

    for name, content in text.items():
        (out / f'blocks.{name.lower()}.txt').write_text(content)


if __name__ == '__main__':
    main()
