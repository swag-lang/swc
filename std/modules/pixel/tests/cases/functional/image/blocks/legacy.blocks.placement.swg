#global private

using Core, Core.Errors

func comparePlacedContainer(name: string, bytes: [..] const u8, reference: *const Image,
                            payload: [..] const u8, topDown: bool)
{
    let cpu = expect Image.decode(name, bytes, {blockPlacement: .Cpu})
    assertExpandedStorage(ref cpu, reference)
    var reader = expect ImageReader.decode(name, bytes, {blockPlacement: .Auto})
    let automatic = expect reader.read(0)
    assertExpandedStorage(ref automatic, reference)

    var blocksReader = expect ImageReader.decode(name, bytes, {blockPlacement: .Gpu})
    let blocks = expect blocksReader.readCompressedTexture(0)
    Swag.require(blocks.data() == payload and blocks.isTopDown() == topDown)
    let probe = expect Image.decode(name, bytes, {blockPlacement: .Gpu, decodePixels: false})
    Swag.require(probe.width == reference.width and probe.height == reference.height)
    Swag.require(probe.alphaMode == reference.alphaMode and not probe.pixels.count)
}

#test
{
    for format, index in BcPlacementFormats
    {
        let payload = bcPlacementPayload(format, 7, 5)
        for topDown in [false, true]
        {
            var reference = Image.create(7, 5, .RGBA8)
            expect TextureBlocks.decode(ref reference, payload.toSlice(), format, topDown)
            for bigEndian in [false, true]
            {
                let ktx = ktxBcPlacementFixture(BcKtxFormats[index], 7, 5, payload.toSlice(), topDown, bigEndian)
                comparePlacedContainer("blocks.ktx", ktx.toSlice(), ref reference, payload.toSlice(), topDown)
            }

            let pvr = pvrBcPlacementFixture(BcPvrFormats[index], 7, 5, payload.toSlice(), topDown)
            comparePlacedContainer("blocks.pvr", pvr.toSlice(), ref reference, payload.toSlice(), topDown)
            if index < 3
            {
                const LegacyFormats = [0x20_u32, 0x22, 0x24]
                let legacy = legacyPvrBcPlacementFixture(LegacyFormats[index], 7, 5, payload.toSlice(), topDown)
                comparePlacedContainer("legacy.pvr", legacy.toSlice(), ref reference, payload.toSlice(), topDown)
            }
        }
    }
}

#test
{
    let payload = bcPlacementPayload(.BC3, 7, 5)
    let ktx = ktxBcPlacementFixture(0x8E8F, 7, 5, payload.toSlice())     // Unsigned BC6H.
    let pvr = pvrBcPlacementFixture(14, 7, 5, payload.toSlice())        // Unsigned BC6H.
    for file in [{name: "blocks.ktx", bytes: ktx.toSlice()}, {"blocks.pvr", pvr.toSlice()}]
    {
        var error: Swag.Error
        discard catch Image.decode(file.name, file.bytes, {blockPlacement: .Gpu}) into error
        Swag.require(error.value() is ImageProcessingError)
        error = {}
        discard catch Image.decode(file.name, file.bytes[until file.bytes.count - 1], {blockPlacement: .Gpu}) into error
        Swag.require(error.value() is InvalidFormatError)
    }

    let astc = expect File.readAllBytes(getTestFixturePath("footprint.astc"))
    var error: Swag.Error
    discard catch Image.decode("footprint.astc", astc.toSlice(), {blockPlacement: .Gpu}) into error
    Swag.require(error.value() is ImageProcessingError)
}
