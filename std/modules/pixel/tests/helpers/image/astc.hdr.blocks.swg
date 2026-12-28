#global internal

using Core

func astcHdrPlacementPayload(width, height: u32, footprint: TextureBlocks.Footprint)->Array!{u8}
{
    let size = TextureBlocks.encodedBytes(.AstcHdr, width, height, footprint)
    var bytes: #returntype
    bytes.resize(size)
    const EndpointModes = [2_u32, 3, 7, 11, 14, 15, 8, 12, 14]
    for index in size / 16
    {
        let block = bytes.toSlice()[index * 16 until (index + 1) * 16]
        let example = index % 12
        if example < EndpointModes.count
        {
            // A 4x4 grid of four-level weights, or the two 2x2 planes of eight-level weights.
            let mode = EndpointModes[example]
            let dual = example == 8
            let config = (dual ? 0x51F_u32 : 0x42_u32) | (mode << 13)
            Math.writeLittleEndian(block, 0, config)
            for channel in 2 * (mode / 4 + 1)
            {
                let value = cast #wrap(u8, 43 + index * 19 + channel * 113)
                block[2 + channel] |= cast #wrap(u8, value << 1)
                block[3 + channel] |= value >> 7
            }

            Math.writeLittleEndian(block, 12, Math.reverse(dual ? 0xFDB950_u32 : 0xE49339E4_u32))
            if dual
            {
                block[12] = 0xC0     // The second plane selects alpha.
            }
        }
        else if example != 11
        {
            // Constant HDR retains its raw half bits. Constant LDR converts from UNORM16.
            const Void = [0xFC_u8, 0xFD, 255, 255, 255, 255, 255, 255, 0, 0x80, 0x35, 0x7E, 0, 0x7C, 0, 0x3C]
            Slice.copy(block, Void)
            if example == 9
            {
                block[1] |= 2
            }
        }
    }

    return bytes
}

func verifyAstcHdrPlacementDevice(device: Gpu.IDevice) fail
    where waits
{
    for footprint in Ktx2.AstcFootprints
    {
        let width  = cast(s32, footprint.width * 4 - 1)
        let height = cast(s32, footprint.height * 3 - 1)
        let payload = astcHdrPlacementPayload(cast(u32, width), cast(u32, height), footprint)
        for topDown in [false, true]
        {
            var reference = Image.create(width, height, .RGBAF16)
            var actual = Image.create(width, height, .RGBAF16)
            try TextureBlocks.decode(ref reference, payload.toSlice(), .AstcHdr, topDown, footprint)
            try TextureBlocks.decodeBlocksGpu(ref actual, payload.toSlice(), .AstcHdr, device, topDown, footprint)
            assertExpandedStorage(ref actual, ref reference)
        }
    }
}
