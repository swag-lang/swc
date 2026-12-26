# Add surface relief

Use geometric displacement when the silhouette, shadows or ray hits must follow the relief. Use
parallax occlusion mapping when the relief is smaller than the geometry and its apparent depth
matters to the camera. Normal maps still describe the slopes that are smaller than a texel or a
triangle. For loose objects such as stones that rise above the soil, use shared stone meshes.

## Displace a static mesh

Call [[Prism.Primitive.displaced]] during asset preparation. Supply normalized, linear, row-major
heights, with the first row at V=0. [[Prism.DisplacementOptions]] selects the UV set, amount in
local units, neutral height and subdivision count. Keep the samples continuous across UV seams
where the edges should join. A shared mesh edge subdivides once, even when both of its faces need
the new vertex.

```swag
let heights: [4] f32 = [0.2, 0.4, 0.6, 0.8]
let detail = try primitive.displaced(heights, 2, 2, {meters: 0.12, subdivisions: 2}, device)
```

Without a device, the equivalent interpolation runs on the CPU. With a device, Prism dispatches
the selected GLSL or Swag compute shader and reads back the new positions before rebuilding the
normals and tangents. Use the resulting static mesh in a scene or cook it into the normal
streaming formats. Terrain can use [[Prism.TerrainCookOptions.displacement]] instead to filter
a height contribution by the spacing of each cascade.

## Set parallax on a material

Store linear height in the red channel of the metallic-roughness map. Black is the bottom and
white is the top. Keep roughness in green and metalness in blue. Set
[[Prism.Material.parallaxDepthUv]] to the depth of the relief measured in UV0 units. Start with a
small value such as `0.01`. Use UV0 for the height and for the maps that should move with it.
The material must be opaque, with its normal and tangent frame defined. Use a separate occlusion
map if the red channel would otherwise hold occlusion.

The shading and G-buffer passes follow the view ray through the height map and interpolate its
first crossing, including when shading from visibility IDs. The GLSL and Swag implementations
sample the height at the original pixel footprint during the search. Use baked geometry for
relief that must also change shadow silhouettes, depth, or ray intersections.
