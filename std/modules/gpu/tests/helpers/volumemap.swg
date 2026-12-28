#global private

using Core

tls var VolumeMapDevice: maybe IDevice

func runVolumeMap(shader: *const Swag.Shader.Code, result: [..] u32, input: [..] const u32,
                  width, height, depth, scalar: u32) fail
{
    try parallelVolumeTransformOn(unwrap VolumeMapDevice, shader, result, input, width, height, depth, scalar)
}

func runFloatVolumeMap(shader: *const Swag.Shader.Code, result: [..] f32, input: [..] const f32,
                       width, height, depth: u32, scalar: f32) fail
{
    try parallelVolumeTransformOn(unwrap VolumeMapDevice, shader, result, input, width, height, depth, scalar)
}

#[Swag.StrictFloat]
func adjustVoxel(value, scale: f32)->f32 => value * scale - 1.0_f32

func verifyFloatVolume(grid: Swag.Grid3, count: u64, strict: bool)
{
    var source, native, target: [321] f32
    for i in source.count
    {
        source[i] = cast #bit(f32, 0x3F80_0001_u32 + cast(u32, i))
        native[i] = 77
        target[i] = 77
    }
    source[1] = cast #bit(f32, 0x8000_0000_u32)
    source[2] = cast #bit(f32, 1_u32)
    let original = source

    var rejected: Swag.Error
    catch parallel for #gpu |ref target, const source| voxel in grid
    {
        target[voxel.index] = source[voxel.index]
    }
    as error { rejected.capture(error) }

    if count != 0 and not strict
    {
        Swag.require(rejected.value() is Errors.BadParameterError)
        for value in target
        {
            Swag.require(value == 77)
        }
        return
    }

    Swag.require(rejected.isEmpty())
    Swag.require(Slice.equals(Slice.asBytes(target[until count]), Slice.asBytes(source[until count])))
    Swag.require(target[count] == 77)

    // The first result distinguishes a separately rounded product from FMA.
    let scale = cast #bit(f32, 0x3F7F_FFFE_u32)
    parallel for #cpu |const source, ref native, scale| voxel in grid
    {
        native[voxel.index] = adjustVoxel(source[voxel.index], scale)
    }
    expect parallel for #gpu |scale, const source, ref target| voxel in grid
    {
        target[voxel.index] = adjustVoxel(source[voxel.index], scale)
    }
    Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))
    Swag.require(Slice.equals(Slice.asBytes(source), Slice.asBytes(original)))
    if count != 0
    {
        Swag.require(cast #bit(u32, target[0]) == 0)
    }
}

internal func verifyVolumeMapDevice(device: IDevice)->bool
{
    VolumeMapDevice = device
    defer VolumeMapDevice = null
    Swag.registerParallelVolumeTransformProvider(ref runVolumeMap)
    defer Swag.registerParallelVolumeTransformProvider(ref parallelVolumeTransformHardware)

    Swag.registerParallelFloatVolumeTransformProvider(ref runFloatVolumeMap)
    defer Swag.registerParallelFloatVolumeTransformProvider(ref parallelFloatVolumeTransformHardware)
    let features = device.features()
    let strict = features.float32Rte and features.float32DenormPreserve and features.float32SignedZeroInfNanPreserve

    for shape in [[5_u32, 7, 9], [4, 8, 4], [1, 9, 1], [1, 1, 1], [9, 0, Swag.U32.Max], [9, 9, 0]]
    {
        let grid = Swag.grid3(shape[0], shape[1], shape[2])
        let count = cast(u64, shape[0]) * shape[1] * shape[2]
        verifyFloatVolume(grid, count, strict)
        let mask = 0xFEDA_BA50_u32
        var source, native, target: [321] u32
        for i in source.count
        {
            source[i] = cast(u32, i) * 1457 + 197
            native[i] = 0xABC0_1234
            target[i] = 0xABC0_1234
        }
        let original = source

        parallel for #cpu |const source, ref native, mask| voxel in grid
        {
            let value = source[voxel.index] ^ mask
            native[voxel.index] = (value & 0xFFFF_FFF0_u32) | voxel.x
        }
        expect parallel for #gpu |const source, ref target, mask| voxel in grid
        {
            let value = source[voxel.index] ^ mask
            target[voxel.index] = (value & 0xFFFF_FFF0_u32) | voxel.x
        }
        Swag.require(Slice.equals(target, native))
        Swag.require(Slice.equals(source, original))

        expect parallel for #gpu |const source, ref target| voxel in grid
        {
            target[voxel.index] = source[voxel.index]
        }
        Swag.require(Slice.equals(target[until count], source[until count]))
        Swag.require(target[count] == 0xABC0_1234)
    }
    return strict
}
