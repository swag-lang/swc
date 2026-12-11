#global public

using Core, Core.Math

// A cube texture with the face size and the number of levels it was created with.
struct CubeMap
{
    public
    {
        texture: TextureHandle     // Cube texture.
        size:    u32               // Face size of the first level, in texels.
        levels:  u32               // Mip levels.
    }
}

// Settings an [[Prism.EnvironmentBaker]] shares between every environment it bakes.
struct EnvironmentBakerOptions
{
    public
    {
        brdfTableSize:    u32 = 256     // Side of the split-sum BRDF table, in texels.
        brdfTableSamples: u32 = 512     // GGX samples integrated per texel of the table.
    }
}

// Settings of one environment baked by [[Prism.EnvironmentBaker.bake]].
//
// The defaults are those of the Khronos glTF Sample Viewer: a 256-texel specular cube whose
// smallest level is 16 texels, 1024 GGX samples per texel.
struct EnvironmentOptions
{
    public
    {
        cubeSize:            u32                            // Face size of the radiance cube; zero picks the largest power of two up to a quarter of the image width, from 16 to 1024.
        specularSize:        u32 = 256                      // Face size of the first level of the specular cube, at most `cubeSize`.
        specularLowestSize:  u32 = 16                       // Face size of the last level of the specular cube, the roughest.
        specularSamples:     u32 = 1024                     // GGX samples per texel of the specular cube.
        irradianceSize:      u32 = 32                       // Largest face size of the radiance level projected for diffuse light.
        format:              TextureFormat = .Rgba16Float   // Format of the cubes, `Rgba16Float` or `Rgba32Float`.
    }
}

// Constants of the `Environment` uniform block of [[Prism.Environment.glslSource]], in std140 layout.
struct EnvironmentUniforms
{
    public
    {
        rotation: Matrix4x4     // Turns world directions into environment directions.
        params:   Vector4       // Intensity, number of levels of the specular cube, zero, zero.
    }
}

// Lighting from a distant environment, prefiltered for physically based image-based lighting.
//
// An environment holds three textures of one device, created by [[Prism.EnvironmentBaker.bake]]:
// - `radiance`, the unfiltered radiance cube with a full mip chain, to draw as a background;
// - `specular`, the radiance convolved with the GGX lobe, level `i` of `n` for the perceptual
//   roughness `i / (n - 1)`;
// - `irradiance`, nine spherical-harmonic coefficients of the light a Lambertian surface reflects,
//   one per texel of a row, in an RGBA32 float texture.
//
// Shaders read it through [[Prism.Environment.glslSource]], with the BRDF table of the baker bound
// beside it by [[Prism.EnvironmentBaker.bind]]. The environment borrows the device, which must
// outlive it, and releases its textures when dropped.
#[Swag.NoCopy]
struct Environment
{
    device: IDevice

    public
    {
        intensity: f32 = 1                       // Scale of every radiance read, linear.
        rotation:  Quaternion = {0, 0, 0, 1}     // Orientation of the environment in the world.
    }

    public readonly
    {
        radiance:   CubeMap           // Unfiltered radiance.
        specular:   CubeMap           // GGX-prefiltered radiance.
        irradiance: TextureHandle     // Spherical-harmonic coefficients of the diffuse light.
    }
}

impl Environment
{
    private const IblSource = #include("shaders/ibl.glsl")

    // Names of the samplers [[Prism.Environment.glslSource]] declares, in the unit order of [[Prism.EnvironmentBaker.bind]].
    const SamplerNames: [3] string = ["environmentSpecularMap", "environmentIrradianceMap", "environmentBrdfTable"]

    // Name of the uniform block [[Prism.Environment.glslSource]] declares, filled with [[Prism.EnvironmentUniforms]].
    const UniformBlockName = "Environment"

    // Returns the GLSL 3.30 functions that light a surface from an environment.
    //
    // The source declares the uniform block [[Prism.Environment.UniformBlockName]] and the
    // samplers [[Prism.Environment.SamplerNames]], and follows the formulas of the Khronos glTF
    // Sample Viewer:
    // - `iblDiffuseLight(n)` is the radiance a white Lambertian surface of normal `n` reflects;
    // - `iblSpecularLight(n, v, roughness)` is the prefiltered radiance reflected toward `v`;
    // - `iblGgxFresnel(n, v, roughness, f0, specularWeight)` is the split-sum reflectance with
    //   multiple-scattering energy compensation;
    // - `iblMetallicRoughness(n, v, baseColor, metallic, roughness, f0Dielectric, specularWeight)`
    //   composes them for the glTF metallic-roughness material, before occlusion.
    //
    // Insert it after the `#version` line of a fragment stage.
    func glslSource()->string => cast(string, IblSource)

    // Returns the constants of the `Environment` uniform block.
    mtd const uniforms()->EnvironmentUniforms
    {
        // The inverse of a rotation is its transpose.
        let toWorld = Matrix4x4.createTRS({}, .rotation, {1, 1, 1})
        return {toWorld.transposed(), {.intensity, cast(f32, .specular.levels), 0, 0}}
    }

    mtd opDrop()
    {
        .device.destroyTexture(.radiance.texture)
        .device.destroyTexture(.specular.texture)
        .device.destroyTexture(.irradiance)
    }
}

// Constants of the `Filter` block of the filter passes, in std140 layout.
private struct FilterUniforms
{
    config: [4] s32     // Cube face drawn, sample count, face size of the source, unused.
    params: Vector4     // Roughness, level bias, size of the level drawn, largest value written.
}

// Prefilters environments for image-based lighting on the GPU of a device.
//
// The baker compiles its filter passes once and integrates the split-sum BRDF table shared by
// every environment, [[Prism.EnvironmentBaker.brdfTable]]. [[Prism.EnvironmentBaker.bake]] turns
// an equirectangular radiance image into an [[Prism.Environment]]. The `record` methods put each
// step in a command list, so that a reflection or lighting probe that draws its own radiance cube
// prefilters it with the same passes, inside its frame. Every pass draws through the device
// contract and works on OpenGL 3.3, without compute shaders.
//
// The baker borrows the device, which must outlive it, and releases what it created when dropped.
#[Swag.NoCopy]
struct EnvironmentBaker
{
    device:             IDevice
    equirectPipeline:   PipelineHandle
    specularPipeline:   PipelineHandle
    irradiancePipeline: PipelineHandle
    equirectSampler:    SamplerHandle     // Wraps around the horizon, clamps at the poles.
    cubeSampler:        SamplerHandle     // Trilinear, clamped.
    tableSampler:       SamplerHandle     // Bilinear, clamped, one level.
    commands:           CommandList

    public readonly
    {
        brdfTable: TextureHandle     // Split-sum GGX scale in red and bias in green, by cosine along `s` and roughness along `t`.
    }
}

impl EnvironmentBaker
{
    private const VertexShader     = #include("shaders/fullscreen.vert")
    private const FilterSource     = #include("shaders/filter.glsl")
    private const EquirectShader   = #include("shaders/equirect.frag")
    private const SpecularShader   = #include("shaders/specular.frag")
    private const IrradianceShader = #include("shaders/irradiance.frag")
    private const BrdfShader       = #include("shaders/brdf.frag")

    // Largest finite value of a 16-bit float, the radiance a 16-bit cube clamps to.
    //
    // Public because the default of [[Prism.EnvironmentBaker.recordEquirect]] names it, and a
    // default argument is compiled where the method is called.
    const HalfMax = 65504.0

    // Creates a baker on `device`: compiles its passes, then integrates the BRDF table.
    func create(device: IDevice, options: EnvironmentBakerOptions = {})->EnvironmentBaker fail
    {
        if not options.brdfTableSize or not options.brdfTableSamples
        {
            fail Errors.BadParameterError{"the BRDF table needs a size and samples"}
        }

        var result = EnvironmentBaker{device: device}
        result.equirectPipeline   = try result.createPass(cast(string, EquirectShader), withIbl: false)
        result.specularPipeline   = try result.createPass(cast(string, SpecularShader), withIbl: false)
        result.irradiancePipeline = try result.createPass(cast(string, IrradianceShader), withIbl: true)
        let brdfPipeline = try result.createPass(cast(string, BrdfShader), withIbl: false)
        defer device.destroyPipeline(brdfPipeline)

        result.equirectSampler = try device.createSampler({addressV: .ClampToEdge, mipFilter: .None})
        result.cubeSampler     = try device.createSampler({addressU: .ClampToEdge, addressV: .ClampToEdge, addressW: .ClampToEdge})
        result.tableSampler    = try device.createSampler({addressU: .ClampToEdge, addressV: .ClampToEdge, addressW: .ClampToEdge, mipFilter: .None})

        let size = options.brdfTableSize
        result.brdfTable = try device.createTexture({width: size, height: size, format: .Rg16Float, mipmaps: false, renderable: true}, [])
        with result.commands
        {
            .clear()
            .beginTexturePass({result.brdfTable}, {})
            .setPipeline(brdfPipeline)
            .setUniforms(0, FilterUniforms{[0, cast(s32, options.brdfTableSamples), 0, 0], {0, 0, cast(f32, size), HalfMax}})
            .draw(3)
            .endPass()
        }

        try device.submit(ref result.commands)
        return result
    }

    mtd opDrop()
    {
        .device.destroyPipeline(.equirectPipeline)
        .device.destroyPipeline(.specularPipeline)
        .device.destroyPipeline(.irradiancePipeline)
        .device.destroySampler(.equirectSampler)
        .device.destroySampler(.cubeSampler)
        .device.destroySampler(.tableSampler)
        .device.destroyTexture(.brdfTable)
    }

    // Bakes the environment of an equirectangular radiance image.
    //
    // The image holds linear radiance, as [[Pixel.Image]] decodes Radiance `.hdr` and OpenEXR
    // files: its top row looks at the zenith, its center column toward +X and its left and right
    // edges toward -X, with +Z a quarter of the width right of the center. Radiance beyond the
    // range of `options.format` is clamped. Waits for nothing: the textures are ready for the
    // commands submitted after this call.
    mtd bake(image: Pixel.Image, options: EnvironmentOptions = {})->Environment fail
    {
        if image.width < 2 or image.height < 1
        {
            fail Errors.BadParameterError{"an environment image needs at least two columns"}
        }

        if options.format != .Rgba16Float and options.format != .Rgba32Float
        {
            fail Errors.BadParameterError{"environment cubes are Rgba16Float or Rgba32Float"}
        }

        // Rows go to the device first row first, as they go to the screen.
        var pixels = image.convertedTo(.RGBAF32)
        pixels.flip()
        let equirect = try .device.createTexture({width: cast(u32, image.width),
                                                  height: cast(u32, image.height),
                                                  format: .Rgba32Float,
                                                  mipmaps: false},
                                                 pixels.pixels.toSlice())
        defer .device.destroyTexture(equirect)

        var cubeSize = options.cubeSize
        if not cubeSize
        {
            cubeSize = 16
            while cubeSize < 1024 and cubeSize * 2 <= cast(u32, image.width) / 4
            {
                cubeSize *= 2
            }
        }

        var result = Environment{device: .device}
        result.radiance = try createCube(.device, cubeSize, 0, options.format)
        result.specular = try createSpecularCube(.device, Math.min(options.specularSize, cubeSize), options.specularLowestSize, options.format)
        result.irradiance = try createIrradiance(.device)

        let maxValue = options.format == .Rgba16Float ? HalfMax : Swag.F32.Max
        .commands.clear()
        .recordEquirect(ref .commands, equirect, result.radiance, maxValue)
        .recordSpecular(ref .commands, result.radiance, result.specular, options.specularSamples)
        .recordIrradiance(ref .commands, result.radiance, result.irradiance, options.irradianceSize)
        try .device.submit(ref .commands)
        return result
    }

    // Binds `environment` to following draws: its specular cube, its irradiance and the BRDF table
    // to texture units `firstUnit` to `firstUnit + 2`, and its uniforms to block `binding`.
    //
    // The pipeline lists [[Prism.Environment.SamplerNames]] at those units and
    // [[Prism.Environment.UniformBlockName]] at that binding.
    mtd bind(commands: *CommandList, environment: *const Environment, firstUnit, binding: u32)
    {
        commands.setTexture(firstUnit, environment.specular.texture, .cubeSampler)
        commands.setTexture(firstUnit + 1, environment.irradiance, .tableSampler)
        commands.setTexture(firstUnit + 2, .brdfTable, .tableSampler)
        commands.setUniforms(binding, environment.uniforms())
    }

    // Records the passes that draw the first level of `cube` from an equirectangular texture, then
    // build its other levels.
    //
    // `equirect` is laid out as [[Prism.EnvironmentBaker.bake]] reads its image, first row at the
    // zenith. Values above `maxValue` are clamped.
    mtd recordEquirect(commands: *CommandList, equirect: TextureHandle, cube: CubeMap, maxValue: f32 = HalfMax)
    {
        for face in 6
        {
            commands.beginTexturePass({cube.texture, 0, face}, {})
            commands.setPipeline(.equirectPipeline)
            commands.setTexture(0, equirect, .equirectSampler)
            commands.setUniforms(0, FilterUniforms{[cast(s32, face), 0, 0, 0], {0, 0, cast(f32, cube.size), maxValue}})
            commands.draw(3)
            commands.endPass()
        }

        if cube.levels > 1
        {
            commands.generateMipmaps(cube.texture)
        }
    }

    // Records the passes that prefilter every level of `destination` from the radiance `source`.
    //
    // `source` must hold its full mip chain: samples of a wide lobe read its small levels. Level
    // `i` of `n` of `destination` gets the perceptual roughness `i / (n - 1)`, its first level the
    // mirror reflection. Each texel takes `samples` GGX samples.
    mtd recordSpecular(commands: *CommandList, source, destination: CubeMap, samples: u32)
    {
        for level in destination.levels
        {
            let size      = Math.max(destination.size >> level, 1)
            let roughness = destination.levels > 1 ? cast(f32, level) / cast(f32, destination.levels - 1) : 0
            let lodBias   = Math.log2(cast(f32, source.size) / cast(f32, size))
            for face in 6
            {
                commands.beginTexturePass({destination.texture, level, face}, {})
                commands.setPipeline(.specularPipeline)
                commands.setTexture(0, source.texture, .cubeSampler)
                commands.setUniforms(0, FilterUniforms{[cast(s32, face), cast(s32, Math.max(samples, 1)), cast(s32, source.size), 0],
                                                       {roughness, Math.max(lodBias, 0), cast(f32, size), Swag.F32.Max}})
                commands.draw(3)
                commands.endPass()
            }
        }
    }

    // Records the pass that projects the radiance `source` on spherical harmonics into
    // `destination`, a renderable 9 by 1 RGBA32 float texture.
    //
    // The pass reads the largest level of `source` no larger than `sampleSize` texels a side, every
    // texel of it, weighted by its solid angle.
    mtd recordIrradiance(commands: *CommandList, source: CubeMap, destination: TextureHandle, sampleSize: u32)
    {
        var level = 0_u32
        while level + 1 < source.levels and (source.size >> level) > Math.max(sampleSize, 1)
        {
            level += 1
        }

        commands.beginTexturePass({destination}, {})
        commands.setPipeline(.irradiancePipeline)
        commands.setTexture(0, source.texture, .cubeSampler)
        commands.setUniforms(0, FilterUniforms{[0, 0, cast(s32, Math.max(source.size >> level, 1)), 0], {0, cast(f32, level), 9, Swag.F32.Max}})
        commands.draw(3)
        commands.endPass()
    }

    // Creates a renderable cube of `levels` levels for the radiance of a probe or an environment;
    // zero levels gives the full chain.
    func createCube(device: IDevice, size, levels: u32, format: TextureFormat)->CubeMap fail
    {
        let texture = try device.createTexture({width: size, height: size, format: format, dimension: .Cube, levels: levels, renderable: true}, [])
        var full    = 1_u32
        while (size >> full) != 0
        {
            full += 1
        }

        return {texture, size, levels ? Math.min(levels, full) : full}
    }

    // Creates a renderable cube for the prefiltered specular light, from `size` down to `lowestSize`.
    func createSpecularCube(device: IDevice, size, lowestSize: u32, format: TextureFormat)->CubeMap fail
    {
        var levels = 1_u32
        while (size >> levels) >= Math.max(lowestSize, 1)
        {
            levels += 1
        }

        return try createCube(device, size, levels, format)
    }

    // Creates the 9 by 1 texture that receives spherical-harmonic coefficients.
    func createIrradiance(device: IDevice)->TextureHandle fail
    {
        return try device.createTexture({width: 9, height: 1, format: .Rgba32Float, mipmaps: false, renderable: true}, [])
    }
}

private impl EnvironmentBaker
{
    // Compiles a filter pass drawn by one triangle over its target, reading unit zero.
    mtd createPass(fragment: string, withIbl: bool)->PipelineHandle fail
    {
        var source = String.from("#version 330 core\n")
        source += cast(string, FilterSource)
        if withIbl
        {
            source += Environment.glslSource()
        }

        source += fragment
        let blocks:   [1] string = ["Filter"]
        let samplers: [1] string = ["source"]
        return try .device.createPipeline({shaders: {cast(string, VertexShader), source},
                                           uniformBlocks: blocks,
                                           samplers: samplers,
                                           cullMode: .None,
                                           depthTest: false})
    }
}
