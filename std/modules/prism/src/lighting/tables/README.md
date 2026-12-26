# Lighting tables

`ltc.ggx.bin` is the table of Linearly Transformed Cosines (Heitz, Dupuy, Hill and Neubelt,
SIGGRAPH 2016) of the GGX lobe that `Prism.LtcTable` reads and Prism shades rect, disk, sphere
and tube lights with. It was fitted for this repository, from no third-party table, by:

```sh
python3 tools/std/prism/fit-ltc.py fit --output std/modules/prism/src/lighting/tables/ltc.ggx.bin --size 64 --samples 32
```

with Python 3.13.18, numpy 2.5.3 and scipy 1.18.1, in about seven minutes on one core.
The fit is deterministic: the same versions write the same bytes (SHA-256
`04ed4fd8ae9dfccbdb623ae69532d0fa9feadea479f2b51d848269cc74f7cff8`).

The layout, the lobe it fits (the GGX distribution with the height-correlated Smith visibility of
`../shaders/reflectance.swg`) and the error it minimizes are described at the top of the tool. The
file holds 64 by 64 entries of four little-endian 32-bit floats, roughness fastest: row `j` is
the view angle whose cosine is `1 - (j / 63)^2`, column `i` the perceptual roughness `i / 63`,
and each entry the inverse matrix divided by its middle element, as m00, m02, m20, m22.

`python3 tools/std/prism/fit-ltc.py check --table <file>` compares the table with a brute-force
integration of the lobe over a few rectangles; the functional test `ltc.swg` does the same from
Swag.
