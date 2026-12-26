#!/usr/bin/env python3
"""Fit the Linearly Transformed Cosine table of the GGX lobe that Prism shades area lights with.

A Linearly Transformed Cosine (Heitz, Dupuy, Hill and Neubelt, "Real-Time Polygonal-Light Shading
with Linearly Transformed Cosines", SIGGRAPH 2016) is the clamped cosine distribution
D_o(w) = max(w.z, 0) / pi transformed by a 3x3 matrix M: D(w) = D_o(w_o) |det M^-1| / |M^-1 w|^3
with w_o = M^-1 w / |M^-1 w|. Its integral over a polygon is the form factor of the polygon
transformed by M^-1, which has a closed form. This tool fits, for each view angle and roughness,
the M whose distribution best matches the normalized GGX lobe times the cosine:

    f(v, l) cos = D(h) Vis(l, v) (n.l) / norm

with the GGX distribution D and the height-correlated Smith visibility Vis of
`std/modules/prism/src/lighting/shaders/reflectance.swg`. The magnitude `norm` is not stored: the
split-sum table of `Prism.Environment` (red plus green) is the same integral, and its red and
green split it by the Schlick Fresnel weight.

The table has `--size` by `--size` entries. Column `i` is the perceptual roughness i / (size - 1)
(alpha is its square, at least `MIN_ALPHA`); row `j` is the view angle whose cosine is
1 - (j / (size - 1))^2, which spends more rows near grazing angles. Each entry is M^-1 divided by
its middle element, which keeps four numbers: rows 0 and 2 of columns 0 and 2, in the order
m00, m02, m20, m22. The output is little-endian 32-bit floats, entry after entry, roughness
fastest. `Prism.LtcTable` reads that file.

The model is M = R S, with R the rotation of the z axis onto the average direction of the lobe in
the plane of incidence and S = [[a, 0, b], [0, c, 0], [d, 0, 1]]: every matrix that keeps the
plane of incidence a plane of symmetry, up to scale. The fourth parameter `d`, which the original
paper's isotropic fit leaves at zero, divides the error of the fit by about ten at grazing angles
and keeps the integral over large rectangles within a few percent there. The parameters minimize
the L3 error of Heitz et al., estimated with stratified samples drawn from both distributions;
each fit starts from its neighbor, from rough to smooth and from normal to grazing incidence, by
Nelder-Mead. Everything is deterministic: the same numpy and scipy produce the same bytes.

    python3 tools/std/prism/fit-ltc.py fit --output FILE [--size 64] [--samples 32]
    python3 tools/std/prism/fit-ltc.py check --table FILE

`check` compares, for a few rectangles, the LTC form factor times the GGX magnitude with a
brute-force integration of the GGX lobe, and prints the relative errors.
"""

import argparse
import math
import struct
import sys

import numpy as np
from scipy.optimize import minimize

MIN_ALPHA = 1e-4


# GGX lobe ----------------------------------------------------------------------------------------

def ggx_distribution(nh, alpha):
    a2 = alpha * alpha
    f = nh * nh * (a2 - 1.0) + 1.0
    return a2 / (math.pi * f * f)


def ggx_visibility(nl, nv, alpha):
    a2 = alpha * alpha
    ggx_v = nl * np.sqrt(nv * nv * (1.0 - a2) + a2)
    ggx_l = nv * np.sqrt(nl * nl * (1.0 - a2) + a2)
    total = ggx_v + ggx_l
    return np.where(total > 0.0, 0.5 / np.maximum(total, 1e-30), 0.0)


def ggx_cosine(v, l, alpha):
    """GGX lobe times the cosine, f(v, l) (n.l), for unit rows `l` and the unit view `v`."""
    nl = l[:, 2]
    nv = v[2]
    h = l + v
    h /= np.linalg.norm(h, axis=1, keepdims=True)
    value = ggx_distribution(h[:, 2], alpha) * ggx_visibility(np.maximum(nl, 0.0), nv, alpha) * nl
    return np.where(nl > 0.0, value, 0.0)


def ggx_sample(v, alpha, u1, u2):
    """Directions reflected around GGX half vectors, with the density of the reflected direction."""
    phi = 2.0 * math.pi * u1
    cos2 = (1.0 - u2) / (1.0 + (alpha * alpha - 1.0) * u2)
    cos_t = np.sqrt(cos2)
    sin_t = np.sqrt(np.maximum(1.0 - cos2, 0.0))
    h = np.stack([sin_t * np.cos(phi), sin_t * np.sin(phi), cos_t], axis=1)
    vh = h @ v
    l = 2.0 * vh[:, None] * h - v
    pdf = ggx_distribution(cos_t, alpha) * cos_t / (4.0 * np.maximum(np.abs(vh), 1e-30))
    return l, pdf


# Linearly transformed cosines -------------------------------------------------------------------

def ltc_matrix(params, average):
    a, b, c, d = params
    x = np.array([average[2], 0.0, -average[0]])
    y = np.array([0.0, 1.0, 0.0])
    rotation = np.stack([x, y, average], axis=1)
    scale = np.array([[a, 0.0, b], [0.0, c, 0.0], [d, 0.0, 1.0]])
    return rotation @ scale


def ltc_density(inverse, determinant, l):
    lo = l @ inverse.T
    length = np.linalg.norm(lo, axis=1)
    cosine = np.maximum(lo[:, 2] / length, 0.0) / math.pi
    return cosine * determinant / length ** 3


def ltc_sample(matrix, u1, u2):
    r = np.sqrt(u1)
    phi = 2.0 * math.pi * u2
    lo = np.stack([r * np.cos(phi), r * np.sin(phi), np.sqrt(np.maximum(1.0 - u1, 0.0))], axis=1)
    l = lo @ matrix.T
    return l / np.linalg.norm(l, axis=1, keepdims=True)


class Lobe:
    """The normalized GGX lobe of one view and roughness, with fixed stratified samples."""

    def __init__(self, cos_theta, alpha, samples):
        sin_theta = math.sqrt(max(1.0 - cos_theta * cos_theta, 0.0))
        self.v = np.array([sin_theta, 0.0, cos_theta])
        self.alpha = alpha
        grid = (np.arange(samples) + 0.5) / samples
        self.u1, self.u2 = (g.ravel() for g in np.meshgrid(grid, grid, indexing='ij'))

        # Magnitude and average direction, by importance sampling with many more samples.
        fine = (np.arange(samples * 4) + 0.5) / (samples * 4)
        f1, f2 = (g.ravel() for g in np.meshgrid(fine, fine, indexing='ij'))
        l, pdf = ggx_sample(self.v, alpha, f1, f2)
        weight = np.where(pdf > 0.0, ggx_cosine(self.v, l, alpha) / np.maximum(pdf, 1e-30), 0.0)
        self.norm = weight.mean()
        average = (l * weight[:, None]).mean(axis=0)
        average[1] = 0.0
        self.average = average / np.linalg.norm(average)

        self.brdf_l, self.brdf_pdf = ggx_sample(self.v, alpha, self.u1, self.u2)
        self.brdf_pdf = ggx_cosine(self.v, self.brdf_l, alpha) / self.norm

    def target(self, l):
        return ggx_cosine(self.v, l, self.alpha) / self.norm

    def error(self, params):
        matrix = ltc_matrix(params, self.average)
        determinant = abs(np.linalg.det(matrix))
        if determinant < 1e-12 or params[0] <= 0.0 or params[2] <= 0.0:
            return 1e30
        inverse = np.linalg.inv(matrix)
        inverse_det = 1.0 / determinant

        # Samples of the LTC.
        l = ltc_sample(matrix, self.u1, self.u2)
        ltc = ltc_density(inverse, inverse_det, l)
        brdf = self.target(l)
        e1 = np.abs(brdf - ltc) ** 3 / np.maximum(ltc + brdf, 1e-30)

        # Samples of the lobe.
        ltc = ltc_density(inverse, inverse_det, self.brdf_l)
        brdf = self.brdf_pdf
        e2 = np.abs(brdf - ltc) ** 3 / np.maximum(ltc + brdf, 1e-30)
        return float(np.concatenate([e1, e2]).mean())


def fit_entry(cos_theta, alpha, samples, start):
    lobe = Lobe(cos_theta, alpha, samples)
    result = minimize(lobe.error, start, method='Nelder-Mead',
                      options={'xatol': 1e-6, 'fatol': 1e-9, 'maxiter': 4000})
    params = result.x
    inverse = np.linalg.inv(ltc_matrix(params, lobe.average))
    return params, inverse / inverse[1, 1]


def view_cosine(row, size):
    x = row / (size - 1)
    return max(1.0 - x * x, 1e-4) if row else 1.0


def roughness_alpha(column, size):
    roughness = column / (size - 1)
    return max(roughness * roughness, MIN_ALPHA)


def fit(size, samples):
    table = np.zeros((size, size, 4))
    previous_row0 = None
    for column in reversed(range(size)):
        alpha = roughness_alpha(column, size)
        start = previous_row0 if previous_row0 is not None else np.array([alpha, 0.0, alpha, 0.0])
        for row in range(size):
            params, inverse = fit_entry(view_cosine(row, size), alpha, samples, start)
            table[row, column] = [inverse[0, 0], inverse[0, 2], inverse[2, 0], inverse[2, 2]]
            if row == 0:
                previous_row0 = params
            start = params
        print(f'roughness {column / (size - 1):.3f} fitted', file=sys.stderr)
    return table


# Form factors and checks ------------------------------------------------------------------------

def edge_vector(a, b):
    """Integral of the edge from `a` to `b`, unit vectors, over 2 pi: theta times the unit normal."""
    c = np.cross(a, b)
    s = np.linalg.norm(c)
    theta = math.atan2(s, float(np.dot(a, b)))
    return c * (theta / s if s > 1e-9 else 1.0) / (2.0 * math.pi)


def polygon_form_factor(points):
    """Vector form factor of a polygon of points around the origin, unclipped."""
    unit = [p / np.linalg.norm(p) for p in points]
    total = np.zeros(3)
    for i in range(len(unit)):
        total += edge_vector(unit[i], unit[(i + 1) % len(unit)])
    return total


def sphere_form_factor(sin2_sigma, cos_omega):
    """Form factor of a spherical cap of half angle sigma at angle omega from the normal, clipped
    by the horizon (Snyder, "Area Light Sources for Real-Time Graphics", 1996)."""
    sin2_sigma = min(max(sin2_sigma, 0.0), 1.0)
    sin_sigma = math.sqrt(sin2_sigma)
    sigma = math.asin(sin_sigma)
    omega = math.acos(min(max(cos_omega, -1.0), 1.0))
    if omega >= math.pi / 2 + sigma:
        return 0.0
    if omega <= math.pi / 2 - sigma:
        return sin2_sigma * cos_omega
    sin2_omega = max(1.0 - cos_omega * cos_omega, 1e-12)
    cos2_sigma = 1.0 - sin2_sigma
    sin2_gamma = min(cos2_sigma / sin2_omega, 1.0)
    cos2_gamma = 1.0 - sin2_gamma
    sin_gamma = math.sqrt(sin2_gamma)
    cos_gamma = math.sqrt(cos2_gamma)
    gamma = math.asin(sin_gamma)
    g = (-2.0 * math.sqrt(sin2_omega * cos2_sigma) + sin_gamma) * cos_gamma + (math.pi / 2 - gamma)
    h = cos_omega * (cos_gamma * math.sqrt(max(sin2_sigma - cos2_gamma, 0.0))
                     + sin2_sigma * math.asin(min(cos_gamma / max(sin_sigma, 1e-12), 1.0)))
    if omega < math.pi / 2:
        return max(sin2_sigma * cos_omega + (g - h) / math.pi, 0.0)
    return max((g + h) / math.pi, 0.0)


def clipped_form_factor(vector):
    length = float(np.linalg.norm(vector))
    if length <= 0.0:
        return 0.0
    return sphere_form_factor(length, vector[2] / length)


def lookup(table, cos_theta, roughness):
    size = table.shape[0]
    x = math.sqrt(max(1.0 - cos_theta, 0.0)) * (size - 1)
    y = roughness * (size - 1)
    r0, c0 = min(int(x), size - 2), min(int(y), size - 2)
    fx, fy = x - r0, y - c0
    t = (table[r0, c0] * (1 - fx) * (1 - fy) + table[r0 + 1, c0] * fx * (1 - fy)
         + table[r0, c0 + 1] * (1 - fx) * fy + table[r0 + 1, c0 + 1] * fx * fy)
    return np.array([[t[0], 0.0, t[1]], [0.0, 1.0, 0.0], [t[2], 0.0, t[3]]])


def check(table, samples=512):
    cases = [
        # cos theta, roughness, rectangle center, half extents along X and Y (facing -Z)
        (0.9, 0.5, (0.0, 0.0, 2.0), (1.0, 1.0)),
        (0.7, 0.3, (-1.0, 0.0, 1.5), (0.5, 0.8)),
        (0.5, 0.8, (0.5, 1.0, 1.0), (0.6, 0.6)),
        (0.95, 0.15, (-0.4, 0.0, 1.2), (0.3, 0.3)),
    ]
    for cos_theta, roughness, center, extent in cases:
        alpha = max(roughness * roughness, MIN_ALPHA)
        lobe = Lobe(cos_theta, alpha, 64)
        c = np.array(center)
        corners = [c + np.array([sx * extent[0], sy * extent[1], 0.0])
                   for sx, sy in ((-1, -1), (1, -1), (1, 1), (-1, 1))]
        inverse = lookup(table, cos_theta, roughness)
        transformed = [inverse @ p for p in corners]
        ltc = clipped_form_factor(polygon_form_factor(transformed))
        ltc = abs(ltc) * lobe.norm

        # Brute force: the GGX lobe integrated over the rectangle, by the area measure.
        grid = (np.arange(samples) + 0.5) / samples * 2.0 - 1.0
        gx, gy = np.meshgrid(grid * extent[0], grid * extent[1], indexing='ij')
        points = np.stack([gx.ravel() + c[0], gy.ravel() + c[1], np.full(gx.size, c[2])], axis=1)
        distance = np.linalg.norm(points, axis=1)
        l = points / distance[:, None]
        jacobian = np.abs(l[:, 2]) / distance ** 2
        area = 4.0 * extent[0] * extent[1] / gx.size
        reference = float((ggx_cosine(lobe.v, l, alpha) * jacobian).sum() * area)
        error = abs(ltc - reference) / reference
        print(f'cos {cos_theta:.2f} roughness {roughness:.2f}: ltc {ltc:.5f} reference {reference:.5f} '
              f'error {error * 100:.2f}%')


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest='command', required=True)
    fit_parser = commands.add_parser('fit', help='fit the table and write it')
    fit_parser.add_argument('--output', required=True)
    fit_parser.add_argument('--size', type=int, default=64)
    fit_parser.add_argument('--samples', type=int, default=32, help='stratified samples per axis')
    check_parser = commands.add_parser('check', help='compare a table against brute force')
    check_parser.add_argument('--table', required=True)
    check_parser.add_argument('--size', type=int, default=64)
    args = parser.parse_args()

    if args.command == 'fit':
        table = fit(args.size, args.samples)
        with open(args.output, 'wb') as output:
            output.write(struct.pack(f'<{table.size}f', *table.astype(np.float32).ravel()))
        check(table)
        return

    with open(args.table, 'rb') as source:
        data = source.read()
    table = np.array(struct.unpack(f'<{len(data) // 4}f', data), dtype=np.float64)
    check(table.reshape(args.size, args.size, 4))


if __name__ == '__main__':
    main()
