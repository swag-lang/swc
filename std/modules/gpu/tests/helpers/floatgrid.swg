#global private
#global #[Swag.StrictFloat]

using Core

tls var FloatGridDevice: maybe IDevice

func runFloatGridShader(shader: *const Swag.Shader.Code, result: [..] f32, source: [..] const f32,
                        width, height: u32, scalar: f32) fail
{
    try parallelFloatGridTransformOn(unwrap FloatGridDevice, shader, result, source, width, height, scalar)
}

internal func verifyFloatGridDevice(device: IDevice)->bool
{
    FloatGridDevice = device
    defer FloatGridDevice = null
    Swag.registerParallelFloatGridTransformProvider(ref runFloatGridShader)
    defer Swag.registerParallelFloatGridTransformProvider(ref parallelFloatGridTransformHardware)

    let features = device.features()
    let strict = features.float32Rte and features.float32DenormPreserve and features.float32SignedZeroInfNanPreserve
    let factor = cast #bit(f32, 0x3F7F_FFFE_u32)
    for shape in [[9_u32, 11], [1, 7], [7, 1], [1, 1], [0, 9], [9, 0]]
    {
        let grid = Swag.grid2(shape[0], shape[1])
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

        source[0] = cast #bit(f32, 1_u32)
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
