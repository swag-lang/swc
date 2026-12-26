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
