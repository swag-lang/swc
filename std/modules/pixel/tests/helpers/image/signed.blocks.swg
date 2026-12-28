#global internal

using Core

const SignedBcFormats = [TextureBlocks.Format.BC4Signed, .BC5Signed]

func signedBcPayload(format: TextureBlocks.Format, width, height: u32)->Array!{u8}
{
    let size = TextureBlocks.encodedBytes(format, width, height)
    let stride = TextureBlocks.blockBytes(format)
    var bytes: #returntype
    bytes.resize(size)
    for i in size
    {
        bytes[i] = cast #wrap(u8, (i * 197 + 41) ^ (i >> 3) ^ ((i * i) >> 4))
    }

    // Opposite endpoint modes, the -128 clamp, and every selector across both words.
    const Endpoints = [[0x81_u8, 0x80], [0x80_u8, 0x81], [0x7F_u8, 0x81], [0x81_u8, 0x7F]]
    for block in Core.Math.min(size / stride, 4_u64)
    {
        for channel in stride / 8
        {
            let at = block * stride + channel * 8
            let codes = Endpoints[(block + channel) % 4]
            let bits = 0xFAC6_88FA_C688_0000_u64 | cast(u64, codes[0]) | (cast(u64, codes[1]) << 8)
            Slice.storeAt(bytes.toSlice(), at, bits)
        }
    }

    return bytes
}

func verifySignedBcDevice(device: Gpu.IDevice) fail
    where waits
{
    for format in SignedBcFormats
    {
        let pixels = TextureBlocks.decodedFormat(format)
        for size in [[1, 1], [1, 7], [2, 1], [3, 5], [4, 4], [7, 5], [35, 33], [181, 151]]
        {
            let width = size[0]
            let height = size[1]
            let payload = signedBcPayload(format, cast(u32, width), cast(u32, height))
            for topDown in [false, true]
            {
                var reference = Image.create(width, height, pixels)
                var actual = Image.create(width, height, pixels)
                try TextureBlocks.decode(ref reference, payload.toSlice(), format, topDown)
                try TextureBlocks.decodeBlocksGpu(ref actual, payload.toSlice(), format, device, topDown)
                assertExpandedStorage(ref actual, ref reference)
            }
        }
    }
}
