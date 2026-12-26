# Skin, hair and fur

Use [[Prism.Material.subsurface]] for a solid dielectric such as skin, marble or wax. Set a
scattering factor and red, green and blue lengths in world units. The diffuse response spreads
further around curved features as the lengths increase. The base color provides the scattering
albedo by default. Choose a separate albedo with `color` and `useBaseColor` when the material has
a distinct scattering layer.

```swag
var skin = Prism.Material{baseColor: {0.64, 0.32, 0.20, 1}, metallic: 0, roughness: 0.42}
skin.subsurface = {factor: 0.75, radius: {0.004, 0.0015, 0.0007}}
```

This approximation spreads the direct diffuse response using the local change in the surface
normal. It keeps specular highlights sharp and uses the existing forward pass. Cast shadows
and the indirect lighting buffers retain their surface-local response. USD OpenPBR materials
can provide a solid layer with uniform `subsurface_weight`, `subsurface_radius`,
`subsurface_radius_scale` and `subsurface_color`. The loader converts the lengths from stage
units. A thin-walled OpenPBR material continues to use diffuse transmission.

Enable [[Prism.Material.fiber]] for hair cards and curve meshes. Point the mesh tangents from
root to tip. Use the linear base color for transmittance through one crossing of a fiber.
Roughness controls highlight widths and cuticle tilt shifts the highlights along the strand.

```swag
var fur = Prism.Material{baseColor: {0.55, 0.30, 0.14, 1}, metallic: 0, roughness: 0.48}
fur.fiber.enabled = true
```

For USD, put `custom float prism:fiberCuticleTilt = 2` on the bound `Material` to enable
the model with a two-degree tilt. Prism supplies root-to-tip tangents for the bound curves
and updates the directions when their shapes animate. For cards, author UVs with U along
the strands so generated tangents follow the same direction. A mesh with no tangent
falls back to the material's regular shading.

Analytic lights use reflected, transmitted and internally reflected fiber lobes. The environment
uses an anisotropic approximation and unresolved scattering has a broad lobe. The base alpha and
`alphaMode` still control coverage and shadow casting.

## Corneal refraction

Use a curved transmissive front surface over the iris and pupil. For the screen
projection, set `volume.refractionPlane` and place the iris at local Z = 0 in the
cornea's mesh. The cornea's front is on the positive Z side. `volume.thickness`
is the maximum ray length in mesh units. The ray stops at the plane if it
reaches it within that distance. This uses the opaque scene already captured by
the transmission pass and inherits that pass's screen visibility limits.

Author `custom bool prism:refractionPlane = true` on an OpenPBR USD material,
alongside `prism:thickness`. The USD exporter preserves both attributes.

To light the iris through the cornea, set `iris` on its opaque matte material
and on the pupil if it uses the same optical cap. The iris and cornea meshes
share the same local optical axis, +Z. Set `metallic` and `specular.factor`
to zero on the iris. Use the same `ior` for the iris's incoming refraction
and for the transmissive front surface. Reflected light is evaluated on the
front surface. The iris estimates incoming Snell refraction and aperture
visibility for each light, and limits diffuse environment light to the
aperture and transmission cone. `iris.caustic` controls the strength of the
bounded concentration term. Zero keeps the bent lighting alone.

The corresponding USD material attributes are floats. The three lengths
are in the mesh's local units. The writer preserves these values.

| USD attribute | Meaning |
| --- | --- |
| `prism:irisCorneaRadius` | Curvature radius. Zero uses ordinary material lighting. |
| `prism:irisCorneaCenterZ` | Axial position of the center of the spherical cap. |
| `prism:irisApertureRadius` | Radius of the cap at the limbus. |
| `prism:irisCaustic` | Strength of the concentration term, default zero. |

The cornea still samples screen color at the refracted exit. The iris uses a
spherical cap and retains the scene's existing shadow visibility query.
