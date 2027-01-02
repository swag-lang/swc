# Theme raster derivatives

The SVG files are the masters. Their adjacent PNG files contain the exact CPU-rasterized
pixels for frequently requested sizes, including the existing supersampling policy.
Both palettes tint the same masks. Less common sizes and resource overrides continue to
rasterize their SVG at runtime.

Regenerate after changing the SVG or rasterizer, from the repository root:

```text
swc run -f tools/std/gui/rasterize-theme.swgs --num-cores 6
python tools/tool.py std safe test gui --test-file theme.rasters.swg --test-file theme.resources.swg
python tools/tool.py std safe test gui -bc release --test-file theme.rasters.swg
```

The fourteen default TrueType faces are embedded as three lossless Zstandard streams, one per family, to reduce
executable size: the faces of a family repeat much of each other. `src/paint/theme.swg` holds their order and their sizes.
Regenerate them after changing a source font, from the repository root, with the `zstd` program installed:

```text
swc run -f tools/std/gui/compress-theme-fonts.swgs
```

`Resources.Bundle.load` decodes compressed embedded resources transparently, so resource names,
disk overrides, and the `TypeFace` input remain ordinary `.ttf` bytes.

This is an asset-maintenance operation, not a compilation step. Normal builds include the
checked-in PNG bytes directly. Keep the generated sizes and
[`theme.rasters.swg`](../../tests/cases/functional/theme/theme.rasters.swg) in sync, and measure
executable growth before expanding the set. Safe tests compare every
decoded byte against the current SVG renderer and preserve the GUI goldens. Release allows one
coverage quantization level for its different floating-point policy; neither test accepts
displaced or resized geometry.
