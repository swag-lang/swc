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
        entry:   Descriptor        // Texture table entry through which shaders sample the cube.
    }
}

// Settings an [[Prism.EnvironmentBaker]] shares between every environment it bakes.
struct EnvironmentBakerOptions
{
    public
    {
        brdfTableSize:    u32 = 256     // Side of the split-sum BRDF table, in texels.
        brdfTableSamples: u32 = 512     // GGX samples integrated per texel of the table.
        cache:            maybe *Cook.Cache = null     // Cook cache where the baker keeps what it computes, to read it back instead of computing it again; null keeps nothing. It must outlive the baker.
    }
}

// Settings of one environment baked by [[Prism.EnvironmentBaker.bake]].
//
// The sizes are those of the Khronos glTF Sample Viewer: a 256-texel specular cube whose smallest
// level is 16 texels. Its 1024 GGX samples on every level are replaced by 256 samples on the
// sharpest prefiltered level and twice as many on each rougher one, which read a finer level of
// the radiance mip chain: closer to the converged integral, for a third of the cost.
struct EnvironmentOptions
{
    public
    {
        cubeSize:           u32           // Face size of the radiance cube; zero picks the largest power of two up to a quarter of the image width, from 16 to 1024.
        specularSize:       u32 = 256     // Face size of the first level of the specular cube, at most `cubeSize`.
        specularLowestSize: u32 = 16      // Face size of the last level of the specular cube, the roughest.
        specularSamples:    u32 = 256     // GGX samples per texel of the sharpest prefiltered level of the specular cube; each rougher level, a quarter of the texels, takes twice as many.
        irradianceSize:     u32 = 32      // Largest face size of the radiance level projected for diffuse light.
        sheenSize:          u32 = 128     // Face size of the first level of the sheen cube, at most `cubeSize`; its last level is `specularLowestSize`.
        sheenSamples:       u32 = 64      // Charlie samples per texel of the sheen cube.
        format:             TextureFormat = .Rgba16Float     // Format of the cubes, `Rgba16Float` or `Rgba32Float`.
    }
}

// Orientation and intensity of an environment, as [[Prism.Environment.uniforms]] returns them.
struct EnvironmentUniforms
{
    public
    {
        rotation: Matrix4x4     // Turns world directions into environment directions.
        params:   Vector4       // Intensity, levels of the specular cube, levels of the sheen cube, zero.
    }
}

// What the code of [[Prism.Environment.glslSource]] reads of an environment, as
// [[Prism.EnvironmentBaker.record]] returns it: its constants, then the table entries of its maps.
//
// A shader declares its fields as `environmentRotation`, `environmentParams`,
// `environmentMaps` and `environmentSamplers`, from a buffer or from push constants. In a
// storage buffer, its layout is the same in std140 and std430.
struct EnvironmentRecord
{
    public
    {
        rotation: Matrix4x4     // Turns world directions into environment directions.
        params:   Vector4       // Intensity, levels of the specular cube, levels of the sheen cube, zero.
        maps:     [4] u32       // Texture table entries of the specular cube, the irradiance, the BRDF table and the sheen cube.
        samplers: [4] u32       // Sampler table entries of the cube sampler and of the table sampler, then zeros.
    }
}

// Lighting from a distant environment, prefiltered for physically based image-based lighting.
//
// An environment holds four textures of one device, created by [[Prism.EnvironmentBaker.bake]]:
// - `radiance`, the unfiltered radiance cube with a full mip chain, to draw as a background;
// - `specular`, the radiance convolved with the GGX lobe, level `i` of `n` for the perceptual
//   roughness `i / (n - 1)`;
// - `sheen`, the radiance convolved with the "Charlie" sheen lobe, level `i` of `n` for the sheen
//   roughness `i / (n - 1)`, for `KHR_materials_sheen`;
// - `irradiance`, nine spherical-harmonic coefficients of the light a Lambertian surface reflects,
//   one per texel of a row, in an RGBA32 float texture.
//
// [[Prism.EnvironmentBaker.record]] supplies the environment and BRDF table entries read by
// [[Prism.Environment.glslSource]]. The environment borrows the device, which must outlive it,
// and releases its textures when dropped.
#[Swag.NoCopy]
struct Environment
{
    contentKey: u64     // Stable across descriptor changes and independent of recycled texture slots.
    device:     maybe IDevice     // Null for an environment that holds nothing.

    public
    {
        intensity: f32        = 1     // Scale of every radiance read, linear.
        rotation:  Quaternion = {0, 0, 0, 1}     // Orientation of the environment in the world.
    }

    public readonly
    {
        radiance:        CubeMap           // Unfiltered radiance.
        specular:        CubeMap           // GGX-prefiltered radiance.
        sheen:           CubeMap           // Charlie-prefiltered radiance.
        irradiance:      TextureHandle     // Spherical-harmonic coefficients of the diffuse light.
        irradianceEntry: Descriptor        // Texture table entry of `irradiance`.
    }
}

impl Environment
{
    private const IblSource = #run shaderText(#include("shaders/ibl.glsl"))

    // Returns the GLSL 4.50 functions that light a surface from an environment.
    //
    // The source reads the fields of an [[Prism.EnvironmentRecord]], which the stage declares
    // before it as `environmentRotation`, `environmentParams`, `environmentMaps` and
    // `environmentSamplers`, and follows the formulas of the Khronos glTF
    // Sample Viewer:
    // - `iblDiffuseLight(n)` is the radiance a white Lambertian surface of normal `n` reflects;
    // - `iblSpecularLight(n, v, roughness)` is the prefiltered radiance reflected toward `v`;
    // - `iblSheenLight(n, v, sheenRoughness)` is the radiance a white sheen layer reflects, and
    //   `iblSheenAlbedo(nv, sheenRoughness)` the share of light that layer takes from the ones under it;
    // - `iblGgxFresnel(n, v, roughness, f0, specularWeight)` is the split-sum reflectance with
    //   multiple-scattering energy compensation;
    // - `iblMetallicRoughness(n, v, baseColor, metallic, roughness, f0Dielectric, specularWeight)`
    //   composes them for the glTF metallic-roughness material, before occlusion.
    //
    // Insert it after the `#version` line of a fragment stage and those declarations.
    func glslSource()->string => IblSource

    // Returns the orientation and the intensity of the environment.
    mtd const uniforms()->EnvironmentUniforms
    {
        // The inverse of a rotation is its transpose.
        let toWorld = Matrix4x4.createTRS({}, .rotation, {1, 1, 1})
        return {toWorld.transposed(), {.intensity, cast(f32, .specular.levels), cast(f32, .sheen.levels), 0}}
    }

    // Returns the equirectangular radiance of a neutral photographic studio, `width` by `width / 2`
    // texels, laid out as [[Prism.EnvironmentBaker.bake]] reads it.
    //
    // It is the environment a [[Prism.Renderer]] lights with when the caller gives none: a gray
    // cyclorama, brighter overhead than toward the horizon, over a darker floor, lit by three soft
    // boxes: a key light high on the +X+Z side, a weaker fill low on the opposite side, and a top
    // light. Every light is white and soft-edged, so the image has no hue to tint materials and no
    // radiance beyond a 16-bit float, and its average radiance is close to one, so that a white
    // diffuse surface reads near white under the default exposure. It is computed, not loaded, so
    // that the module ships no image and any backend gets the same light.
    func studioImage(width: s32 = 256)->Pixel.Image
    {
        // A soft box: its center direction, its angular half size and its radiance.
        struct SoftBox
        {
            direction: Vector3
            halfAngle: f32
            radiance:  f32
        }

        func toward(azimuthDegrees, elevationDegrees: f32)->Vector3
        {
            let azimuth   = Math.toRadians(azimuthDegrees)
            let elevation = Math.toRadians(elevationDegrees)
            return {Math.cos(elevation) * Math.cos(azimuth), Math.sin(elevation), Math.cos(elevation) * Math.sin(azimuth)}
        }

        let boxes: [3] SoftBox = [{toward(45, 35), 0.38, 9},
                                  {toward(-140, 15), 0.45, 2.5},
                                  {toward(0, 90), 0.5, 3}]

        let columns = Math.max(width, 4)
        let rows    = columns / 2
        var result  = Pixel.Image.create(columns, rows, .RGBF32)
        let texels  = cast([*] f32, result.pixels.storage())
        for row in rows
        {
            // The first row looks at the zenith; Pixel.Image stores the bottom row first.
            let theta = (cast(f32, row) + 0.5) / cast(f32, rows) * Math.ConstF32.Pi
            for column in columns
            {
                let phi = ((cast(f32, column) + 0.5) / cast(f32, columns) - 0.5) * Math.ConstF32.TwoPi
                let d   = Vector3{Math.sin(theta) * Math.cos(phi), Math.cos(theta), Math.sin(theta) * Math.sin(phi)}

                // Cyclorama and floor, joined by a soft horizon.
                let sky     = 0.55 + 0.25 * Math.max(d.y, 0)
                let horizon = Math.smoothstep(-0.08, 0.08, d.y)
                var value   = 0.18 + (sky - 0.18) * horizon
                for box in boxes
                {
                    let angle = Math.acos(Math.clamp(d.dot(box.direction), -1, 1))
                    value += box.radiance * (1 - Math.smoothstep(box.halfAngle * 0.7, box.halfAngle, angle))
                }

                let index = cast(u64, (rows - 1 - row) * columns + column) * 3
                texels[index]     = value
                texels[index + 1] = value
                texels[index + 2] = value
            }
        }

        return result
    }

    mtd opDrop()
    {
        let device = .device
        if not device
        {
            return
        }

        for cube in [.radiance, .specular, .sheen]
        {
            device.destroyDescriptor(cube.entry)
            device.destroyTexture(cube.texture)
        }

        device.destroyDescriptor(.irradianceEntry)
        device.destroyTexture(.irradiance)
    }
}

// Prefilters environments for image-based lighting on the GPU of a device.
//
// The baker compiles its filter passes once and integrates the split-sum BRDF table shared by
// every environment, [[Prism.EnvironmentBaker.brdfTable]]. [[Prism.EnvironmentBaker.bake]] turns
// an equirectangular radiance image into an [[Prism.Environment]]. The `record` methods put each
// step in a command list, so that a reflection or lighting probe that draws its own radiance cube
// prefilters it with the same passes, inside its frame. Baking projects the diffuse light in
// compute on Vulkan with storage textures. The recording methods also work without compute.
//
// With [[Prism.EnvironmentBakerOptions.cache]], the baker publishes the BRDF table and each
// environment it bakes to that cook cache, and reads them back instead of computing them
// again, in this process or a later one: a known environment then costs a file read and an
// upload. A file is used only when it was written for the same image, options, device and driver,
// and filter shaders, by the same version of the format; any other file, damaged or not, is
// computed again and replaced.
//
// The baker borrows the device, which must outlive it, and releases what it created when dropped.
#[Swag.NoCopy]
struct EnvironmentBaker
{
    device:              IDevice
    internal activity:   maybe *ViewActivityLog
    cache:               EnvironmentCache
    environmentSeed:     u64     // Hash of the device and the filter shaders, which every environment depends on.
    equirectPipeline:    PipelineHandle
    specularPipeline:    PipelineHandle
    irradiancePipeline:  PipelineHandle
    internal projection: PipelineHandle
    sheenPipeline:       PipelineHandle
    equirectSampler:     SamplerHandle     // Wraps around the horizon, clamps at the poles.
    cubeSampler:         SamplerHandle     // Trilinear, clamped.
    tableSampler:        SamplerHandle     // Bilinear, clamped, one level.
    equirectEntry:       Descriptor        // Sampler table entries of the samplers above.
    cubeEntry:           Descriptor
    tableEntry:          Descriptor
    brdfEntry:           Descriptor     // Texture table entry of `brdfTable`.
    commands:            CommandList

    public readonly
    {
        brdfTable: TextureHandle     // Split-sum GGX scale and bias of F0 in red and green, sheen albedo in alpha, by cosine along `s` and roughness along `t`.
    }
}

impl EnvironmentBaker
{
    private const VertexShader     = #run shaderText(#include("shaders/fullscreen.vert"))
    private const BrdfSource       = #run shaderText(#include("shaders/brdf.glsl"))
    private const SheenShader      = #run shaderText(#include("shaders/charlie.frag"))
    private const FilterSource     = #run shaderText(#include("shaders/filter.glsl"))
    private const EquirectShader   = #run shaderText(#include("shaders/equirect.frag"))
    private const SpecularShader   = #run shaderText(#include("shaders/specular.frag"))
    private const IrradianceShader = #run shaderText(#include("shaders/irradiance.frag"))
    private const BrdfShader       = #run shaderText(#include("shaders/brdf.frag"))

    // The same passes in Swag.
    private const SwagFilter     = #run swagFile("environmentfilter.swg", #include("shaders/environmentfilter.swg"))
    private const EquirectSwag   = #run filterSwag("projectPanorama")
    private const SpecularSwag   = #run filterSwag("filterSpecular")
    private const IrradianceSwag = #run filterSwag("projectIrradiance")
    private const ProjectionSwag = #run filterSwag("projectIrradianceCube")
    private const SheenSwag      = #run filterSwag("filterSheen")
    private const BrdfSwag       = #run filterSwag("integrateReflectance")

    private func filterSwag(entry: string)->string => kept(swagStage(entry, [SwagCommon, SwagBrdf, SwagReflectance, SwagIbl, SwagFilter]))

    // Largest finite value of a 16-bit float, the radiance a 16-bit cube clamps to.
    //
    // Public because the default of [[Prism.EnvironmentBaker.recordEquirect]] names it, and a
    // default argument is compiled where the method is called.
    const HalfMax = 65504.0

    // Starts building the pipelines of the passes of a baker on the shared task pool of `device`.
    internal func preparePipelines(device: *VulkanDevice)
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        const names: [5] string = ["equirect.frag", "specular.frag", "irradiance.frag", "charlie.frag", "brdf.frag"]
        let passes: [5] string = [EquirectShader, SpecularShader, IrradianceShader, SheenShader, BrdfShader]
        let swag:   [5] string = [EquirectSwag, SpecularSwag, IrradianceSwag, SheenSwag, BrdfSwag]
        for index in passes.count
        {
            let withIbl = index == 2
            let source  = passSource(passes[index], withIbl)
            device.preparePipeline(passDesc(source, swag[index], names[index]))
        }
    }

    // Returns the description of a filter pass of fragment stage `source`, `swag` in Swag.
    func passDesc(source, swag: string, name: string = "environment")->PipelineDesc
        where result from source or swag or name
    {
        return {shaders: {VertexShader, source, swagVertex: CoverScreenSwag, swagFragment: swag, name: name},
                cullMode: .None,
                depthTest: false,
                pushConstantBytes: cast(u32, #sizeof(Shading.FilterPush))}
    }

    // Creates a baker on `device`: compiles its passes, then integrates the BRDF table, or reads
    // it from the cache directory of `options`.
    func create(device: IDevice, options: EnvironmentBakerOptions = {})->EnvironmentBaker fail
        where result from device or options
    {
        if not options.brdfTableSize or not options.brdfTableSamples
        {
            fail Errors.BadParameterError{"the BRDF table needs a size and samples"}
        }

        // What is cached depends on the device and its driver, and on the shaders that computed it.
        let features = device.features()
        let identity = features.identity.count ? features.identity : features.name
        let filterSources: [12] string = [VertexShader, BrdfSource, FilterSource, Environment.glslSource(),
                                          EquirectShader, SpecularShader, IrradianceShader, SheenShader,
                                          EquirectSwag, SpecularSwag, IrradianceSwag, SheenSwag]
        let tableSources: [5] string = [VertexShader, BrdfSource, FilterSource, BrdfShader, BrdfSwag]

        var result = EnvironmentBaker{device: device}
        result.cache.cook      = options.cache
        result.environmentSeed = sourcesHash(identity, filterSources)

        result.equirectPipeline   = try result.createPass(EquirectShader, EquirectSwag, withIbl: false, name: "equirect.frag")
        result.specularPipeline   = try result.createPass(SpecularShader, SpecularSwag, withIbl: false, name: "specular.frag")
        result.irradiancePipeline = try result.createPass(IrradianceShader, IrradianceSwag, withIbl: true, name: "irradiance.frag")

        // Preserve the scalar summation order of CPU reference images.
        if device is VulkanDevice and features.compute and features.storageTextures
        {
            let projection = projectionSource()
            result.projection = try device.createComputePipeline(projectionDesc(projection))
        }

        result.sheenPipeline = try result.createPass(SheenShader, SheenSwag, withIbl: false, name: "charlie.frag")

        result.equirectSampler = try device.createSampler({addressV: .ClampToEdge, mipFilter: .None})
        result.cubeSampler     = try device.createSampler({addressU: .ClampToEdge, addressV: .ClampToEdge, addressW: .ClampToEdge})
        result.tableSampler    = try device.createSampler({addressU: .ClampToEdge, addressV: .ClampToEdge, addressW: .ClampToEdge, mipFilter: .None})
        result.equirectEntry   = try device.createSamplerDescriptor(result.equirectSampler)
        result.cubeEntry       = try device.createSamplerDescriptor(result.cubeSampler)
        result.tableEntry      = try device.createSamplerDescriptor(result.tableSampler)

        var table = Cook.KeyBuilder.create(EnvironmentCache.cookerFor(.BrdfTable))
        table.addNumber("size", options.brdfTableSize)
        table.addNumber("samples", options.brdfTableSamples)
        table.addNumber("sources", sourcesHash(identity, tableSources))
        let build = buildIdentity()
        table.add("build", build.toSlice())
        try result.createBrdfTable(options.brdfTableSize, options.brdfTableSamples, table.finish())
        result.brdfEntry = try device.createTextureDescriptor(result.brdfTable)
        return result
    }

    mtd opDrop()
    {
        .device.destroyPipeline(.equirectPipeline)
        .device.destroyPipeline(.specularPipeline)
        .device.destroyPipeline(.irradiancePipeline)
        if .projection.id
        {
            .device.destroyPipeline(.projection)
        }

        .device.destroyPipeline(.sheenPipeline)
        .device.destroyDescriptor(.equirectEntry)
        .device.destroyDescriptor(.cubeEntry)
        .device.destroyDescriptor(.tableEntry)
        .device.destroyDescriptor(.brdfEntry)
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
    // range of `options.format` is clamped. Without a cache directory, waits for nothing: the
    // textures are ready for the commands submitted after this call. With one, an environment
    // found there is read and uploaded instead of baked, and one that is not is baked, then read
    // back from the device, which waits for it, and written there.
    mtd bake(image: Pixel.Image, options: EnvironmentOptions = {})->Environment fail => try .bakeImage(image, options, .cache.enabled())
}

internal impl EnvironmentBaker
{
    // Transient skies use the same filters as panoramas, without a synchronous cache readback.
    mtd bakeImage(image: Pixel.Image, options: EnvironmentOptions, cache: bool)->Environment fail
    {
        if image.width < 2 or image.height < 1
        {
            fail Errors.BadParameterError{"an environment image needs at least two columns"}
        }

        if options.format != .Rgba16Float and options.format != .Rgba32Float
        {
            fail Errors.BadParameterError{"environment cubes are Rgba16Float or Rgba32Float"}
        }

        var cubeSize = options.cubeSize
        if not cubeSize
        {
            cubeSize = 16
            while cubeSize < 1024 and cubeSize * 2 <= cast(u32, image.width) / 4
            {
                cubeSize *= 2
            }
        }

        var key: Cook.Key
        if cache
        {
            key = .environmentKey(image, options)
            var cached = Environment{device: .device}
            if catch .readEnvironment(key, options, cubeSize, ref cached) orelse false
            {
                return cached
            }
        }

        reportViewActivity(.activity, .Environment)
        reportViewCook(.activity, .Environment, .Started)
        defer #fail reportViewCook(.activity, .Environment, .Failed)
        defer #nofail reportViewCook(.activity, .Environment, .Finished)

        // Rows go to the device first row first, as they go to the screen.
        var pixels = image.convertedTo(.RGBAF32)
        pixels.flip()
        let equirect = try .device.createTexture({width: cast(u32, image.width),
                                                  height: cast(u32, image.height),
                                                  format: .Rgba32Float,
                                                  mipmaps: false},
                                                 pixels.pixels.toSlice())
        defer .device.destroyTexture(equirect)
        let equirectEntry = try .device.createTextureDescriptor(equirect)
        defer .device.destroyDescriptor(equirectEntry)

        var result = Environment{device: .device}
        result.radiance        = try createCube(.device, cubeSize, 0, options.format, concurrentRead: true)
        result.specular        = try createSpecularCube(.device, Math.min(options.specularSize, cubeSize), options.specularLowestSize, options.format)
        result.sheen           = try createSpecularCube(.device, Math.min(options.sheenSize, cubeSize), options.specularLowestSize, options.format)
        result.irradiance      = try createIrradiance(.device)
        result.irradianceEntry = try .device.createTextureDescriptor(result.irradiance)

        let maxValue = options.format == .Rgba16Float ? HalfMax : Swag.F32.Max
        .commands.clear()
        .recordEquirect(ref .commands, equirectEntry, result.radiance, maxValue)
        .recordSpecular(ref .commands, result.radiance, result.specular, options.specularSamples)
        .recordSheen(ref .commands, result.radiance, result.sheen, options.sheenSamples)
        var output: Descriptor
        defer if output.index
        {
            .device.destroyDescriptor(output)
        }

        if .projection.id
        {
            output = try .device.createStorageTextureDescriptor(result.irradiance, 0)
        }

        .projectIrradiance(ref .commands, result.radiance, result.irradiance, options.irradianceSize, output)
        let lists: [1] *const CommandList = [ref .commands]
        discard try .device.submit(SubmitDesc{lists: lists})
        if cache
        {
            .writeEnvironment(key, result, options.format)
        }

        return result
    }
}

impl EnvironmentBaker
{
    // Returns what the code of [[Prism.Environment.glslSource]] reads of `environment`: its
    // orientation and intensity, then the table entries of its maps and of the samplers of this
    // baker, which outlive neither of them.
    mtd const record(environment: *const Environment)->EnvironmentRecord
    {
        let uniforms = environment.uniforms()
        return {uniforms.rotation, uniforms.params,
                [environment.specular.entry.index, environment.irradianceEntry.index, .brdfEntry.index, environment.sheen.entry.index],
                [.cubeEntry.index, .tableEntry.index, 0, 0]}
    }

    // Records the passes that draw the first level of `cube` from an equirectangular texture, read
    // through its texture table entry `equirect`, then build its other levels.
    //
    // The texture is laid out as [[Prism.EnvironmentBaker.bake]] reads its image, first row at the
    // zenith, and rests in the `ShaderRead` state. Values above `maxValue` are clamped. The commands
    // state their barriers: they take `cube` from `ShaderRead`, discarding its content, and leave it
    // there.
    mtd recordEquirect(commands: *CommandList, equirect: Descriptor, cube: CubeMap, maxValue: f32 = HalfMax)
        where ends commands.barrierData
        where ends commands.commands
    {
        drawInto(commands, cube.texture)
        for face in 6
        {
            commands.beginTexturePass({cube.texture, 0, face}, {})
            commands.setPipeline(.equirectPipeline)
            commands.setPushConstants(Shading.FilterPush{face: cast(s32, face), size: cast(f32, cube.size), largest: maxValue,
                                                         source: equirect.index, sampler: .equirectEntry.index})
            commands.draw(3)
            commands.endPass()
        }

        if cube.levels > 1
        {
            commands.barrier(Barrier.ofTexture(cube.texture, .ColorTarget, .CopyDest))
            commands.generateMipmaps(cube.texture)
        }

        rest(commands, cube.texture, cube.levels > 1 ? .CopyDest : .ColorTarget)
    }

    // Records the passes that prefilter every level of `destination` from the radiance `source`.
    //
    // `source` must hold its full mip chain: samples of a wide lobe read its small levels. Level
    // `i` of `n` of `destination` gets the perceptual roughness `i / (n - 1)`, its first level the
    // mirror reflection. Each texel of level one takes `samples` GGX samples, and each following
    // level twice as many as the one before: a level has a quarter of the texels of the previous
    // one, so every level costs half the one before and the whole cube less than twice level one,
    // while the rough levels, whose lobes are the widest, get the most samples.
    //
    // The commands state their barriers: they read `source` in `ShaderRead`, and take
    // `destination` from `ShaderRead`, discarding its content, and leave it there.
    mtd recordSpecular(commands: *CommandList, source, destination: CubeMap, samples: u32)
        where ends commands.barrierData
        where ends commands.commands
    {
        drawInto(commands, destination.texture)
        for level in destination.levels
        {
            let size      = Math.max(destination.size >> level, 1)
            let roughness = destination.levels > 1 ? cast(f32, level) / cast(f32, destination.levels - 1) : 0
            let lodBias   = Math.log2(cast(f32, source.size) / cast(f32, size))
            let count     = specularSampleCount(samples, level)
            for face in 6
            {
                commands.beginTexturePass({destination.texture, level, face}, {})
                commands.setPipeline(.specularPipeline)
                commands.setPushConstants(Shading.FilterPush{face: cast(s32, face), samples: cast(s32, count), sourceSize: cast(s32, source.size),
                                                             roughness: roughness, level: Math.max(lodBias, 0), size: cast(f32, size), largest: Swag.F32.Max,
                                                             source: source.entry.index, sampler: .cubeEntry.index})
                commands.draw(3)
                commands.endPass()
            }
        }

        rest(commands, destination.texture, .ColorTarget)
    }

    // Records the passes that prefilter every level of `destination` with the "Charlie" sheen lobe
    // from the radiance `source`, which must hold its full mip chain.
    //
    // Level `i` of `n` of `destination` gets the sheen roughness `i / (n - 1)`. Each texel takes
    // `samples` samples. The barriers are those of [[Prism.EnvironmentBaker.recordSpecular]].
    mtd recordSheen(commands: *CommandList, source, destination: CubeMap, samples: u32)
        where ends commands.barrierData
        where ends commands.commands
    {
        drawInto(commands, destination.texture)
        for level in destination.levels
        {
            let size      = Math.max(destination.size >> level, 1)
            let roughness = destination.levels > 1 ? cast(f32, level) / cast(f32, destination.levels - 1) : 0
            for face in 6
            {
                commands.beginTexturePass({destination.texture, level, face}, {})
                commands.setPipeline(.sheenPipeline)
                commands.setPushConstants(Shading.FilterPush{face: cast(s32, face), samples: cast(s32, Math.max(samples, 1)), sourceSize: cast(s32, source.size),
                                                             roughness: roughness, size: cast(f32, size), largest: Swag.F32.Max,
                                                             source: source.entry.index, sampler: .cubeEntry.index})
                commands.draw(3)
                commands.endPass()
            }
        }

        rest(commands, destination.texture, .ColorTarget)
    }

    // Records the pass that projects the radiance `source` on spherical harmonics into
    // `destination`, a renderable 9 by 1 RGBA32 float texture.
    //
    // The pass reads the largest level of `source` no larger than `sampleSize` texels a side, every
    // texel of it, weighted by its solid angle. The barriers are those of
    // [[Prism.EnvironmentBaker.recordSpecular]].
    mtd recordIrradiance(commands: *CommandList, source: CubeMap, destination: TextureHandle, sampleSize: u32)
        where ends commands.barrierData
        where ends commands.commands
    {
        .projectIrradiance(commands, source, destination, sampleSize, {})
    }

    private mtd projectIrradiance(commands: *CommandList, source: CubeMap, destination: TextureHandle, sampleSize: u32, output: Descriptor)
    {
        var level = 0_u32
        while level + 1 < source.levels and (source.size >> level) > Math.max(sampleSize, 1)
        {
            level += 1
        }

        let constants = Shading.FilterPush{sourceSize: cast(s32, Math.max(source.size >> level, 1)), output: output.index,
                                           level: cast(f32, level), size: 9, largest: Swag.F32.Max,
                                           source: source.entry.index, sampler: .cubeEntry.index}
        if output.index
        {
            var barrier = Barrier.ofTexture(destination, .ShaderRead, .ShaderWrite)
            barrier.discardContent = true
            commands.barrier(barrier)
            commands.setPipeline(.projection)
            commands.setPushConstants(constants)
            commands.dispatch(1)
            rest(commands, destination, .ShaderWrite)
            return
        }

        drawInto(commands, destination)
        commands.beginTexturePass({destination}, {})
        commands.setPipeline(.irradiancePipeline)
        commands.setPushConstants(constants)
        commands.draw(3)
        commands.endPass()
        rest(commands, destination, .ColorTarget)
    }

    // Returns the GGX samples [[Prism.EnvironmentBaker.recordSpecular]] takes per texel of `level`
    // when level one takes `samples`; the mirror level takes none.
    func specularSampleCount(samples, level: u32)->u32
    {
        if level == 0
        {
            return 0
        }

        // The doubling stops at 2^16 samples, past which a texel gains nothing measurable.
        let doubled = cast(u64, Math.max(samples, 1)) << Math.min(level - 1, 16)
        return cast(u32, Math.min(doubled, cast(u64, Math.max(samples, 1_u32 << 16))))
    }

    // Creates a renderable cube of `levels` levels for the radiance of a probe or an environment,
    // with its texture table entry; zero levels gives the full chain.
    func createCube(device: IDevice, size, levels: u32, format: TextureFormat, concurrentRead: bool = false)->CubeMap fail
    {
        let desc = TextureDesc{width: size, height: size, format: format, dimension: .Cube, levels: levels, renderable: true}
        var texture: TextureHandle
        if device is VulkanDevice as vk where concurrentRead
        {
            texture = try vk.createDeviceTexture(desc, [], concurrentRead: true)
        }
        else
        {
            texture = try device.createTexture(desc, [])
        }

        defer #fail device.destroyTexture(texture)
        var full = 1_u32
        while (size >> full) != 0
        {
            full += 1
        }

        return {texture, size, levels ? Math.min(levels, full) : full, try device.createTextureDescriptor(texture)}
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
        return try device.createTexture({width: 9, height: 1, format: .Rgba32Float, mipmaps: false, renderable: true, storage: device is VulkanDevice and device.features().compute and device.features().storageTextures}, [])
    }
}

// The cache of the baker (std.prism.019).
internal impl EnvironmentBaker
{
    // Bytes of the layout that starts the payload of an environment file: the format, then the
    // size and levels of the radiance, specular and sheen cubes, then zero.
    const LayoutBytes: u64 = 8 * #sizeof(u32)

    // Bytes of the harmonics in an environment file: nine RGBA32 float texels.
    const IrradianceBytes: u64 = 9 * 16

    // Returns the bytes of `values`.
    func bytesOf!{T}(values: [..] const T)->[..] const u8 => Swag.makeSlice(cast([*] const u8, values.buffer), values.count * #sizeof(T))

    // Returns a hash of the identity of a device and of shader sources.
    func sourcesHash(identity: string, sources: [..] const string)->u64
    {
        var result = Hash.xxHash64(identity)
        for source in sources
        {
            result = Hash.xxHash64(source, result)
        }

        return result
    }

    // Returns the key of the environment baked from `image` with `options` in the cache.
    mtd const environmentKey(image: Pixel.Image, options: EnvironmentOptions)->Cook.Key
    {
        let shape: [3] u32 = [cast(u32, image.width), cast(u32, image.height), cast(u32, image.pixelFormat)]
        var result         = Cook.KeyBuilder.create(EnvironmentCache.cookerFor(.Environment))
        result.add("pixels", image.pixels.toSlice())
        result.add("shape", bytesOf(shape))
        result.add("options", Swag.makeSlice(cast([*] const u8, ref options), #sizeof(EnvironmentOptions)))
        result.addNumber("device", .environmentSeed)
        let build = buildIdentity()
        result.add("build", build.toSlice())
        return result.finish()
    }

    // Returns the layout of the payload of the file of `environment`.
    func layoutOf(environment: *const Environment, format: TextureFormat)->[8] u32
    {
        with environment
        {
            return [cast(u32, format), .radiance.size, .radiance.levels, .specular.size, .specular.levels, .sheen.size, .sheen.levels, 0]
        }
    }

    // Returns the texel bytes of every level of `cube`, in `format`.
    func cubeBytes(cube: CubeMap, format: TextureFormat)->u64
    {
        var result = 0_u64
        for level in cube.levels
        {
            let size = cast(u64, Math.max(cube.size >> level, 1))
            result += 6 * size * size * format.bytesPerTexel()
        }

        return result
    }

    // Creates the BRDF table, read from the cache under `key` or integrated with `samples` per texel.
    mtd createBrdfTable(size, samples: u32, key: Cook.Key) fail
    {
        let desc   = TextureDesc{width: size, height: size, format: .Rgba16Float, mipmaps: false, renderable: true}
        let cached = .cache.read(.BrdfTable, key)
        if cached.count == cast(u64, size) * size * desc.format.bytesPerTexel()
        {
            .brdfTable = try .device.createTexture(desc, cached.toSlice())
            return
        }

        .brdfTable = try .device.createTexture(desc, [])
        let pipeline = try .createPass(BrdfShader, BrdfSwag, withIbl: false, name: "brdf.frag")
        defer .device.destroyPipeline(pipeline)
        .commands.clear()
        drawInto(ref .commands, .brdfTable)
        with .commands
        {
            .beginTexturePass({me.brdfTable}, {})
            .setPipeline(pipeline)
            .setPushConstants(Shading.FilterPush{samples: cast(s32, samples), size: cast(f32, size), largest: HalfMax})
            .draw(3)
            .endPass()
        }

        rest(ref .commands, .brdfTable, .ColorTarget)

        let lists: [1] *const CommandList = [ref .commands]
        discard try .device.submit(SubmitDesc{lists: lists})
        if .cache.enabled()
        {
            var payload: Array!{u8}
            catch .device.readTextureBytes({.brdfTable}, ref payload)
            {
                return
            }

            .cache.write(.BrdfTable, key, #move payload)
        }
    }

    // Fills `result` with the environment of `key` read from the cache, and returns whether the
    // cache held one with the cubes `options` give for `cubeSize`.
    mtd readEnvironment(key: Cook.Key, options: EnvironmentOptions, cubeSize: u32, result: *Environment)->bool fail
    {
        let payload = .cache.read(.Environment, key)
        if payload.isEmpty()
        {
            return false
        }

        result.radiance        = try createCube(.device, cubeSize, 0, options.format, concurrentRead: true)
        result.specular        = try createSpecularCube(.device, Math.min(options.specularSize, cubeSize), options.specularLowestSize, options.format)
        result.sheen           = try createSpecularCube(.device, Math.min(options.sheenSize, cubeSize), options.specularLowestSize, options.format)
        result.irradiance      = try createIrradiance(.device)
        result.irradianceEntry = try .device.createTextureDescriptor(result.irradiance)

        let cubes: [3] CubeMap = [result.radiance, result.specular, result.sheen]
        let layout = layoutOf(result, options.format)
        var bytes  = LayoutBytes + IrradianceBytes
        for cube in cubes
        {
            bytes += cubeBytes(cube, options.format)
        }

        if payload.count != bytes or Memory.compare(unwrap payload.buffer, layout.buffer, LayoutBytes) != 0
        {
            return false
        }

        let texels = payload.toSlice()
        var offset = LayoutBytes
        try .device.writeTexture({result.irradiance}, texels[offset until offset + IrradianceBytes])
        offset += IrradianceBytes
        for cube in cubes
        {
            for level in cube.levels
            {
                let size  = cast(u64, Math.max(cube.size >> level, 1))
                let count = size * size * options.format.bytesPerTexel()
                for face in 6
                {
                    try .device.writeTexture({cube.texture, level, face}, texels[offset until offset + count])
                    offset += count
                }
            }
        }

        return true
    }

    // Reads `environment`, whose cubes are in `format`, back from the device and writes it to the
    // cache under `key`; does nothing when the device cannot read it back.
    mtd writeEnvironment(key: Cook.Key, environment: *const Environment, format: TextureFormat)
        where ends .cache
    {
        let cubes:   [3] CubeMap = [environment.radiance, environment.specular, environment.sheen]
        var payload: Array!{u8}
        payload.reserve(LayoutBytes + IrradianceBytes + cubeBytes(cubes[0], format) + cubeBytes(cubes[1], format) + cubeBytes(cubes[2], format))
        appendValue(ref payload, layoutOf(environment, format))
        catch .device.readTextureBytes({environment.irradiance}, ref payload)
        {
            return
        }

        for cube in cubes
        {
            for level in cube.levels
            {
                for face in 6
                {
                    catch .device.readTextureBytes({cube.texture, level, face}, ref payload)
                    {
                        return
                    }
                }
            }
        }

        .cache.write(.Environment, key, #move payload)
    }
}

private impl EnvironmentBaker
{
    // Moves `texture` from the state textures rest in to the one the passes that draw every level
    // and face of it need, discarding its content.
    func drawInto(commands: *CommandList, texture: TextureHandle)
    {
        var barrier = Barrier.ofTexture(texture, .ShaderRead, .ColorTarget)
        barrier.discardContent = true
        commands.barrier(barrier)
    }

    // Returns `texture`, which the recorded passes left in `state`, to the state textures rest in,
    // so that later command lists, such as those of the render graph, sample it as they find it.
    func rest(commands: *CommandList, texture: TextureHandle, state: ResourceState)
    {
        commands.barrier(Barrier.ofTexture(texture, state, .ShaderRead))
    }

    // Returns the fragment stage of a filter pass: the BRDF and filter code, the environment
    // functions that need no environment with `withIbl`, then `fragment`.
    func passSource(fragment: string, withIbl: bool, project = false)->String
    {
        var result = String.from("#version 450\n")
        if project
        {
            result += "#define PRISM_PROJECT_CUBE\n"
        }

        result += BrdfSource
        result += FilterSource
        if withIbl
        {
            result += "#define PRISM_IBL_REFLECTANCE_ONLY\n"
            result += Environment.glslSource()
        }

        result += fragment
        return result
    }

    // Returns the source of the projection of a cube in compute.
    internal func projectionSource()->String => passSource(IrradianceShader, true, true)

    // Returns the description of the projection of a cube in compute, whose `text` [[projectionSource]] returned.
    internal func projectionDesc(text: string)->ComputePipelineDesc
    {
        return {shaders: {glslCompute: text, swagCompute: ProjectionSwag, name: "irradiance.comp"}, pushConstantBytes: cast(u32, #sizeof(Shading.FilterPush))}
    }

    // Compiles a filter pass drawn by one triangle over its target, reading unit zero.
    mtd createPass(fragment, swag: string, withIbl: bool, name: string = "environment")->PipelineHandle fail
    {
        let source = passSource(fragment, withIbl)
        return try .device.createPipeline(passDesc(source, swag, name))
    }
}
