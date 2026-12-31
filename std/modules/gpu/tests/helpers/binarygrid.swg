#global #[Swag.StrictSafety]
#global private

using Core

tls var BinaryGridDevice: maybe IDevice
tls var BinaryGridCalls: u32

func runBinaryGridShader(shader: *const Swag.Shader.Code, result: [..] u32, left, right: [..] const u32,
                         width, height: u32) fail
{
    BinaryGridCalls += 1
    Swag.require(shader.constantSize == 20 and shader.hasResourceInfo and shader.resources.count == 3)
    Swag.require(result.count == cast(u64, width) * height and left.count == result.count and right.count == result.count)
    try parallelBinaryGridTransformOn(unwrap BinaryGridDevice, shader, result, left, right, width, height)
}

internal func verifyBinaryGridDevice(device: IDevice)
    where BinaryGridDevice keeps device
{
    BinaryGridDevice = device
    defer BinaryGridDevice = null
    Swag.registerParallelBinaryGridTransformProvider(ref runBinaryGridShader)
    defer Swag.registerParallelBinaryGridTransformProvider(ref parallelBinaryGridTransformHardware)

    BinaryGridCalls = 0
    var expectedCalls: u32
    for extent in [[11_u32, 9], [8, 8], [1, 5], [5, 1], [1, 1], [0, 7], [7, 0]]
    {
        let shape = Swag.grid2(extent[0], extent[1])
        let count = cast(u64, extent[0]) * extent[1]
        var left, right, native, target: [103] u32
        for i in left.count
        {
            left[i]  = cast(u32, i) * 31 + 3
            right[i] = cast(u32, i) * 17 + 97
            native[i] = 0xDEAD_BEEF
            target[i] = native[i]
        }

        parallel for #cpu |const left, const right, ref native| cell in shape
        {
            let fromLeft = left[cell.clampedIndex(-1, 1)] ^ left[cell.mirroredIndex(1, -1)]
            let fromRight = right[cell.wrappedIndex(-1, -1)] & right[cell.index]
            native[cell.index] = fromLeft | fromRight
        }

        expect parallel for #gpu |const right, ref target, const left| cell in shape
        {
            let fromLeft = left[cell.clampedIndex(-1, 1)] ^ left[cell.mirroredIndex(1, -1)]
            let fromRight = right[cell.wrappedIndex(-1, -1)] & right[cell.index]
            target[cell.index] = fromLeft | fromRight
        }
        Swag.require(Slice.equals(target, native))

        parallel for #cpu |const left, const right, ref native| cell in shape
        {
            native[cell.index] = cell.sampleOr(left, -1, 1, 129_u32) ^ cell.sampleOr(right, 1, -1, 211_u32)
        }

        expect parallel for #gpu |ref target, const left, const right| cell in shape
        {
            target[cell.index] = cell.sampleOr(left, -1, 1, 129_u32) ^ cell.sampleOr(right, 1, -1, 211_u32)
        }
        Swag.require(Slice.equals(target, native))

        expect parallel for #gpu |const left, const same = left, ref target| cell in shape
        {
            target[cell.index] = left[cell.index] ^ same[cell.index]
        }
        for i in count
        {
            Swag.require(target[i] == 0)
        }

        Swag.require(target[count] == 0xDEAD_BEEF)
        if count != 0
        {
            expectedCalls += 3
        }

        var short: [1] u32
        if count > 1
        {
            var shortError: Swag.Error
            catch parallel for #gpu |const left, const short, ref target| cell in shape
            {
                target[cell.index] = left[cell.index] ^ short[cell.index]
            }
            as error
            {
                shortError.capture(error)
            }
            Swag.require(shortError.value() is Swag.ParallelComputeRangeError)

            var overlapError: Swag.Error
            catch parallel for #gpu |const left, const overlap = target, ref target| cell in shape
            {
                target[cell.index] = left[cell.index] ^ overlap[cell.index]
            }
            as error
            {
                overlapError.capture(error)
            }
            Swag.require(overlapError.value() is Swag.ParallelComputeRangeError)
        }
    }
    Swag.require(BinaryGridCalls == expectedCalls)
}
