# Sky mip filtering through a narrow opening

Run `python3 bench/render-benchmark/sky_footprint.py` from the repository root with NumPy installed.
The CSV gives the mean and RMS error across 8,192 fixed-seed rotations of the spherical Fibonacci
ray set. The comparison pairs the rays for each aperture, face size and ray count.

A Lambertian receiver faces a 2°-radius sun at the center of the +Y cube face. An opening with
a 4° radius centered on the sun admits its full irradiance. Moving the opening 8° off axis hides
the disk. The analytical reference is one for the centered opening and zero for the offset
opening after dividing by the full irradiance of the sun. The sun disk is integrated on a
2,048-texel face before building the 64- and 1,024-texel base levels. Sampling uses bilinear
texels and trilinear mips, with the angular policy choosing a mip from `4π / rayCount` divided by
the projected solid angle of a texel. Aperture visibility is evaluated at the ray center.

| Cube face | Rays | Mean at centered opening, base | Mean at centered opening, angular | Mean at offset opening, base | Mean at offset opening, angular |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 64 | 16 | 1.1870 | 0.0064 | 0.00025 | 0.00538 |
| 64 | 32 | 0.9592 | 0.0108 | 0.00037 | 0.01082 |
| 64 | 64 | 0.9596 | 0.0231 | 0.00029 | 0.01957 |
| 64 | 128 | 0.9530 | 0.0459 | 0.00024 | 0.03956 |
| 1,024 | 16 | 1.2270 | 0.0064 | 0 | 0.00538 |
| 1,024 | 32 | 0.9631 | 0.0108 | 0 | 0.01082 |
| 1,024 | 64 | 0.9325 | 0.0231 | 0 | 0.01957 |
| 1,024 | 128 | 0.9540 | 0.0459 | 0 | 0.03956 |

At 128 rays and 1,024 texels, angular filtering lowers the centered RMS error from 4.7734 to
0.9601 and retains 4.59% of the reference mean. It also brings 3.96% of the unobstructed sun
into the offset opening. At 64 texels the base mip already contributes a small amount through
the offset opening because of bilinear filtering. Estimating visibility only at the center of
the coarser footprint blurs incoming light across the edge of the opening.

Keep the base-level lookup for this path until a candidate accounts for visibility when it
samples the sun. This experiment isolates the angular estimator. Renderer frame cost, temporal
convergence and diffuse spherical harmonics outside probe coverage still need a scene comparison.
