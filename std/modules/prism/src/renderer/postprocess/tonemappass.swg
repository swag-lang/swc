#global internal

using Core, Core.Math

// Keeps the cube dimension and a 24-bit normalized intensity in one push word.
func packColorLut(size: u32, strength: f32)->u32
{
    let weight = cast(u32, Math.round(Math.clamp(strength, 0, 1) * 16777215))
    return (size << 24) | weight
}

// Keeps the tone curve and grain controls within the output pass's 128-byte push block.
func packToneAndGrain(mapper: ToneMapper, strength: f32 = 0, frame: u64 = 0)->u32
{
    let curve = cast(u8, mapper)
    if not Math.isFinite(strength) or strength <= 0
    {
        return curve
    }

    let amount = cast(u8, Math.round(Math.min(strength, 1) * 255))
    return Math.make32(cast(u16, frame & 0xFFFF), Math.make16(amount, curve))
}

// Packs the vignette coefficient, the corner displacement and the format of the display in one word.
func displayEffects(format: TextureFormat, vignetteStops: f32, chromaticAberration: f32 = 0)->u32
{
    var optics: u16
    switch format
    {
    case .Rgba8:     optics = 1
    case .Rgb10A2:   optics = 2
    case .Rgba8Srgb: optics = 3
    default:       optics = 0
    }

    if Math.isFinite(chromaticAberration) and chromaticAberration > 0
    {
        // The low two bits select the format. The rest of the low half holds displacement in 1/256 pixel steps.
        let pixels = Math.min(chromaticAberration, MaxChromaticAberration)
        optics |= cast(u16, Math.round(pixels * 256)) << 2
    }

    if not Math.isFinite(vignetteStops) or vignetteStops <= 0
    {
        return optics
    }

    // At the sensor corner, (1 + coefficient)^-2 must equal 2^-stops.
    let stops       = Math.min(vignetteStops, 4)
    let coefficient = Gpu.CpuTexel.floatToHalf(Math.exp2(stops * 0.5) - 1)
    return Math.make32(coefficient, optics)
}

// Turns the HDR scene color into the display target: tone mapping, sRGB encoding, and the
// background under the uncovered pixels.
//
// One triangle covers the target; the fragment shader reads the resolved scene color texel for
// texel. Post-processing that works on linear light, bloom and exposure metering
// ([[PostProcess]]), runs in passes declared between the forward pass and this one, which reads
// their results from the buffers its push constants name.
struct ToneMapPass
{
    pipeline:      PipelineHandle
    sceneColor:    GraphResource     // Resolved HDR scene color it reads: a target, or the anti-aliased texture.
    display:       GraphResource     // Target it draws into.
    bloom:         GraphResource     // Bloom chain it reads, when bloom is on.
    exposure:      GraphResource     // Metered exposure it reads, when metering is on.
    localExposure: GraphResource     // Edge-preserving local log luminance, when local tone mapping is on.
    sampler:       u32               // Sampler table entry the scene color is read with.
    background:    Vector4           // Display color shown where nothing was drawn.
    constants:     Shading.TonemapPush
}

impl ToneMapPass
{
    // Packs the grade even in views that use a fixed exposure.
    mtd setGrade(look: AutoExposure)
    {
        let gain  = look.colorGain
        let power = look.colorPower
        let film  = look.filmCurve
        .constants.grade[7] = packPair(film.z, look.localContrast.z)
        .constants.toneAndGrain &= ~Shading.TonemapGradeBit
        if gain == Vector3.One and power == Vector3.One and look.saturation == 1 and look.shadowRange <= 0 and film.x <= 0
        {
            return
        }

        let dark  = look.shadowGain
        let curve = look.shadowPower
        .constants.toneAndGrain |= Shading.TonemapGradeBit
        .constants.shadowRange   = look.shadowRange
        .constants.post.w        = cast #bit (f32, packPair(look.saturation, look.shadowSaturation))
        .constants.grade[0]      = packPair(gain.x, power.x)
        .constants.grade[1]      = packPair(gain.y, power.y)
        .constants.grade[2]      = packPair(gain.z, power.z)
        .constants.grade[3]      = packPair(dark.x, curve.x)
        .constants.grade[4]      = packPair(dark.y, curve.y)
        .constants.grade[5]      = packPair(dark.z, curve.z)
        .constants.grade[6]      = packPair(film.x, film.y)
    }
}

impl IRenderPass for ToneMapPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.beginPass(graph.target(.display), .background)
        commands.setPipeline(.pipeline)
        var constants = .constants
        constants.background = vectorOf(.background)
        if .bloom.isValid()
        {
            constants.bloom = graph.bufferDescriptor(.bloom).index
        }

        if .localExposure.isValid()
        {
            constants.local = graph.bufferDescriptor(.localExposure).index
        }

        let source = ColorSource.of(graph, .sceneColor, .sampler)
        constants.source  = source.texture
        constants.sampler = source.sampler
        commands.setPushConstants(constants)
        commands.draw(3)
        commands.endPass()
    }
}

// The table entries of the color image a full-screen pass reads, as its push constants carry them.
struct ColorSource
{
    texture: u32     // Texture table entry of the image.
    sampler: u32     // Sampler table entry it is read with.
}

impl ColorSource
{
    // Returns the entries of the color image of `color` read with sampler entry `sampler`: color
    // image zero of a target the graph created with descriptors, or a texture of the graph, such
    // as the anti-aliased scene color.
    func of(graph: *const RenderGraph, color: GraphResource, sampler: u32)->ColorSource
    {
        let texture = graph.textureDescriptor(color).index
        Swag.assert(texture != 0, "a full-screen pass reads a graph texture, or a target the graph creates with descriptors")
        return {texture, sampler}
    }
}
