#global private
#global #[Swag.StrictFloat]
#global #[Swag.StrictSafety]

using Core

tls var FloatGridDevice: maybe IDevice

func runFloatGridShader(shader: *const Swag.Shader.Code, result: [..] f32, source: [..] const f32,
                        width, height: u32, scalar: f32) fail
{
    try parallelFloatGridTransformOn(unwrap FloatGridDevice, shader, result, source, width, height, scalar)
}

func runFloatBinaryGridShader(shader: *const Swag.Shader.Code, result: [..] f32, left, right: [..] const f32,
                              width, height: u32) fail
{
    try parallelBinaryGridTransformOn(unwrap FloatGridDevice, shader, result, left, right, width, height)
}

func verifyFloatBinaryGrid(grid: Swag.Grid2, strict: bool)
{
    let count = cast(u64, grid.width) * grid.height
    var a, b, native, target: [101] f32
    for i in a.count
    {
        a[i] = cast #bit(f32, 0x3F80_0001_u32 + cast(u32, i))
        b[i] = cast #bit(f32, 0x3F7F_FFFE_u32 - cast(u32, i))
        native[i] = 77
        target[i] = 77
    }

    // One fused multiply-subtract would leave a nonzero residual at index 0.
    parallel for #cpu |const a, const b, ref native| cell in grid
    {
        native[cell.index] = a[cell.index] * b[cell.index] - 1.0_f32
    }
    var rejected: Swag.Error
    catch parallel for #gpu |const b, ref target, const a| cell in grid
    {
        target[cell.index] = a[cell.index] * b[cell.index] - 1.0_f32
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
    Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))
    if count != 0
    {
        Swag.require(cast #bit(u32, target[0]) == 0)
    }

    parallel for #cpu |const a, const b, ref native| cell in grid
    {
        let shifted = a[cell.wrappedIndex(-1, 0)] * b[cell.mirroredIndex(0, 1)]
        native[cell.index] = shifted - a[cell.clampedIndex(-1, 1)]
    }
    expect parallel for #gpu |const b, ref target, const a| cell in grid
    {
        let shifted = a[cell.wrappedIndex(-1, 0)] * b[cell.mirroredIndex(0, 1)]
        target[cell.index] = shifted - a[cell.clampedIndex(-1, 1)]
    }
    Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))

    parallel for #cpu |const a, const b, ref native| cell in grid
    {
        native[cell.index] = cell.sampleOr(a, -1, 1, -0.0_f32) * cell.sampleOr(b, 1, -1, 0.5_f32)
    }
    expect parallel for #gpu |ref target, const a, const b| cell in grid
    {
        target[cell.index] = cell.sampleOr(a, -1, 1, -0.0_f32) * cell.sampleOr(b, 1, -1, 0.5_f32)
    }
    Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))
    if count != 0
    {
        Swag.require(cast #bit(u32, target[0]) == 0x8000_0000)
    }

    expect parallel for #gpu |ref target, const a, const same = a| cell in grid
    {
        target[cell.index] = a[cell.index] - same[cell.index]
    }
    for i in count
    {
        Swag.require(cast #bit(u32, target[i]) == 0)
    }
}

internal func verifyFloatGridDevice(device: IDevice)->bool
    where FloatGridDevice keeps device
{
    FloatGridDevice = device
    defer FloatGridDevice = null
    Swag.registerParallelFloatGridTransformProvider(ref runFloatGridShader)
    defer Swag.registerParallelFloatGridTransformProvider(ref parallelFloatGridTransformHardware)

    Swag.registerParallelFloatBinaryGridTransformProvider(ref runFloatBinaryGridShader)
    defer Swag.registerParallelFloatBinaryGridTransformProvider(ref parallelFloatBinaryGridTransformHardware)

    let features = device.features()
    let strict = features.float32Rte and features.float32DenormPreserve and features.float32SignedZeroInfNanPreserve
    let factor = cast #bit(f32, 0x3F7F_FFFE_u32)
    for shape in [[9_u32, 11], [1, 7], [7, 1], [1, 1], [0, 9], [9, 0]]
    {
        let grid = Swag.grid2(shape[0], shape[1])
        verifyFloatBinaryGrid(grid, strict)
        let count = cast(u64, shape[0]) * shape[1]
        var source, native, target: [101] f32
        for i in source.count
        {
            source[i] = cast #bit(f32, 0xBF80_0001_u32 + cast(u32, i))
            native[i] = 77
            target[i] = 77
        }

        parallel for #cpu |const source, ref native, factor| cell in grid
        {
            let input = source[cell.wrappedIndex(-1, 1)]
            let product = input * factor
            native[cell.index] = product + factor
        }

        var rejected: Swag.Error
        catch parallel for #gpu |const source, ref target, factor| cell in grid
        {
            let input = source[cell.wrappedIndex(-1, 1)]
            let product = input * factor
            target[cell.index] = product + factor
        }
        as error
        {
            rejected.capture(error)
        }

        if count != 0 and not strict
        {
            Swag.require(rejected.value() is Errors.BadParameterError)
            // Even a pure border copy needs strict signed-zero and subnormal support.
            var border: Swag.Error
            catch parallel for #gpu |const source, ref target| cell in grid
            {
                target[cell.index] = cell.sampleOr(source, -1, 0, -0.0_f32)
            }
            as error
            {
                border.capture(error)
            }
            Swag.require(border.value() is Errors.BadParameterError)
            for value in target
            {
                Swag.require(value == 77)
            }
            continue
        }

        Swag.require(rejected.isEmpty())
        Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))
        if count == 1
        {
            Swag.require(cast #bit(u32, target[0]) == 0xB400_0000_u32)
        }

        // A literal border must retain its sign even at a corner. The first
        // source element is an exact subnormal for an interior sample.
        source[0] = cast #bit(f32, 1_u32)
        parallel for #cpu |const source, ref native| cell in grid
        {
            native[cell.index] = cell.sampleOr(source, -1, -1, -0.0_f32)
        }
        expect parallel for #gpu |const source, ref target| cell in grid
        {
            target[cell.index] = cell.sampleOr(source, -1, -1, -0.0_f32)
        }
        Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))
        if count != 0
        {
            Swag.require(cast #bit(u32, target[0]) == 0x8000_0000)
        }
        if shape[0] > 1 and shape[1] > 1
        {
            Swag.require(cast #bit(u32, target[shape[0] + 1]) == 1)
        }

        let outside = cast #bit(f32, 0x8000_0001_u32)
        parallel for #cpu |const source, ref native, outside| cell in grid
        {
            native[cell.index] = cell.sampleOr(source, 1, 1, outside)
        }
        expect parallel for #gpu |const source, ref target, outside| cell in grid
        {
            target[cell.index] = cell.sampleOr(source, 1, 1, outside)
        }
        Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))
        if count != 0
        {
            Swag.require(cast #bit(u32, target[count - 1]) == 0x8000_0001)
        }

        parallel for #cpu |const source, ref native| cell in grid
        {
            native[cell.index] = source[cell.mirroredIndex(1, -1)]
        }

        expect parallel for #gpu |const source, ref target| cell in grid
        {
            target[cell.index] = source[cell.mirroredIndex(1, -1)]
        }
        Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))

        parallel for #cpu |const source, ref native, factor| cell in grid
        {
            native[cell.index] = source[cell.clampedIndex(-1, 1)] - source[cell.index] * factor
        }
        expect parallel for #gpu |const source, ref target, factor| cell in grid
        {
            target[cell.index] = source[cell.clampedIndex(-1, 1)] - source[cell.index] * factor
        }
        Swag.require(Slice.equals(Slice.asBytes(native), Slice.asBytes(target)))
    }
    return strict
}
