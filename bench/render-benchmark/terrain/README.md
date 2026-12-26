# Terrain rendering fixtures

These two deterministic landscapes use the streamed terrain path in Prism. The alpine basin has a
glacial valley, sharp ridges and elevation-dependent snow. The canyon has incised channels,
terraces and exposed strata. The generator layers relief at several spatial frequencies and filters
it by the grid spacing of each cascade.

The aerial views cover 16,384 by 16,384 meters across four independently cooked regions, with
8-meter finest samples. Both axes have an absolute grid offset of 256 million meters. The overview
and closer cameras lie on different sides of a region boundary. Each capture rebases the render origin
around its camera and waits for the streamed cut and traced proxies to settle.

The ground views use two 128-meter crops of those same height fields. At 1.6 meters above the ground,
the camera sees a 12.5-centimeter terrain grid and shared displaced stone meshes. The alpine
crop also contains grass. Instanced gravel is attached to the sampled triangles and streamed in 8-meter cells.
Three streamed material maps describe the mineral surface. Base color and tangent normals share
the height field that the parallax shader reads from the metallic-roughness map.

| Landscape | Wide view | Closer view | Ground view, Swag | Ground view, GLSL |
| --- | --- | --- | --- | --- |
| Alpine basin | [Overview](reference/alpine-overview.png) | [Valley](reference/alpine-detail.png) | [Swag](reference/alpine-ground.png) | [GLSL](reference/alpine-ground-glsl.png) |
| Incised plateau | [Overview](reference/canyon-overview.png) | [Canyon](reference/canyon-detail.png) | [Swag](reference/canyon-ground.png) | [GLSL](reference/canyon-ground-glsl.png) |

The ground captures agree to within 8 of 255 levels in every RGB channel for more than 99.9% of
pixels. The alpine pair has 289 pixels over that threshold, and the canyon pair has 59. Each
capture settled with 37 terrain tiles and traced proxies. The alpine and canyon crops contain
2,019 and 2,051 streamed placements respectively.

## Reproduce the captures

Build from the checkout root with the Release compiler. Give the fixture an external output directory.
The two aerial scenes and the ground crops use about 990 MiB of local storage for streamed data. Use a
fresh directory after changing the generator or cook settings.

```sh
output=$(mktemp -d)
compiler="$PWD/tools/compiler/swc/.output/release/swc"
"$compiler" build --directory "$PWD/bench/render-benchmark/terrain" \
  --module-file "$PWD/bench/render-benchmark/module.swg" --artifact-name terrainviews \
  -bc release --out-dir "$output/bin"
"$output/bin/terrainviews" "$output/swag" both 720 swag
"$output/bin/terrainviews" "$output/glsl" ground 720 glsl
```

Select `alpine` or `canyon` for all views of one landscape, `wide` for the four aerial views, or
`ground` for the two eye-height views. The third argument sets the width of the 16:9 images. The
fourth selects the shader language for both rendering and the stone displacement compute pass.
The references use the Linux CPU device, a procedural sky, cascaded sun shadows and three diffuse
GI cascades. The aerial views also use distance haze.

The fixture checks the 160-tile cap, the limit of 16 new requests per update and the residency budgets
of 32 MiB for terrain vertex and index buffers and 4 MiB for streamed textures. The ground views
further restrict the terrain cut to 40 tiles. Each capture checks that it drew geometry and shadows
and had traced proxies. The log records the visible cut, triangles, proxies and asset residency.

The [functional displacement fixture](../../../std/modules/prism/tests/cases/functional/displacement.swg)
compares native and shader-generated positions and normals on a shared-edge mesh, then compares
parallax with the effect enabled and disabled in forward and visibility-buffer rendering.

## Continuous flight with layered terrain

The `flight` scene follows one camera down a glacial valley from 259.55 meters above the ground
to 1.55 meters. The camera crosses the boundary of two independently cooked 1,024-meter terrain
regions in the same world. Both regions use one palette of meadow, gravel, bedrock and snow,
with separate color, normal and height-roughness textures and triplanar projection.
The sampler paints the palette from elevation, slope and drainage. Two broad albedo bands and a
smooth UV warp vary the surface between texture repeats. The cook preserves their phase across
region boundaries. Displaced rocks and grass use the cooked terrain triangles and painted
materials as scatter receivers. The camera brings its near clip plane closer while keeping the
same panoramic radius.
The capture checks the terrain cut, geometry and texture budgets, the drawable layer
textures, shadows, traced proxies and passage across the region boundary.

```sh
"$output/bin/terrainviews" "$output/flight-swag" flight 400 swag 30
"$output/bin/terrainviews" "$output/flight-glsl" flight 400 glsl 30
ffmpeg -framerate 24 -i "$output/flight-swag/frame-%d.png" \
  -vf "pad=ceil(iw/2)*2:ceil(ih/2)*2" -c:v libx264 -pix_fmt yuv420p "$output/flight-swag.mp4"
```

Use a separate output directory per shader language. The flight writes numbered PNGs at 24 steps
per simulated second and accepts 12 to 360 frames. It holds the final pose for up to twelve
frames for streaming and probe updates. It cooks the same geometry and uses the same camera
track in both shader languages. CPU rendering is appropriate for comparisons and regression checks.

The streamed cut targets a 1.5-pixel geometric error. The view ranks the near-eye lattice and
the projected errors of every mounted region before spending the tile budget. Near the eye, the
GPU generates up to six patches with four times as many samples along each side. Each generated
patch starts on the original terrain and blends in up to 14 cm of relief from the material
height maps. The camera and shadows share the refined mesh. GI retains the streamed terrain
proxies.

Scatter cells prefetch detail meshes and streamable, directional impostors from four local packs.
Both representations share the same cell-local placements. A coarse terrain cut can show the
impostors within its vertical error budget. Detail meshes wait for a closer cut. The shared
`WorldStreaming.advanceDetail` keeps the previous representation until its replacement is ready.
At a view change, the proxy requests the new direction before releasing the old one.

Set `SWAG_PRISM_TERRAIN_ROUNDTRIP=1` for the return to the panorama, preferably with 60 or more
frames. Use `SWAG_PRISM_TERRAIN_HEIGHT=pebbles`, `SWAG_PRISM_TERRAIN_MACRO=0`,
`SWAG_PRISM_TERRAIN_IMPOSTORS=0` or `SWAG_PRISM_TERRAIN_SHADOWS=0` to isolate the material height,
surface variation, scatter LOD or shadow contributions. Use the same baked impostor packs in
both language output directories for a shader comparison.

The 30-frame CPU compute runs at 400 × 225 used the same baked packs and camera track in
Swag and GLSL, with shadows and GI enabled. Both peaked at six refined patches, 25.37 MiB
of geometry and 1.31 MiB of textures. At step 25, both showed 3,327 detailed instances and
1,944 impostors, with 153 traced proxies and about 2.6 million shadow triangles. Across
the full sequence the mean absolute RGB difference was 0.010 of 255 levels per channel.
A difference above eight levels in at least one channel occurred in 0.009% of pixels.

A separate 42-frame Swag CPU round trip at 192 × 108 used `SWAG_PRISM_TERRAIN_SHADOWS=0`
to isolate the transition. It showed up to 3,333 detailed instances and 4,063 impostor
placements, then released both representations by step 33 on return to the panorama.
The counters track the two representations independently, including during handoff.

The reference images are from the paired CPU compute runs.

| View | Swag | GLSL |
| --- | --- | --- |
| Panorama | [Frame 0](reference/flight-panorama-swag.png) | [Frame 0](reference/flight-panorama-glsl.png) |
| Descent | [Frame 10](reference/flight-descent-swag.png) | [Frame 10](reference/flight-descent-glsl.png) |
| Ground | [Frame 25](reference/flight-ground-swag.png) | [Frame 25](reference/flight-ground-glsl.png) |

### Compare visibility rasterizers

The flight selects compute rasterization when supported. To reproduce an explicit comparison,
run these commands for each shader language in separate output directories:

```sh
for shader in swag glsl; do
  for mode in hardware compute; do
    SWAG_PRISM_TERRAIN_VULKAN=1 SWAG_PRISM_TERRAIN_RASTER="$mode" \
      "$output/bin/terrainviews" "$output/flight-$mode-$shader" flight 400 "$shader" 30
  done
done
```

The `hardware` and `compute` modes use the same camera, streamed cut, tessellation, sun
shadows, probe GI, and fog. Both shade the separate visibility buffer. Compute rasterizes
the small triangle groups and falls back to graphics rasterization for larger or clipped
triangles. Explicit modes require the requested device capabilities. Use `forward` to reproduce
the original forward path, or `SWAG_PRISM_TERRAIN_TESSELLATION=0` to test the original tile
geometry. Set `SWAG_PRISM_VALIDATION=1` when the Khronos validation layer is installed.

The compute run counts only the terrain material. `terrain_compute` counts triangles
rasterized on the compute path, `terrain_samples` includes overdraw, and `terrain_tail`
counts triangles sent to the indexed graphics fallback. The flight requires compute work
and covered samples at the landing.

The published microraster baseline in `c669781394` uses Vulkan with Mesa lavapipe and
Khronos validation. It predates the material-height and scatter handoff changes above.
Each mode renders 30 frames at 400 × 225 on the same camera track. The streaming requests
remain asynchronous, so frames at the same camera pose can receive different tile cuts.
The last six frames hold the camera at the landing for a more stable comparison.

Both compute runs ended with 22,140 terrain triangles and 37,852 covered samples in compute,
plus 3,551 terrain triangles sent to the graphics fallback. At the landing the scene had
110 requested terrain tiles, 110 traced proxies, and more than 1.6 million shadow triangles.
Peak residency was 24.2 MiB for geometry and 1.1 MiB for textures, with six refined patches.
The mean absolute RGB error between Swag and GLSL in compute was 0.56 of 255 levels over
the flight and 0.39 over the final six frames. Across those six frames, 0.049% of pixels
differed by more than eight levels in any channel.

Over the same six frames, the graphics-to-compute mean difference was 0.53 levels in GLSL
and 4.74 levels in Swag. The last graphics frame in Swag drew 478,788 camera triangles with
six refined patches. The other three runs drew 445,764 camera triangles with three patches.
The comparison therefore includes differences in the resident geometry as well as rasterization.
