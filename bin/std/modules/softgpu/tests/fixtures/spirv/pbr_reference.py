#!/usr/bin/env python3
"""Float64 reference of pbr.frag: prints the expected colors of the four lanes of the PBR test."""
import numpy as np

PI = 3.14159265358979
base = np.array([0.8, 0.5, 0.3])
metallic, rough, exposure = 0.3, 0.4, 1.5
camera = np.array([0.0, 2.0, 5.0])
lights = [((2.0, 3.0, 1.0, 10.0), (1.0, 0.9, 0.8, 4.0)), ((-3.0, 1.0, 2.0, 8.0), (0.2, 0.4, 1.0, 3.0)),
          ((0.0, 6.0, -2.0, 4.0), (1.0, 1.0, 1.0, 2.0))]
pos = [(0.0, 0.0, 0.0), (1.0, 0.5, 0.0), (-1.0, 0.0, 1.0), (0.5, 1.0, -0.5)]
nrm = [(0.0, 1.0, 0.0), (0.3, 0.9, 0.3), (-0.5, 0.7, 0.5), (0.0, 0.6, 0.8)]


def normalize(v):
    return v / np.linalg.norm(v)


def shade(p, n):
    p, n = np.array(p), normalize(np.array(n))
    v = normalize(camera - p)
    a = max(rough, 0.045) ** 2
    f0 = 0.04 * (1 - metallic) + base * metallic
    diffuse = base * (1 - metallic)
    color = np.zeros(3)
    for (pr, ci) in lights:
        l = np.array(pr[:3]) - p
        dist = np.linalg.norm(l)
        l = l / dist
        att = min(max(1 - dist / pr[3], 0), 1) ** 2
        h = normalize(l + v)
        nol = min(max(n @ l, 0), 1)
        nov = max(n @ v, 1e-4)
        noh = min(max(n @ h, 0), 1)
        voh = min(max(v @ h, 0), 1)
        f = f0 + (1 - f0) * (1 - voh) ** 5
        d = a * a / (PI * (noh * noh * (a * a - 1) + 1) ** 2)
        k = a * 0.5
        vis = 0.25 / ((nov * (1 - k) + k) * (nol * (1 - k) + k))
        color += ((1 - f) * diffuse / PI + d * vis * f) * np.array(ci[:3]) * ci[3] * att * nol
    color *= exposure
    color = color / (1 + color)
    return color ** (1 / 2.2)


for p, n in zip(pos, nrm):
    print(", ".join("%.9f" % x for x in shade(p, n)))
