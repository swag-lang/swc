#global private

using Core, Core.Math

// Push constants of the bindless pipelines of these tests: two descriptor indices and a value.
struct BindlessConstants
{
    texture: u32
    sampler: u32
    buffer:  u32
    value:   u32
}

// Slots of a pipeline that samples one texture and reads one storage buffer.
const BindlessSlots: [2] RecordedSlot = [{kind: .Texture, offset: 0, samplerOffset: 4},
                                         {kind: .Buffer, offset: 8}]

// Each table hands out indices from one, keeps zero for its null entry, and reuses the index of a
// destroyed entry.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let pixel:  [4] u8  = [255, 0, 0, 255]
    let red             = expect gpu.createTexture({width: 1, height: 1, format: .Rgba8, mipmaps: false}, pixel)
    let green           = expect gpu.createTexture({width: 1, height: 1, format: .Rgba8, mipmaps: false}, pixel)
    let sampler         = expect gpu.createSampler({})
    let buffer          = expect gpu.createBuffer(BufferDesc{size: 64, usage: .Storage}, [])
    let target          = expect gpu.createTarget({width: 4, height: 4, sampled: true})

    let first  = expect gpu.createTextureDescriptor(red)
    let second = expect gpu.createTextureDescriptor(green)
    let scene  = expect gpu.createTargetDescriptor(target)
    Swag.require(first.kind == .Texture and first.index == 1 and second.index == 2 and scene.index == 3)
    Swag.require((expect gpu.createSamplerDescriptor(sampler)).index == 1)
    Swag.require((expect gpu.createBufferDescriptor(buffer, 0, 0)).index == 1)
    Swag.require(not Descriptor{}.isValid() and first.isValid())

    gpu.destroyDescriptor(second)
    Swag.require(device.liveEntries(.Texture) == 2)
    let again = expect gpu.createTextureDescriptor(green)
    Swag.require(again.index == second.index and device.liveEntries(.Texture) == 3)
}

// A draw reads the entries its push constants index at the slots of its pipeline: the device
// checks each is live and in a readable state, and the compute pass that writes the buffer first
// moves it back to a state shaders read.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let pixel:  [4] u8  = [0, 255, 0, 255]
    let texture         = expect gpu.createTexture({width: 1, height: 1, format: .Rgba8, mipmaps: false}, pixel)
    let sampler         = expect gpu.createSampler({magFilter: .Nearest})
    let values          = expect gpu.createBuffer(BufferDesc{size: 64, usage: .Storage}, [])
    let target          = expect gpu.createTarget({width: 4, height: 4})
    let image           = expect gpu.createTextureDescriptor(texture)
    let filter          = expect gpu.createSamplerDescriptor(sampler)
    let storage         = expect gpu.createBufferDescriptor(values, 0, 64)

    let draw = expect gpu.createPipeline({shaders: {"vertex", "fragment", name: "test.device.bindless"},
                                          pushConstantBytes: cast(u32, #sizeof(BindlessConstants)),
                                          attachments: {color: .Rgba8, samples: 1}})
    let slots: [1] RecordedSlot = [{kind: .Buffer, offset: 8}]
    let fill = expect gpu.createComputePipeline({shaders: {glslCompute: "compute", name: "test.device.bindless"}, pushConstantBytes: cast(u32, #sizeof(BindlessConstants))})
    device.declareSlots(draw, BindlessSlots)
    device.declareSlots(fill, slots)

    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(values, .AnyRead, .ShaderWrite))
    commands.setPipeline(fill)
    commands.setPushConstants(BindlessConstants{buffer: storage.index, value: 7})
    commands.dispatch(4)
    with var readable = Barrier.ofBuffer(values, .ShaderWrite, .ShaderRead)
    {
        .beforeStages = .Compute
        .afterStages  = .Fragment
    }

    commands.barrier(readable)
    commands.beginPass(target, {0, 0, 0, 1})
    commands.setPipeline(draw)
    commands.setPushConstants(BindlessConstants{texture: image.index, sampler: filter.index, buffer: storage.index})
    commands.draw(3)
    commands.setPushConstants(BindlessConstants{buffer: storage.index})
    commands.draw(3)
    commands.endPass()
    commands.barrier(Barrier.ofBuffer(values, .ShaderRead, .AnyRead))
    discard expect submitList(gpu, ref commands)

    // The dispatch read the buffer; the first draw the texture and the buffer; the second the
    // null texture and the buffer.
    let uses = device.descriptorUses
    Swag.require(uses.count == 5)
    Swag.require(uses[0].kind == .Buffer and uses[0].index == storage.index)
    Swag.require(uses[1].kind == .Texture and uses[1].index == image.index)
    Swag.require(uses[2].kind == .Buffer and uses[2].index == storage.index)
    Swag.require(uses[3].kind == .Texture and uses[3].index == 0)
    Swag.require(device.submissions[0].barriers.count == 3 and device.submissions[0].barriers[1].before == 3)
    Swag.require(device.stateOf(values.id) == .AnyRead)
}

// A device without storage buffers or compute refuses them at creation.
#test
{
    var device: RecordingDevice
    device.featureSet.compute        = false
    device.featureSet.storageBuffers = false
    let gpu: IDevice = ref device
    Swag.require(not gpu.features().compute)
    let buffer = expect gpu.createBuffer(BufferDesc{size: 16, usage: .Vertex}, [])

    var error: Swag.Error
    discard catch gpu.createBufferDescriptor(buffer, 0, 16) into error
    Swag.require(Errors.message(error.value()) == "the recording device has no storage buffers")
    discard catch gpu.createComputePipeline({shaders: {glslCompute: "compute", name: "test.device.bindless"}}) into error
    Swag.require(Errors.message(error.value()) == "the recording device has no compute")
}
