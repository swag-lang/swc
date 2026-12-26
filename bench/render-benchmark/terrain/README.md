# Terrain rendering fixtures

These two synthetic landscapes use the same path as a streamed Prism world. The alpine basin
has a glacial valley, sharp ridges and elevation-dependent snow. The canyon has incised channels,
terraces and strata colored by height and slope. The height fields are generated from the source
in this directory. The captures use a streamed tangent-space normal map for fine surface detail.

Each landscape covers 16,384 by 16,384 meters in four independently cooked regions, with 8-meter
finest samples. The regions share an absolute grid offset by 256 million meters along each horizontal
axis. The two camera positions lie on different sides of a region boundary. Each capture rebases the
render origin to its camera and advances the terrain until the visible cut and traced proxies settle.

| Landscape | Wide view | Closer view |
| --- | --- | --- |
| Alpine basin | [Overview](reference/alpine-overview.png) | [Valley view](reference/alpine-detail.png) |
| Incised plateau | [Overview](reference/canyon-overview.png) | [Canyon view](reference/canyon-detail.png) |

## Reproduce the captures

Build from the checkout root with the Release compiler. Give the fixture an external output directory.
It creates the region packs, normal map, shader cache and PNGs there. Both landscapes use
about 807 MiB of local storage. Use a fresh directory after changing the generator or cook settings.

```sh
output=$(mktemp -d)
compiler="$PWD/tools/compiler/swc/.output/release/swc"
"$compiler" build --directory "$PWD/bench/render-benchmark/terrain" \
  --module-file "$PWD/bench/render-benchmark/module.swg" --artifact-name terrainviews \
  -bc release --out-dir "$output/bin"
"$output/bin/terrainviews" "$output/renders" both 720
```

Use `alpine` or `canyon` in place of `both` to render one landscape. The last argument sets the
width of the 16:9 images. The captures were rendered on Linux using Prism's CPU device and Swag
shaders, with a procedural sky, cascaded sun shadows, three diffuse GI cascades and light distance haze.

The fixture checks the 160-tile cap, the limit of 16 new requests per update and the residency budgets
of 32 MiB for terrain vertex and index buffers and 4 MiB for streamed textures. It waits for the
resident geometry, normal map and traced proxies before taking each image. The log records the
visible cut, camera and shadow triangle counts, traced proxies and resident asset bytes.

The reference views settled with 152 requested tiles, 115 visible tiles, about 15.3 MiB of resident
mesh buffers and one streamed normal map per view. The camera drew between 59,904 and 89,856
triangles across the four views. Use hardware runs for GPU timings and throughput.
