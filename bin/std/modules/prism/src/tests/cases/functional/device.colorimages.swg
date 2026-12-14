#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Push constants of a pipeline that samples one texture through one sampler.
struct SampleConstants
{
    texture: u32
    sampler: u32
}

// A depth prepass of several outputs draws scene color, normals and motion vectors into one
// target. Each color image has its descriptor, and the depth image is read in `DepthRead` through
// its own descriptor once the pass is over.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let gbuffer         = expect gpu.createTarget({width: 8, height: 8, format: .Rgba16Float, colorCount: 3,
                                                   extraFormats: [.Rgb10A2, .Rg16Float, .Rgba8], sampled: true, sampledDepth: true})
    let desc = expect gpu.targetDesc(gbuffer)
    Swag.require(desc.colorFormat(0) == .Rgba16Float and
                 desc.colorFormat(1) == .Rgb10A2 and
                 desc.colorFormat(2) == .Rg16Float)

    let color   = expect gpu.createTargetDescriptor(gbuffer)
    let normals = expect gpu.createTargetColorDescriptor(gbuffer, 1)
    let motion  = expect gpu.createTargetColorDescriptor(gbuffer, 2)
    let depth   = expect gpu.createTargetDepthDescriptor(gbuffer)
    Swag.require(color.index == 1 and normals.index == 2 and motion.index == 3 and depth.index == 4)

    let prepass = expect gpu.createPipeline({shaders: {glslVertex: "vertex", glslFragment: "fragment"},
                                             attachments: {color: .Rgba16Float, colorCount: 3, extraColors: [.Rgb10A2, .Rg16Float, .Rgba8], samples: 1}})
    Swag.require(device.pipeline(prepass.id).attachments.colorCount == 3)

    let sampler   = expect gpu.createSampler({})
    let filter    = expect gpu.createSamplerDescriptor(sampler)
    let occlusion = expect gpu.createComputePipeline({shaders: {glslCompute: "compute"}, pushConstantBytes: 8})
    let slots: [1] RecordedSlot = [{kind: .Texture, offset: 0, samplerOffset: 4}]
    device.declareSlots(occlusion, slots)

    var commands: CommandList
    commands.declareExplicit()
    commands.beginPass(gbuffer, {0, 0, 0, 0})
    commands.setPipeline(prepass)
    commands.draw(3)
    commands.endPass()
    commands.barrier(Barrier.ofTarget(gbuffer, .Depth, .DepthWrite, .DepthRead))
    commands.setPipeline(occlusion)
    commands.setPushConstants(SampleConstants{depth.index, filter.index})
    commands.dispatch(1)
    commands.barrier(Barrier.ofTarget(gbuffer, .Depth, .DepthRead, .DepthWrite))
    discard expect submitList(gpu, ref commands)
    Swag.require(device.descriptorUses.count == 1 and device.descriptorUses[0].index == depth.index)

    // Sampling the depth image while the pass may still write it is caught.
    device.lenient = true
    commands.clear()
    commands.declareExplicit()
    commands.setPipeline(occlusion)
    commands.setPushConstants(SampleConstants{depth.index, filter.index})
    commands.dispatch(1)
    discard expect submitList(gpu, ref commands)
    Swag.require(device.violations.count == 1 and device.violations[0] == "a depth image is sampled in another state")
}

// A texture pass draws into several textures of one size at once, each moved into `ColorTarget`.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice         = ref device
    let radiance                = expect gpu.createTexture({width: 4, height: 4, format: .Rg11B10Float, mipmaps: false, renderable: true}, [])
    let moments                 = expect gpu.createTexture({width: 4, height: 4, format: .Rg32Float, mipmaps: false, renderable: true}, [])
    let views:  [2] TextureView = [{texture: radiance}, {texture: moments}]

    var commands: CommandList
    commands.declareExplicit()
    commands.barrier(Barrier.ofTexture(radiance, .ShaderRead, .ColorTarget))
    commands.barrier(Barrier.ofTexture(moments, .ShaderRead, .ColorTarget))
    commands.beginTexturePass(views, {0, 0, 0, 0})
    commands.endPass()
    commands.barrier(Barrier.ofTexture(radiance, .ColorTarget, .ShaderRead))
    commands.barrier(Barrier.ofTexture(moments, .ColorTarget, .ShaderRead))
    discard expect submitList(gpu, ref commands)
    let begin = device.submissions[0].commands[0]
    Swag.require(begin.kind == .BeginTexturePass and
                 begin.count == 2 and
                 commands.viewsOf(begin)[1].texture.id == moments.id)

    // The second image must be in `ColorTarget` too.
    device.lenient = true
    commands.clear()
    commands.declareExplicit()
    commands.barrier(Barrier.ofTexture(radiance, .ShaderRead, .ColorTarget))
    commands.beginTexturePass(views, {0, 0, 0, 0})
    commands.endPass()
    commands.barrier(Barrier.ofTexture(radiance, .ColorTarget, .ShaderRead))
    discard expect submitList(gpu, ref commands)
    Swag.require(device.violations.count == 1 and device.violations[0] == "a pass draws into a texture in another state")
}

// A device of one color image per pass refuses a target of several, and sampled depth without
// the feature.
#test
{
    var device: RecordingDevice
    device.featureSet.maxColorImages = 1
    device.featureSet.sampledDepth   = false
    let gpu:   IDevice = ref device
    var error: Swag.Error
    discard catch gpu.createTarget({width: 4, height: 4, colorCount: 2}) into error
    Swag.require(Errors.message(error.value()) == "the recording device lacks a feature of the target")
    discard catch gpu.createTarget({width: 4, height: 4, sampledDepth: true}) into error
    Swag.require(error.value() != null)
}
