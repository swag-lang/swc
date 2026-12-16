#!/usr/bin/env python3
"""Generates the known-answer block tables of image.compressed.*.swg.

    python3 makeblocks.py <output-directory>

Requires numpy, Pillow (BC1-BC5 and BC7 reference), texture2ddecoder (ETC2 reference) and
astc-encoder-py (ASTC reference, the Arm astcenc decoder). Random blocks are seeded, so the output
is reproducible. BC6H has no external exact oracle, so its tables come from bc6h_reference.py, a
transcription of the Direct3D 11 functional specification checked against Pillow.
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

    # ASTC 4x4: blocks of encoded test images (flat, noisy, smooth, edged, gray, correlated) at three
    # speeds, plus random blocks the reference accepts. Each case of `Astc` is the block and the 16 RGBA
    # texels the reference decodes as half-floats; each case of `AstcSrgb` is the block and the 16 RGB
    # bytes of its sRGB profile.
    import astc_encoder as astc
    swizzle = astc.ASTCSwizzle.from_str('RGBA')

    def astc_decode(data, profile, kind):
        context = astc.ASTCContext(astc.ASTCConfig(profile, 4, 4, 1, astc.ASTCQualityPreset.FASTEST))
        out = astc.ASTCImage(kind, 4, 4, 1)
        context.decompress(data, out, swizzle)
        return out.data

    rng7 = np.random.default_rng(7)

    def picture(kind, size=64):
        grid = np.mgrid[0:size, 0:size].astype(np.float64) / size
        noise = rng7.integers(0, 256, (size, size, 4)).astype(np.float64)
        if kind == 'noise':
            img = noise
        elif kind == 'opaque':
            img = noise.copy()
            img[..., 3] = 255
        elif kind == 'smooth':
            img = np.stack([grid[0] * 255, grid[1] * 255, (grid[0] + grid[1]) * 127, 255 - grid[0] * 255], -1)
            img = img + noise * 0.05
        elif kind == 'edges':
            img = np.zeros((size, size, 4))
            a, b, c = (rng7.integers(0, 256, 4) for _ in range(3))
            for y in range(size):
                for x in range(size):
                    k = ((x * 5 + y * 3) // 7 + (x // 9) * (y // 11)) % 3
                    img[y, x] = (a, b, c)[k]
            img = img + noise * 0.03
        elif kind == 'gray':
            g = rng7.integers(0, 256, (size, size, 1)).astype(np.float64)
            img = np.concatenate([g, g, g, noise[..., 3:]], -1)
        elif kind == 'correlated':
            g = noise[..., 0:1]
            img = np.concatenate([g, 255 - g, noise[..., 2:3] * 0.1 + g * 0.5, g * 0.8 + 20], -1)
        else:
            img = np.tile(rng7.integers(0, 256, 4).astype(np.float64), (size, size, 1))
            img[8:16, 8:24] = rng7.integers(0, 256, 4)
        return np.clip(img, 0, 255).astype(np.uint8)

    seen = set()
    astc_blocks = []
    for kind in ('noise', 'opaque', 'smooth', 'edges', 'gray', 'correlated', 'flat'):
        for preset in (astc.ASTCQualityPreset.FASTEST, astc.ASTCQualityPreset.MEDIUM, astc.ASTCQualityPreset.EXHAUSTIVE):
            image = picture(kind)
            context = astc.ASTCContext(astc.ASTCConfig(astc.ASTCProfile.LDR, 4, 4, 1, preset))
            data = context.compress(astc.ASTCImage(astc.ASTCType.U8, 64, 64, 1, image.tobytes()), swizzle)
            for start in range(0, len(data), 16)[::14 if kind != 'flat' else 4]:
                block = data[start:start + 16]
                if block not in seen:
                    seen.add(block)
                    astc_blocks.append(block)
    target = len(astc_blocks) + 120
    while len(astc_blocks) < target:
        block = random_blocks(1, 16)[0]
        decoded = np.frombuffer(astc_decode(block, astc.ASTCProfile.LDR, astc.ASTCType.F32), dtype=np.float32)
        if not np.isnan(decoded).any() and block not in seen:
            seen.add(block)
            astc_blocks.append(block)
    flat = []
    flat_srgb = []
    for block in astc_blocks:
        flat += list(block) + list(astc_decode(block, astc.ASTCProfile.LDR, astc.ASTCType.F16))
        pixels = np.frombuffer(astc_decode(block, astc.ASTCProfile.LDR_SRGB, astc.ASTCType.U8), dtype=np.uint8)
        flat_srgb += list(block) + list(pixels.reshape(16, 4)[:, :3].reshape(-1))
    text['Astc'] = f'const AstcBlocks: [{len(flat)}] u8 = [\n{swag_array(flat)}\n]\n'
    text['AstcSrgb'] = f'const AstcSrgbBlocks: [{len(flat_srgb)}] u8 = [\n{swag_array(flat_srgb)}\n]\n'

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
