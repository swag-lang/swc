#global private

using Core, Core.Errors

#test
{
    let payload = bcPlacementPayload(.BC3, 7, 5)
    for scheme in [0_u32, 2, 3]
    {
        var encoded: Array!{u8}
        switch scheme
        {
        case 0:
            encoded = payload
        case 2:
            encoded = Compress.Zstd.compress(payload.toSlice())
        case 3:
            var zlib: Compress.ZLib
            encoded = expect zlib.compress(payload.toSlice())
        }

        for topDown in [false, true]
        {
            let fixture = ktx2BcFixture(137, encoded.toSlice(), true, scheme, 7, 5, topDown, payload.count)
            let bytes = fixture.toArray()
            let data  = bytes.toSlice()

            var reference = Image.create(7, 5, .RGBA8, alphaMode: .Premultiplied)
            expect TextureBlocks.decode(ref reference, payload.toSlice(), .BC3, topDown)
            let direct = expect Image.decode("blocks.ktx2", data, {blockPlacement: .Cpu})
            assertExpandedStorage(ref direct, ref reference)

            var reader = expect ImageReader.decode("blocks.ktx2", data, {blockPlacement: .Auto})
            let frame = expect reader.read(0)
            assertExpandedStorage(ref frame, ref reference)

            let levels = expect Ktx2Levels.parse(data)
            let metadata = data[until levels.metadataSize]
            let stored = levels.range(0)
            let level = data[stored.offset until stored.offset + stored.size]
            let decoded = expect levels.decodeLevel(metadata, 0, level, {blockPlacement: .Auto})
            assertExpandedStorage(ref decoded, ref reference)

            let blocks = expect levels.readCompressedLevel(metadata, 0, level, {blockPlacement: .Gpu})
            Swag.require(blocks.data() == payload.toSlice() and blocks.isTopDown() == topDown)
            let owned = expect blocks.decode(.Cpu)
            assertExpandedStorage(ref owned, ref reference)

            let probe = expect Image.decode("blocks.ktx2", data, {decodePixels: false, blockPlacement: .Gpu})
            Swag.require(probe.width == 7 and probe.height == 5 and not probe.pixels.count)
        }
    }
}

#test
{
    let payload = bcPlacementPayload(.BC3, 7, 5)
    let fixture = ktx2BcFixture(143, payload.toSlice(), width: 7, height: 5)
    let bytes = fixture.toArray()
    let data = bytes.toSlice()

    var error: Swag.Error
    discard catch Image.decode("blocks.ktx2", data, {blockPlacement: .Gpu}) into error
    Swag.require(error.value() is ImageProcessingError)

    var reader = expect ImageReader.decode("blocks.ktx2", data, {blockPlacement: .Gpu})
    let blocks = expect reader.readCompressedTexture(0)
    Swag.require(blocks.format == .BC6HUnsigned and blocks.data() == payload.toSlice())
    error = {}
    discard catch blocks.decode(.Gpu) into error
    Swag.require(error.value() is ImageProcessingError)
    Swag.require(blocks.data() == payload.toSlice())

    error = {}
    discard catch Image.decode("blocks.ktx2", data[until data.count - 1], {blockPlacement: .Gpu}) into error
    Swag.require(error.value() is InvalidFormatError)
}

#test
{
    let empty: CompressedTextureSource
    var error: Swag.Error
    discard catch empty.decode(.Gpu) into error
    Swag.require(error.value() is InvalidFormatError)
    error = {}
    discard catch empty.decode() into error
    Swag.require(error.value() is InvalidFormatError)

    let bytes = expect File.readAllBytes(getTestFixturePath("flighthelmet-rubberwood-basecolor.ktx2"))
    let info = expect Image.decode("basis.ktx2", bytes.toSlice(), {blockPlacement: .Gpu, decodePixels: false})
    Swag.require(info.width > 0 and not info.pixels.count)
    error = {}
    discard catch Image.decode("basis.ktx2", bytes.toSlice(), {blockPlacement: .Gpu}) into error
    Swag.require(error.value() is ImageProcessingError)
}
