#global private
#global #[Swag.StrictSafety]

using Core

tls var BorderDevice: maybe IDevice

func runBorderShader(shader: *const Swag.Shader.Code, result: [..] u32, input: [..] const u32,
                     width, height, scalar: u32) fail
{
    try parallelGridTransformOn(unwrap BorderDevice, shader, result, input, width, height, scalar)
}

internal func verifyGridBorderDevice(device: IDevice)
    where BorderDevice keeps device
{
    BorderDevice = device
    defer BorderDevice = null
    Swag.registerParallelGridTransformProvider(ref runBorderShader)
    defer Swag.registerParallelGridTransformProvider(ref parallelGridTransformHardware)

    for shape in [[9_u32, 11], [8, 8], [1, 7], [7, 1], [1, 1], [0, 9], [9, 0]]
    {
        let grid = Swag.grid2(shape[0], shape[1])
        var input, native, gpu: [101] u32
        for i in input.count
        {
            input[i] = cast(u32, i) + 1
            native[i] = 0xDEAD_BEEF
            gpu[i] = 0xDEAD_BEEF
        }

        parallel for #cpu |const input, ref native| cell in grid
        {
            let fromLeft = input[cell.wrappedIndex(-1, 1)]
            let fromRight = input[cell.wrappedIndex(1, -1)]
            let reflectedDown = input[cell.mirroredIndex(1, 1)]
            let reflectedUp = input[cell.mirroredIndex(-1, -1)]
            native[cell.index] = (((fromLeft & 127) * 128 + (fromRight & 127)) * 128 + (reflectedDown & 127)) * 128 + (reflectedUp & 127)
        }

        expect parallel for #gpu |const input, ref gpu| cell in grid
        {
            let fromLeft = input[cell.wrappedIndex(-1, 1)]
            let fromRight = input[cell.wrappedIndex(1, -1)]
            let reflectedDown = input[cell.mirroredIndex(1, 1)]
            let reflectedUp = input[cell.mirroredIndex(-1, -1)]
            gpu[cell.index] = (((fromLeft & 127) * 128 + (fromRight & 127)) * 128 + (reflectedDown & 127)) * 128 + (reflectedUp & 127)
        }

        Swag.require(Slice.equals(gpu, native))
        Swag.require(gpu[cast(u64, shape[0]) * shape[1]] == 0xDEAD_BEEF)

        let outside = 0xFDAE_8800_u32
        parallel for #cpu |const input, ref native, outside| cell in grid
        {
            let belowLeft = cell.sampleOr(input, -1, 1, 0xFF_u32)
            let aboveRight = cell.sampleOr(input, 1, -1, outside)
            native[cell.index] = belowLeft ^ aboveRight
        }

        expect parallel for #gpu |const input, ref gpu, outside| cell in grid
        {
            let belowLeft = cell.sampleOr(input, -1, 1, 0xFF_u32)
            let aboveRight = cell.sampleOr(input, 1, -1, outside)
            gpu[cell.index] = belowLeft ^ aboveRight
        }

        Swag.require(Slice.equals(gpu, native))
        Swag.require(gpu[cast(u64, shape[0]) * shape[1]] == 0xDEAD_BEEF)
    }
}
