#global private
#global #[Swag.StrictSafety]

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

func runFloatBinaryVolumeMap(shader: *const Swag.Shader.Code, result: [..] f32, left, right: [..] const f32,
                             width, height, depth: u32) fail
{
    try parallelFloatBinaryVolumeTransformOn(unwrap VolumeMapDevice, shader, result, left, right, width, height, depth)
}

#[Swag.StrictFloat]
func verifyFloatBinaryVolume(grid: Swag.Grid3, count: u64, strict: bool)
{
    var a, b, native, target: [321] f32
    for i in a.count
    {
        a[i] = cast(f32, i) * 0.125
        b[i] = 100 - cast(f32, i)
        native[i] = 89
        target[i] = 89
    }
    a[0] = cast #bit(f32, 0x3F80_0001_u32)
    b[0] = a[0]
    a[1] = 0
    b[1] = -1
    a[2] = cast #bit(f32, 1_u32)
    b[2] = 2
    let originalA = a
    let originalB = b

    parallel for #cpu |const a, const b, ref native| v in grid
    {
        native[v.index] = a[v.index] * b[v.index] - a[v.index]
    }
    var rejected: Swag.Error
    catch parallel for #gpu |const b, ref target, const a| v in grid
    {
        let product = a[v.index] * b[v.index]
        target[v.index] = product - a[v.index]
    }
    as error { rejected.capture(error) }

    if count != 0 and not strict
    {
        Swag.require(rejected.value() is Errors.BadParameterError)
        for value in target
        {
            Swag.require(value == 89)
        }
        return
    }

    Swag.require(rejected.isEmpty())
    Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))
    if count >= 3
    {
        Swag.require(cast #bit(u32, target[0]) == 0x3400_0000)
        Swag.require(cast #bit(u32, target[1]) == 0x8000_0000)
        Swag.require(cast #bit(u32, target[2]) == 1)
    }

    parallel for #cpu |ref native, const a| v in grid { native[v.index] = a[v.index] + a[v.index] }
    expect parallel for #gpu |ref target, const a, const same = a| v in grid
    {
        target[v.index] = a[v.index] + same[v.index]
    }
    Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))
    Swag.require(target[count] == 89)
    Swag.require(Slice.equals(Slice.asBytes(a), Slice.asBytes(originalA)))
    Swag.require(Slice.equals(Slice.asBytes(b), Slice.asBytes(originalB)))
}

internal func verifyVolumeMapDevice(device: IDevice)->bool
    where VolumeMapDevice keeps device
{
    VolumeMapDevice = device
    defer VolumeMapDevice = null
    Swag.registerParallelVolumeTransformProvider(ref runVolumeMap)
    defer Swag.registerParallelVolumeTransformProvider(ref parallelVolumeTransformHardware)

    Swag.registerParallelFloatVolumeTransformProvider(ref runFloatVolumeMap)
    defer Swag.registerParallelFloatVolumeTransformProvider(ref parallelFloatVolumeTransformHardware)
    Swag.registerParallelFloatBinaryVolumeTransformProvider(ref runFloatBinaryVolumeMap)
    defer Swag.registerParallelFloatBinaryVolumeTransformProvider(ref parallelFloatBinaryVolumeTransformHardware)
    let features = device.features()
    let strict = features.float32Rte and features.float32DenormPreserve and features.float32SignedZeroInfNanPreserve

    for shape in [[5_u32, 7, 9], [4, 8, 4], [1, 9, 1], [1, 1, 1], [9, 0, Swag.U32.Max], [9, 9, 0]]
    {
        let grid = Swag.grid3(shape[0], shape[1], shape[2])
        let count = cast(u64, shape[0]) * shape[1] * shape[2]
        verifyFloatVolume(grid, count, strict)
        verifyFloatBinaryVolume(grid, count, strict)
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
