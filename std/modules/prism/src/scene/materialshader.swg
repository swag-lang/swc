#global #[Swag.StrictSafety]
#global public

using Core

// A material evaluated by the built-in shader alone.
const NoMaterialShader = Swag.U32.Max

// Number of scalar parameters available to each custom material shader.
const MaterialShaderParameterCount = 8_u32

/*
A Swag shader supplied by an importer or an application and owned by a [[Prism.Scene]].

The source is compiled with Prism's raster passes and shares their content-addressed shader cache.
It defines `func shadeMaterial(input: *const MaterialShaderInput, surface: *MaterialShaderSurface)`
in the shader namespace supplied by Prism. Its inputs are `time` (animation seconds from the view), `worldPosition` (scene units),
`geometricNormal` (unit world vector), `cameraPosition` (world-space eye in scene units),
`texCoords` (four mesh UV sets), `vertexColor` (linear RGBA) and
`parameters` and `extraParameters` (the values of [[Prism.Material.materialShaderParameters]]
and [[Prism.Material.extraShaderParameters]]).
Materials can share the source with different parameters. Animation channels can drive each
parameter through [[Prism.AnimationPath.MaterialShaderParameter]].
`pixelDepth` is the distance to the eye along the view, in scene units.
`objectCenter` is the world center of the placement bounds. `instanceRandom` is the value
from [[Prism.Node.instanceRandom]], or zero without a supplied value.
`objectOrigin` is the world position of the draw's local origin. `objectAxisX`,
`objectAxisY` and `objectAxisZ` are the model transform's world columns, including scale.
`tangent` and `bitangent` complete the geometric normal frame in world space.
`faceSign` is one on the front and minus one on the back.
`objectNormal` is the unit geometric normal expressed in the draw's model space.
`worldPositionDx`, `worldPositionDy`, `texCoordDx` and `texCoordDy` supply the changes across a
pixel in screen X and Y. `shadingNormal` and its `Dx` and `Dy` fields describe the normal after
the material's texture normal map. Call `sampleMaterialTexture(input, map, uv, dx, dy)` with a
`SurfaceMap` binding from `ShaderColor0` through `ShaderColor3` or `ShaderData0` through `ShaderData6` and the UV
derivatives for that sample. The corresponding [[Prism.TextureSlot]] supplies the image and sampler. The
shader supplies the coordinates, so the slot's UV set and transform do not affect sampling.
Color samples decode sRGB into linear RGB. Data samples stay linear. An unbound slot reads white.
For further linear samples, append texture references to [[Prism.Material.shaderTextures]] and
call `sampleMaterialTextureAt(input, index, uv, dx, dy)` with a zero-based index. An absent
texture or an index outside the material's range reads white.

The function can read and replace `baseColor` (linear RGB), `metallic`, `roughness` and `occlusion`
(each in [0, 1]) on the surface, and `emission` (linear RGB radiance). The initial values come
from the material and its textures. `specularTint` and `scatterTint` multiply the specular reflectance and
diffuse transmission respectively. Both default to white. `opacity` replaces the one of a blended
material when it is not negative, its initial value, and one minus it replaces the transmission of a
transmissive one. A shader can also write a world-space `normal`, or set
`tangentNormal` to a nonzero signed normal in the surface tangent frame.

The source can also define `func displaceMaterial(input: *const MaterialShaderInput)->F32x3`.
It returns a world-space offset in scene units. Vertex samples use level zero of the resident
texture. The G-buffer evaluates the function again at the previous frame time for motion.
Use geometric inputs here since pixel derivatives and mapped normals are unavailable.

The hook runs in raster shading. An unlit surface uses the resulting `baseColor` as its display
input. Other passes can still use the material's
authored inputs. Source code is supplied by trusted code, such as a codec translating a source
graph's supported nodes. The shader source follows the Swag GPU subset.

```swag
var scene: Prism.Scene
let shader = scene.addMaterialShader("Painted surface", """
    func shadeMaterial(input: *const MaterialShaderInput, surface: *MaterialShaderSurface)
    {
        surface.baseColor *= input.parameters.x * input.vertexColor.x
    }
    """)
scene.materials.add({materialShader: shader, materialShaderParameters: {0.75, 0, 0, 0}})
```
*/
struct MaterialShader
{
    public name:   String     // Label supplied by the producer.
    public source: String     // Swag source defining the material function.
}

impl Scene
{
    // Owns a copy of the shader and returns its index in [[Prism.Scene.materialShaders]].
    //
    // Identical shader sources in the same scene share one index.
    mtd addMaterialShader(name, source: string)->u32
        where ends .materialShaders
    {
        for ref shader, index in .materialShaders where shader.source == source
        {
            return cast(u32, index)
        }

        let index = cast(u32, .materialShaders.count)
        .materialShaders.add({String.from(name), String.from(source)})
        return index
    }
}
