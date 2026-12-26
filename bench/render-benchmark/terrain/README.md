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
The sampler paints the palette from
elevation, slope and drainage. Displaced rocks and grass occupy cell-local placements around the
landing. The camera brings its near clip plane closer while keeping the same panoramic radius.
The capture checks the terrain cut, geometry and texture budgets, the drawable layer
textures, shadows, traced proxies and passage across the region boundary.

```sh
"$output/bin/terrainviews" "$output/flight-swag" flight 400 swag 30
"$output/bin/terrainviews" "$output/flight-glsl" flight 400 glsl 30
ffmpeg -framerate 24 -i "$output/flight-swag/frame-%d.png" \
  -vf "pad=ceil(iw/2)*2:ceil(ih/2)*2" -c:v libx264 -pix_fmt yuv420p "$output/flight-swag.mp4"
```

Use a separate output directory per shader language. The flight writes numbered PNGs at 24 steps
per simulated second and accepts 12 to 360 frames. The last six frames hold the final pose for
streaming and probe updates. It cooks the same geometry and uses the same camera track in both
shader languages. CPU rendering is appropriate for comparisons and regression checks.

The streamed cut targets a 1.5-pixel geometric error. Near the eye, the GPU generates up
to six patches with four times as many samples along each side. Each generated patch starts
on the original terrain and blends in up to 14 cm of relief. The camera and shadows share
the refined mesh. GI retains the streamed terrain proxies.

The 30-frame CPU reference reached 110 requested tiles, 110 traced proxies and five published
patches with raised relief. Peak residency was 22.0 MiB of geometry and 1.1 MiB of textures.
At the final pose the camera drew 408,900 triangles, up from 345,156 with the streamed cut
alone. Across the two 400 × 225 sequences, the mean absolute difference was 0.006 of 255 RGB
levels per channel. A difference above eight levels in at least one channel occurred in
0.007% of pixels.

Set `SWAG_PRISM_TERRAIN_VULKAN=1` to run the same flight on Vulkan. Use a separate output
directory for each backend and language. Set `SWAG_PRISM_VALIDATION=1` when the Khronos
validation layer is installed. Set `SWAG_PRISM_TERRAIN_TESSELLATION=0` for the
streamed-cut baseline on the same camera track. A 12-frame Vulkan run at 160 × 90 with
lavapipe and validation enabled completed in both languages. At the final pose, shadow draws
counted 1,597,860 triangles with refinement and 1,402,020 with the streamed cut alone. The mean
RGB difference between languages was 1.24 of 255 levels with refinement and 1.21 for the baseline.

| View | Swag | GLSL |
| --- | --- | --- |
| Panorama | [Frame 0](reference/flight-panorama-swag.png) | [Frame 0](reference/flight-panorama-glsl.png) |
| Descent | [Frame 14](reference/flight-descent-swag.png) | [Frame 14](reference/flight-descent-glsl.png) |
| Ground | [Frame 25](reference/flight-ground-swag.png) | [Frame 25](reference/flight-ground-glsl.png) |
