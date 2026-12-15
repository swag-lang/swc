#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Push constants of the storage pipelines of these tests: one descriptor index of each table.
struct StorageConstants
{
    image:     u32
    structure: u32
}

// The lighting formats keep their texel sizes, and say whether shaders store them.
#test
{
    Swag.require(TextureFormat.R8.bytesPerTexel() == 1 and TextureFormat.R16Float.bytesPerTexel() == 2)
    Swag.require(TextureFormat.R32Float.bytesPerTexel() == 4 and TextureFormat.R32Uint.bytesPerTexel() == 4)
    Swag.require(TextureFormat.Rg11B10Float.bytesPerTexel() == 4 and TextureFormat.Rgb10A2.bytesPerTexel() == 4)
    Swag.require(TextureFormat.Rg32Float.bytesPerTexel() == 8 and TextureFormat.Rgba16Float.bytesPerTexel() == 8)
    Swag.require(TextureFormat.Rgba16Float.supportsStorage() and TextureFormat.Rg11B10Float.supportsStorage())
    Swag.require(not TextureFormat.Rgba8Srgb.supportsStorage() and not TextureFormat.Depth32Float.supportsStorage())
    Swag.require(TextureFormat.R32Uint.isInteger() and not TextureFormat.R32Float.isInteger())
}

// A 3D texture holds its slices, halved with each level, and a 2D array its layers: views name a
// slice or a layer, and the pixels of creation hold every one.
#test
{
    var device:       RecordingDevice
    let gpu:          IDevice = ref device
    var volumeTexels: Array!{u8}
    volumeTexels.resize(4 * 4 * 8 * 2)
    let volume = expect gpu.createTexture({width: 4, height: 4, depth: 8, format: .R16Float, dimension: .Texture3D}, volumeTexels.toSlice())
    let atlas  = expect gpu.createTexture({width: 8, height: 8, layers: 3, format: .Rg11B10Float, dimension: .Array2D, mipmaps: false, renderable: true}, [])
    Swag.require(device.texture(volume.id).levels == 4)
    Swag.require(TextureDesc{dimension: .Array2D, layers: 3}.imageCount() == 3 and TextureDesc{dimension: .Cube}.imageCount() == 6)

    var slice: [4 * 4 * 2] u8
    expect gpu.writeTexture({texture: volume, layer: 7}, slice)
    var level: [2 * 2 * 2] u8
    expect gpu.writeTexture({texture: volume, level: 1, layer: 3}, level)
    let (width, height) = device.viewSize({texture: atlas, layer: 2})
    Swag.require(width == 8 and height == 8)

    // A texture pass draws into one layer of the array.
    var commands: CommandList
    commands.declareExplicit()
    commands.barrier(Barrier.ofTexture(atlas, .ShaderRead, .ColorTarget))
    commands.beginTexturePass({texture: atlas, layer: 1}, {0, 0, 0, 1})
    commands.endPass()
    commands.barrier(Barrier.ofTexture(atlas, .ColorTarget, .ShaderRead))
    discard expect submitList(gpu, ref commands)
    Swag.require(device.submissions[0].commands[0].layer == 1)
}

// A device without volume, array or storage textures refuses them.
#test
{
    var device: RecordingDevice
    device.featureSet.volumeTextures  = false
    device.featureSet.arrayTextures   = false
    device.featureSet.storageTextures = false
    let gpu:   IDevice = ref device
    var error: Swag.Error
    discard catch gpu.createTexture({width: 4, height: 4, depth: 4, dimension: .Texture3D}, []) into error
    Swag.require(Errors.message(error.value()) == "the recording device lacks a feature of the texture")
    discard catch gpu.createTexture({width: 4, height: 4, layers: 2, dimension: .Array2D}, []) into error
    Swag.require(error.value() != null)
    discard catch gpu.createTexture({width: 4, height: 4, format: .Rgba16Float, storage: true}, []) into error
    Swag.require(error.value() != null)
    let plain = expect gpu.createTexture({width: 4, height: 4, format: .Rgba16Float}, [])
    discard catch gpu.createStorageTextureDescriptor(plain, 0) into error
    Swag.require(Errors.message(error.value()) == "the recording device has no storage textures")
}

// A storage texture has one storage descriptor per level beside its sampled one. A compute pass
// writes a level in `ShaderWrite`, a second dispatch that writes the next level after it is
// ordered by a barrier that keeps that state, and the device checks the state of every storage
// image a dispatch indexes.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let pyramid         = expect gpu.createTexture({width: 8, height: 8, format: .R32Float, storage: true}, [])
    Swag.require(device.texture(pyramid.id).levels == 4)
    let sampled = expect gpu.createTextureDescriptor(pyramid)
    let level0  = expect gpu.createStorageTextureDescriptor(pyramid, 0)
    let level1  = expect gpu.createStorageTextureDescriptor(pyramid, 1)
    Swag.require(sampled.kind == .Texture and
                 level0.kind == .StorageTexture and
                 level0.index == 1 and
                 level1.index == 2)
    Swag.require(device.liveEntries(.StorageTexture) == 2)

    let reduce = expect gpu.createComputePipeline({shaders: {glslCompute: "#version 450\nvoid main() {}\n"},
                                                   pushConstantBytes: cast(u32, #sizeof(StorageConstants))})
    let slots: [1] RecordedSlot = [{kind: .StorageTexture, offset: 0}]
    device.declareSlots(reduce, slots)

    var commands: CommandList
    commands.declareExplicit()
    with var write = Barrier.ofTexture(pyramid, .ShaderRead, .ShaderWrite)
    {
        .afterStages = .Compute
    }

    commands.barrier(write)
    commands.setPipeline(reduce)
    commands.setPushConstants(StorageConstants{image: level0.index})
    commands.dispatch(1)
    with var order = Barrier.ofTexture(pyramid, .ShaderWrite, .ShaderWrite)
    {
        .beforeStages = .Compute
        .afterStages  = .Compute
    }

    commands.barrier(order)
    commands.setPushConstants(StorageConstants{image: level1.index})
    commands.dispatch(1)
    commands.barrier(Barrier.ofTexture(pyramid, .ShaderWrite, .ShaderRead))
    discard expect submitList(gpu, ref commands)
    Swag.require(device.descriptorUses.count == 2 and
                 device.descriptorUses[1].kind == .StorageTexture and
                 device.descriptorUses[1].index == level1.index)
    Swag.require(device.stateOf(pyramid.id) == .ShaderRead)

    // A dispatch that writes a storage image left in a state shaders do not reach is caught.
    device.lenient = true
    commands.clear()
    commands.declareExplicit()
    commands.barrier(Barrier.ofTexture(pyramid, .ShaderRead, .CopyDest))
    commands.setPipeline(reduce)
    commands.setPushConstants(StorageConstants{image: level0.index})
    commands.dispatch(1)
    commands.barrier(Barrier.ofTexture(pyramid, .CopyDest, .ShaderRead))
    discard expect submitList(gpu, ref commands)
    Swag.require(device.violations.count == 1 and device.violations[0] == "a storage texture is used in another state")
}
