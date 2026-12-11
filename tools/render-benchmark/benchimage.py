"""Images and image metrics of the render benchmark: PNG and Netpbm files, coverage, PSNR, SSIM, FLIP and IoU.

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

PSNR_CAP = 99.0     # Reported for identical images, whose PSNR is infinite.


def psnr(reference, test):
    """Peak signal-to-noise ratio in dB over every channel, for values in [0, 1]."""
    mse = float(np.mean((reference - test) ** 2))
    return PSNR_CAP if mse <= 10 ** (-PSNR_CAP / 10) else min(PSNR_CAP, 10 * np.log10(1 / mse))


def luma(image):
    """BT.601 luma of display values, the channel SSIM is usually computed on."""
    return image[:, :, :3] @ np.array([0.299, 0.587, 0.114])


def _convolve_valid_separable(image, kernel):
    rows = np.lib.stride_tricks.sliding_window_view(image, len(kernel), axis=1) @ kernel
    return np.lib.stride_tricks.sliding_window_view(rows, len(kernel), axis=0) @ kernel


def ssim(reference, test):
    """Mean structural similarity of Wang et al. (2004) on luma: 11x11 Gaussian window of sigma 1.5,
    K1 = 0.01, K2 = 0.03, dynamic range 1, over the positions where the window fits the image."""
    x, y = luma(reference), luma(test)
    offsets = np.arange(11) - 5
    window = np.exp(-offsets ** 2 / (2 * 1.5 ** 2))
    window /= window.sum()
    c1, c2 = 0.01 ** 2, 0.03 ** 2
    mean_x, mean_y = _convolve_valid_separable(x, window), _convolve_valid_separable(y, window)
    var_x = _convolve_valid_separable(x * x, window) - mean_x ** 2
    var_y = _convolve_valid_separable(y * y, window) - mean_y ** 2
    covariance = _convolve_valid_separable(x * y, window) - mean_x * mean_y
    index = ((2 * mean_x * mean_y + c1) * (2 * covariance + c2)
             / ((mean_x ** 2 + mean_y ** 2 + c1) * (var_x + var_y + c2)))
    return float(index.mean())


def iou(reference_alpha, test_alpha, threshold=0.5):
    """Intersection over union of the pixels covered at least `threshold` in each image. Two empty masks match."""
    a, b = reference_alpha >= threshold, test_alpha >= threshold
    union = np.count_nonzero(a | b)
    return 1.0 if union == 0 else np.count_nonzero(a & b) / union


# NVIDIA FLIP for low dynamic range images: Andersson et al., "FLIP: A Difference Evaluator for Alternating
# Images", Proc. ACM Comput. Graph. Interact. Tech. 3(2), 2020, following the reference implementation.

FLIP_PIXELS_PER_DEGREE = 0.7 * 3840 / 0.7 * np.pi / 180    # 0.7 m wide 4K monitor seen from 0.7 m.

_LINEAR_TO_XYZ = np.array([[0.4124564, 0.3575761, 0.1804375],
                           [0.2126729, 0.7151522, 0.0721750],
                           [0.0193339, 0.1191920, 0.9503041]])
_XYZ_TO_LINEAR = np.linalg.inv(_LINEAR_TO_XYZ)
_WHITE = _LINEAR_TO_XYZ @ np.ones(3)                         # D65, the XYZ of linear (1, 1, 1).


def srgb_to_linear(values):
    return np.where(values <= 0.04045, values / 12.92, ((values + 0.055) / 1.055) ** 2.4)


def _linear_to_ycxcz(linear):
    xyz = linear @ _LINEAR_TO_XYZ.T / _WHITE
    return np.stack([116 * xyz[..., 1] - 16, 500 * (xyz[..., 0] - xyz[..., 1]), 200 * (xyz[..., 1] - xyz[..., 2])],
                    axis=-1)


def _ycxcz_to_linear(ycxcz):
    y = (ycxcz[..., 0] + 16) / 116
    xyz = np.stack([ycxcz[..., 1] / 500 + y, y, y - ycxcz[..., 2] / 200], axis=-1) * _WHITE
    return xyz @ _XYZ_TO_LINEAR.T


def _linear_to_hunt_lab(linear):
    xyz = linear @ _LINEAR_TO_XYZ.T / _WHITE
    delta = 6 / 29
    f = np.where(xyz > delta ** 3, np.cbrt(xyz), xyz / (3 * delta ** 2) + 4 / 29)
    lightness = 116 * f[..., 1] - 16
    a, b = 500 * (f[..., 0] - f[..., 1]), 200 * (f[..., 1] - f[..., 2])
    # The Hunt effect: chroma is less visible at low luminance.
    return np.stack([lightness, 0.01 * lightness * a, 0.01 * lightness * b], axis=-1)


def _hyab(first, second):
    difference = first - second
    return np.abs(difference[..., 0]) + np.hypot(difference[..., 1], difference[..., 2])


def _convolve_same(image, kernel):
    """2D convolution of a (height, width) image, padded by repeating its border, through the FFT."""
    radius_y, radius_x = kernel.shape[0] // 2, kernel.shape[1] // 2
    padded = np.pad(image, ((radius_y, radius_y), (radius_x, radius_x)), mode="edge")
    shape = (padded.shape[0] + kernel.shape[0] - 1, padded.shape[1] + kernel.shape[1] - 1)
    result = np.fft.irfft2(np.fft.rfft2(padded, shape) * np.fft.rfft2(kernel, shape), shape)
    return result[2 * radius_y:2 * radius_y + image.shape[0], 2 * radius_x:2 * radius_x + image.shape[1]]


def _csf_kernels(ppd):
    # Contrast sensitivity of the achromatic, red-green and blue-yellow channels, as sums of Gaussians.
    parameters = [(1.0, 0.0047, 0.0, 1e-5), (1.0, 0.0053, 0.0, 1e-5), (34.1, 0.04, 13.5, 0.025)]
    widest = max(max(b1, b2) for _, b1, _, b2 in parameters)
    radius = int(np.ceil(3 * np.sqrt(widest / (2 * np.pi ** 2)) * ppd))
    x, y = np.meshgrid(np.arange(-radius, radius + 1), np.arange(-radius, radius + 1))
    squared = (x / ppd) ** 2 + (y / ppd) ** 2
    kernels = []
    for a1, b1, a2, b2 in parameters:
        kernel = (a1 * np.sqrt(np.pi / b1) * np.exp(-np.pi ** 2 * squared / b1)
                  + a2 * np.sqrt(np.pi / b2) * np.exp(-np.pi ** 2 * squared / b2))
        kernels.append(kernel / kernel.sum())
    return kernels


def _feature_kernels(ppd):
    # First and second derivatives of a Gaussian of 0.082 degrees, positive and negative lobes each of weight one.
    deviation = 0.5 * 0.082 * ppd
    radius = int(np.ceil(3 * deviation))
    x, y = np.meshgrid(np.arange(-radius, radius + 1), np.arange(-radius, radius + 1))
    gaussian = np.exp(-(x ** 2 + y ** 2) / (2 * deviation ** 2))
    kernels = []
    for kernel in (-x * gaussian, (x ** 2 / deviation ** 2 - 1) * gaussian):
        negative, positive = -kernel[kernel < 0].sum(), kernel[kernel > 0].sum()
        kernels.append(np.where(kernel < 0, kernel / negative, kernel / positive))
    return kernels


def flip_kernels(ppd=FLIP_PIXELS_PER_DEGREE):
    """Returns the color filters and the edge and point detectors of FLIP for `ppd` pixels per degree."""
    return _csf_kernels(ppd), _feature_kernels(ppd)


def flip(reference, test, ppd=FLIP_PIXELS_PER_DEGREE):
    """LDR FLIP error map in [0, 1] between two sRGB images of three channels; its mean is the FLIP score."""
    qc, qf, pc, pt = 0.7, 0.5, 0.4, 0.95
    csf, (edge, point) = flip_kernels(ppd)

    def prefilter(image):
        ycxcz = _linear_to_ycxcz(srgb_to_linear(image[:, :, :3]))
        filtered = np.stack([_convolve_same(ycxcz[:, :, channel], csf[channel]) for channel in range(3)], axis=-1)
        return _linear_to_hunt_lab(np.clip(_ycxcz_to_linear(filtered), 0, 1)), (ycxcz[:, :, 0] + 16) / 116

    reference_lab, reference_y = prefilter(reference)
    test_lab, test_y = prefilter(test)

    # Color: HyAB distance of the Hunt-adjusted colors, compressed so that green against blue scores one.
    largest = _hyab(_linear_to_hunt_lab(np.array([0.0, 1.0, 0.0])), _linear_to_hunt_lab(np.array([0.0, 0.0, 1.0])))
    cmax = largest ** qc
    color = _hyab(reference_lab, test_lab) ** qc
    color = np.where(color < pc * cmax, pt / (pc * cmax) * color,
                     pt + (color - pc * cmax) / (cmax - pc * cmax) * (1 - pt))

    # Features: edges and points that appear in one image and not in the other.
    def magnitudes(luminance):
        return [np.hypot(_convolve_same(luminance, kernel), _convolve_same(luminance, kernel.T)) for kernel in (edge, point)]

    reference_edges, reference_points = magnitudes(reference_y)
    test_edges, test_points = magnitudes(test_y)
    feature = (np.maximum(np.abs(reference_edges - test_edges), np.abs(reference_points - test_points))
               / np.sqrt(2)) ** qf
    return np.clip(color, 0, 1) ** (1 - feature)


# The magma color map, which FLIP's tools draw error maps with, sampled at 17 evenly spaced points.
_MAGMA = np.array([
    [0.001462, 0.000466, 0.013866], [0.039608, 0.031090, 0.133515], [0.113094, 0.065492, 0.276784],
    [0.211718, 0.061992, 0.418647], [0.316654, 0.071690, 0.485380], [0.414709, 0.110431, 0.504662],
    [0.512831, 0.148179, 0.507648], [0.613617, 0.181811, 0.498536], [0.716387, 0.214982, 0.475290],
    [0.816914, 0.255895, 0.436461], [0.904281, 0.319610, 0.388137], [0.960949, 0.418323, 0.359630],
    [0.986700, 0.535582, 0.382210], [0.996096, 0.653659, 0.446213], [0.996898, 0.769591, 0.534892],
    [0.992440, 0.884330, 0.640099], [0.987053, 0.991438, 0.749504]])


def heat_map(errors):
    """Colors an error map in [0, 1] with the magma color map."""
    position = np.clip(errors, 0, 1) * (len(_MAGMA) - 1)
    lower = np.minimum(position.astype(int), len(_MAGMA) - 2)
    weight = (position - lower)[..., None]
    return _MAGMA[lower] * (1 - weight) + _MAGMA[lower + 1] * weight


# --- High dynamic range -------------------------------------------------------------------------------------------
#
# The global-illumination fixtures compare linear radiance, already multiplied by the camera exposure, as well as
# the display images. Linear images are float64 arrays (height, width, 3).

BRACKET_CEILING = 250 / 255     # Encoded value above which a bracket is treated as clipped.


def write_pfm(path, image):
    """Writes a linear RGB image as a little-endian Portable Float Map, rows from the bottom as PFM stores them."""
    pixels = np.ascontiguousarray(np.asarray(image, dtype="<f4")[::-1, :, :3])
    height, width = pixels.shape[:2]
    path.write_bytes(f"PF\n{width} {height}\n-1.0\n".encode("ascii") + pixels.tobytes())


def read_pfm(path):
    """Reads an RGB Portable Float Map as an array (height, width, 3), top row first."""
    data = path.read_bytes()
    words, offset = [], 0
    while len(words) < 4:
        while data[offset:offset + 1].isspace():
            offset += 1
        start = offset
        while not data[offset:offset + 1].isspace():
            offset += 1
        words.append(data[start:offset].decode("ascii"))
    offset += 1
    if words[0] != "PF":
        raise ValueError(f"{path}: not an RGB Portable Float Map")
    width, height, scale = int(words[1]), int(words[2]), float(words[3])
    dtype = "<f4" if scale < 0 else ">f4"
    pixels = np.frombuffer(data, dtype, width * height * 3, offset).reshape(height, width, 3)
    return pixels[::-1].astype(np.float64)


def linear_to_srgb(values):
    """Encodes linear values in [0, 1] with the sRGB transfer function of IEC 61966-2-1, as Prism's output pass."""
    values = np.clip(values, 0, 1)
    return np.where(values < 0.0031308, values * 12.92, 1.055 * np.power(values, 1 / 2.4) - 0.055)


def pbr_neutral(color):
    """Khronos PBR Neutral tone mapper, as Prism's `toneMapPbrNeutral`, on linear exposed radiance."""
    color = np.maximum(np.asarray(color, dtype=np.float64), 0)
    start_compression, desaturation = 0.8 - 0.04, 0.15
    x = color.min(axis=-1, keepdims=True)
    offset = np.where(x < 0.08, x - 6.25 * x * x, 0.04)
    color = color - offset
    peak = color.max(axis=-1, keepdims=True)
    d = 1 - start_compression
    new_peak = 1 - d * d / (peak + d - start_compression)
    compressed = color * (new_peak / np.maximum(peak, 1e-30))
    g = 1 - 1 / (desaturation * (peak - new_peak) + 1)
    compressed = compressed * (1 - g) + new_peak * g
    return np.where(peak < start_compression, color, compressed)


def tone_map(radiance):
    """Display values of linear exposed radiance: PBR Neutral, then the sRGB encoding, as Prism shows a frame."""
    return linear_to_srgb(pbr_neutral(radiance))


def merge_brackets(images, stops):
    """Rebuilds linear radiance from display images rendered without a tone curve at exposures `2 ** stops`.

    Each channel of each pixel takes the brightest bracket that does not clip it, decoded from sRGB and divided by
    its exposure, provided it agrees with the darker brackets: a brighter bracket can overflow the renderer's
    half-float scene color, which shows as a black or wrong value rather than as a clipped one. Where every bracket
    clips, the darkest one gives a lower bound.
    """
    order = np.argsort(stops)
    result = srgb_to_linear(images[order[0]][:, :, :3]) / 2.0 ** stops[order[0]]
    darker = stops[order[0]]
    for index in order[1:]:
        encoded = images[index][:, :, :3]
        value = srgb_to_linear(encoded) / 2.0 ** stops[index]
        # One 8-bit step of the darkest encoding, at the exposure of the darker bracket.
        step = 1 / (255 * 12.92) / 2.0 ** darker
        agrees = np.abs(value - result) <= 0.25 * result + 2 * step
        result = np.where((encoded <= BRACKET_CEILING) & agrees, value, result)
        darker = stops[index]
    return result


def luminance(radiance):
    """BT.709 relative luminance of linear RGB."""
    return np.asarray(radiance)[:, :, :3] @ np.array([0.2126, 0.7152, 0.0722])


def relative_error(reference, test, scale=None):
    """Mean absolute luminance error over the mean reference luminance: 0 is identical, 1 is off by the whole
    signal on average. It weighs every pixel by its light, so dark regions count for what they show. `scale`, a
    linear image, replaces the reference as the denominator, for a component that can be dark in the whole view."""
    expected, observed = luminance(reference), luminance(test)
    mean = float(luminance(reference if scale is None else scale).mean())
    return float(np.abs(observed - expected).mean()) / mean if mean > 0 else float(np.abs(observed).mean())


def energy_ratio(reference, test):
    """Ratio of the mean luminance of `test` to that of `reference`: above 1 is too bright, below 1 too dark."""
    mean = float(luminance(reference).mean())
    return float(luminance(test).mean()) / mean if mean > 0 else float("inf")


def log_rmse(reference, test, floor=1e-4):
    """Root mean square difference of the base-2 logarithm of luminance, in stops, above a floor of `floor`."""
    expected = np.log2(np.maximum(luminance(reference), floor))
    observed = np.log2(np.maximum(luminance(test), floor))
    return float(np.sqrt(np.mean((observed - expected) ** 2)))
