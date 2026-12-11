"""Images of the render benchmark: PNG and Netpbm files, coverage and the silhouette IoU.

Images are numpy float64 arrays in [0, 1], shaped (height, width, channels), holding display (sRGB-encoded)
values. Only numpy and the standard library are used.
"""

import struct
import zlib

import numpy as np


# --- Files --------------------------------------------------------------------------------------------------------


def read_netpbm(path):
    """Reads a binary PPM (P6), PGM (P5) or PAM (P7) file of 8- or 16-bit samples."""
    data = path.read_bytes()
    magic = data[:2]
    if magic == b"P7":
        header_end = data.index(b"ENDHDR\n") + len(b"ENDHDR\n")
        fields = {}
        for line in data[3:header_end].decode("ascii").splitlines():
            key, _, value = line.partition(" ")
            fields[key] = value.strip()
        width, height = int(fields["WIDTH"]), int(fields["HEIGHT"])
        channels, maximum = int(fields["DEPTH"]), int(fields["MAXVAL"])
        offset = header_end
    elif magic in (b"P5", b"P6"):
        words = []
        offset = 2
        while len(words) < 3:
            while data[offset:offset + 1].isspace():
                offset += 1
            if data[offset:offset + 1] == b"#":
                offset = data.index(b"\n", offset)
                continue
            start = offset
            while not data[offset:offset + 1].isspace():
                offset += 1
            words.append(int(data[start:offset]))
        offset += 1
        width, height, maximum = words
        channels = 3 if magic == b"P6" else 1
    else:
        raise ValueError(f"{path}: not a binary Netpbm image")
    dtype = np.dtype(">u2") if maximum > 255 else np.uint8
    count = width * height * channels
    samples = np.frombuffer(data, dtype=dtype, count=count, offset=offset)
    return samples.reshape(height, width, channels).astype(np.float64) / maximum


def write_png(path, image):
    """Writes an image of 1, 3 or 4 channels in [0, 1] as an 8-bit PNG."""
    pixels = np.clip(np.rint(np.asarray(image, dtype=np.float64) * 255), 0, 255).astype(np.uint8)
    if pixels.ndim == 2:
        pixels = pixels[:, :, None]
    height, width, channels = pixels.shape
    color_type = {1: 0, 3: 2, 4: 6}[channels]
    rows = np.concatenate([np.zeros((height, 1), np.uint8), pixels.reshape(height, width * channels)], axis=1)

    def chunk(kind, payload):
        return (struct.pack(">I", len(payload)) + kind + payload
                + struct.pack(">I", zlib.crc32(kind + payload) & 0xFFFFFFFF))

    header = struct.pack(">IIBBBBB", width, height, 8, color_type, 0, 0, 0)
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows.tobytes(), 6))
                     + chunk(b"IEND", b""))


def read_png(path):
    """Reads an 8-bit PNG whose rows are all unfiltered, as `write_png` writes them."""
    data = path.read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"{path}: not a PNG file")
    offset, header, compressed = 8, None, b""
    while offset < len(data):
        length, = struct.unpack_from(">I", data, offset)
        kind, payload = data[offset + 4:offset + 8], data[offset + 8:offset + 8 + length]
        if kind == b"IHDR":
            header = struct.unpack(">IIBBBBB", payload)
        elif kind == b"IDAT":
            compressed += payload
        offset += 12 + length
    width, height, depth, color_type, _, _, interlace = header
    channels = {0: 1, 2: 3, 6: 4}.get(color_type)
    if depth != 8 or channels is None or interlace:
        raise ValueError(f"{path}: only 8-bit unfiltered gray, RGB and RGBA images are read")
    rows = np.frombuffer(zlib.decompress(compressed), np.uint8).reshape(height, 1 + width * channels)
    if np.any(rows[:, 0]):
        raise ValueError(f"{path}: filtered rows are not read")
    return rows[:, 1:].reshape(height, width, channels).astype(np.float64) / 255


def coverage_from_mattes(over_black, over_white):
    """Recovers the premultiplied color and the coverage of a frame rendered over black and over white.

    The renderer writes the clear color unchanged where nothing covers it, so a pixel of coverage a and
    premultiplied color c reads c over black and c + (1 - a) over white.
    """
    alpha = np.clip(1 - (over_white - over_black).mean(axis=2), 0, 1)
    return np.clip(over_black, 0, 1), alpha


def composite(premultiplied, alpha, background):
    """Puts a premultiplied color of the given coverage over a background display color."""
    return premultiplied + (1 - alpha)[:, :, None] * np.asarray(background[:3], dtype=np.float64)


def downscale(image, factor):
    """Averages blocks of factor x factor pixels, dropping the incomplete border."""
    height, width = image.shape[0] // factor * factor, image.shape[1] // factor * factor
    blocks = image[:height, :width].reshape(height // factor, factor, width // factor, factor, -1)
    return blocks.mean(axis=(1, 3))


# --- Metrics ------------------------------------------------------------------------------------------------------


def iou(reference_alpha, test_alpha, threshold=0.5):
    """Intersection over union of the pixels covered at least `threshold` in each image. Two empty masks match."""
    a, b = reference_alpha >= threshold, test_alpha >= threshold
    union = np.count_nonzero(a | b)
    return 1.0 if union == 0 else np.count_nonzero(a & b) / union
