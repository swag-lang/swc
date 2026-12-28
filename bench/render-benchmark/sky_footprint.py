"""Compare filtering sky radiance before testing visibility through an aperture.

Run with Python and NumPy. The experiment isolates the +Y cube face and uses
the same spherical Fibonacci directions for each policy. It models bilinear
sampling of box-filtered mips within that face. It does not time the renderer.
"""

import math

import numpy as np


SUN_RADIUS = math.radians(2)
APERTURE_RADIUS = math.tan(math.radians(4))
SUN_IRRADIANCE = math.pi * math.sin(SUN_RADIUS) ** 2
ROTATIONS = 8192


def cube_mips(size):
    # Integrate the disk on a grid finer than either face size, then build each
    # mip by averaging four texels as in a 2:1 linear blit.
    fine = 2048
    axis = (np.arange(fine) + 0.5) * (2 / fine) - 1
    image = axis[:, None] ** 2 + axis[None, :] ** 2 <= math.tan(SUN_RADIUS) ** 2
    step = fine // size
    image = image.reshape(size, step, size, step).mean(axis=(1, 3))
    levels = [image]
    while image.shape[0] > 1:
        half = image.shape[0] // 2
        image = image.reshape(half, 2, half, 2).mean(axis=(1, 3))
        levels.append(image)
    return levels


def rotated_rays(count, rotations):
    indices = np.arange(count) + 0.5
    phi = 2 * math.pi * (indices * 0.6180339887498949 % 1)
    z = 1 - 2 * indices / count
    radius = np.sqrt(1 - z * z)
    directions = np.column_stack((radius * np.cos(phi), radius * np.sin(phi), z))

    # A normalized Gaussian quaternion is uniform on the sphere of rotations.
    quaternions = np.random.default_rng(42).standard_normal((rotations, 4))
    quaternions /= np.linalg.norm(quaternions, axis=1, keepdims=True)
    vector = quaternions[:, None, :3]
    scalar = quaternions[:, None, 3:]
    first = 2 * np.cross(vector, directions)
    return directions + scalar * first + np.cross(vector, first)


def bilinear(image, uv):
    size = image.shape[0]
    xy = np.clip((uv * 0.5 + 0.5) * size - 0.5, 0, size - 1)
    x, y = xy.astype(np.intp).T
    fx, fy = xy.T - (x, y)
    right, bottom = np.minimum(x + 1, size - 1), np.minimum(y + 1, size - 1)
    top_value = image[y, x] * (1 - fx) + image[y, right] * fx
    bottom_value = image[bottom, x] * (1 - fx) + image[bottom, right] * fx
    return top_value * (1 - fy) + bottom_value * fy


def sample_mips(levels, uv, lod):
    lod = np.clip(lod, 0, len(levels) - 1)
    lower = lod.astype(np.intp)
    fraction = lod - lower
    values = np.zeros(len(uv))
    for level, image in enumerate(levels):
        weight = np.where(lower == level, 1 - fraction, np.where(lower + 1 == level, fraction, 0))
        active = weight > 0
        values[active] += weight[active] * bilinear(image, uv[active])
    return values


def aperture_estimates(levels, rays, center):
    # On +Y, the cube projection is (x/y, z/y). All rays through either
    # aperture land in the interior of this face.
    x, y, z = np.moveaxis(rays, -1, 0)
    visible = (y > 0) & ((x - center * y) ** 2 + z * z < (APERTURE_RADIUS * y) ** 2)
    major = y[visible]
    uv = np.column_stack((x[visible], z[visible])) / major[:, None]
    count = rays.shape[1]
    # The Jacobian of the cube face gives about 4 y^3 / size^2 steradians
    # per base texel. Each uniformly distributed ray represents 4 pi / count.
    solid_angle = 4 * math.pi / count
    texel_angle = 4 * major ** 3 / levels[0].shape[0] ** 2
    lod = 0.5 * np.log2(solid_angle / texel_angle)
    results = []
    for radiance in (bilinear(levels[0], uv), sample_mips(levels, uv, lod)):
        weighted = np.zeros(visible.shape)
        weighted[visible] = radiance * major
        results.append(weighted.mean(axis=1) * (4 * math.pi / SUN_IRRADIANCE))
    return results


def main():
    apertures = (("centered", 0, 1), ("offset", math.tan(math.radians(8)), 0))
    print("face,rays,aperture,policy,reference,mean,rms_error")
    for size in (64, 1024):
        levels = cube_mips(size)
        for count in (16, 32, 64, 128):
            rays = rotated_rays(count, ROTATIONS)
            for aperture, center, reference in apertures:
                estimates = aperture_estimates(levels, rays, center)
                for policy, values in zip(("base", "solid_angle"), estimates):
                    error = np.sqrt(np.mean((values - reference) ** 2))
                    print(f"{size},{count},{aperture},{policy},{reference},{values.mean():.6f},{error:.6f}")


if __name__ == "__main__":
    main()
