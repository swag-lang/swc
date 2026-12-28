#global internal

using Core

const BcPlacementFormats = [TextureBlocks.Format.BC1, .BC2, .BC3, .BC4, .BC5]

func bcPlacementPayload(format: TextureBlocks.Format, width, height: u32)->Array!{u8}
{
    let size = TextureBlocks.encodedBytes(format, width, height)
    let blockBytes = TextureBlocks.blockBytes(format)
    var bytes: #returntype
    bytes.resize(size)
    for i in size
    {
        bytes[i] = cast #wrap(u8, (i * 197 + 41) ^ (i >> 3) ^ ((i * i) >> 4))
    }

    // Test both interpolated endpoint orders and every selector, including split alpha selectors.
    for block in Math.min(size / blockBytes, 2_u64)
    {
        let start = block * blockBytes
        let first = block % 2 == 0 ? 23_u8 : 231_u8
        let last  = block % 2 == 0 ? 231_u8 : 23_u8
        const AlphaSelectors = 0xFAC6_88FA_C688_0000_u64
        const ColorSelectors = 0xE493_39E4_u32
        if format == .BC2
        {
            Slice.storeAt(bytes.toSlice(), start, 0xFEDC_BA98_7654_3210_u64)
        }
        else if format == .BC3 or format == .BC4 or format == .BC5
        {
            Slice.storeAt(bytes.toSlice(), start, AlphaSelectors | cast(u64, first) | (cast(u64, last) << 8))
        }

        if format == .BC5
        {
            Slice.storeAt(bytes.toSlice(), start + 8, AlphaSelectors | cast(u64, last) | (cast(u64, first) << 8))
        }
        else if format != .BC4
        {
            let at = format == .BC1 ? start : start + 8
            let a = block % 2 == 0 ? 0x2BB7_u32 : 0x9FE5_u32
            let b = block % 2 == 0 ? 0x9FE5_u32 : 0x2BB7_u32
            Slice.storeAt(bytes.toSlice(), at, a | (b << 16))
            Slice.storeAt(bytes.toSlice(), at + 4, ColorSelectors)
        }
    }

    return bytes
}

// A single, tightly packed 2D subresource with a DX10 format code, or legacy RXGB.
func syntheticBcPlacementDds(formatCode, width, height: u32, payload: [..] const u8, rxgb = false)->Array!{u8}
{
    var bytes: #returntype
    let headerSize = rxgb ? 128_u64 : 148_u64
    bytes.resize(headerSize + payload.count)
    let header = bytes.toSlice()[until headerSize]
    Slice.storeAt(header, 0, 0x2053_4444_u32)
    Slice.storeAt(header, 4, 124_u32)
    Slice.storeAt(header, 8, 0x0008_1007_u32)     // Caps, width, height, format, linear size.
    Slice.storeAt(header, 12, height)
    Slice.storeAt(header, 16, width)
    Slice.storeAt(header, 20, cast(u32, payload.count))
    Slice.storeAt(header, 76, 32_u32)             // Pixel format record size.
    Slice.storeAt(header, 80, 4_u32)              // FourCC.
    Slice.storeAt(header, 84, rxgb ? 0x4247_5852_u32 : 0x3031_5844_u32)
    Slice.storeAt(header, 108, 0x1000_u32)        // Texture.
    if not rxgb
    {
        Slice.storeAt(header, 128, formatCode)
        Slice.storeAt(header, 132, 3_u32)         // 2D resource.
        Slice.storeAt(header, 140, 1_u32)         // One array layer.
    }

    Slice.copy(bytes.toSlice()[headerSize to], payload)
    return bytes
}

func verifyBcPlacementDevice(device: Gpu.IDevice) fail
    where waits
{
    for format in BcPlacementFormats
    {
        for shape in [[1, 1], [3, 7], [7, 5], [8, 8], [35, 33]]
        {
            let width = shape[0]
            let height = shape[1]
            let payload = bcPlacementPayload(format, cast(u32, width), cast(u32, height))
            for topDown in [false, true]
            {
                var reference = Image.create(width, height, .RGBA8)
                var actual = Image.create(width, height, .RGBA8)
                try TextureBlocks.decode(ref reference, payload.toSlice(), format, topDown)
                try TextureBlocks.decodeBlocksGpu(ref actual, payload.toSlice(), format, device, topDown)
                Swag.require(Slice.equals(actual.pixels.toSlice(), reference.pixels.toSlice()))
            }
        }
    }
}
