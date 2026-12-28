#global internal

using Core

func clippedEtc1sPlacementFixture()->Array!{u8} fail
{
    var file = try File.readAllBytes(getTestFixturePath("ktxsoftware-alpha-simple-basislz.ktx2"))
    let bytes = file.toSlice()
    let orientationAt = Math.readLittleEndian!{u32}(bytes, 56)

    // The smaller image still contains the original 2x2 array of blocks.
    Math.writeLittleEndian(bytes, 20, 7_u32)
    Math.writeLittleEndian(bytes, 24, 5_u32)
    Math.writeLittleEndian(bytes, 60, 24_u32)
    Math.writeLittleEndian(bytes, orientationAt, 18_u32)
    Slice.copy(bytes[orientationAt + 4 until orientationAt + 18], "KTXorientation")
    Slice.copy(bytes[orientationAt + 18 until orientationAt + 24], [0_u8, 'r', 'u', 0, 0, 0])
    return file
}

func verifyEtc1sPrepared(device: Gpu.IDevice, data: [..] const u8, topDown: bool) fail
    where waits
{
    var reader = try ImageReader.decode("basis.ktx2", data, {blockPlacement: .Cpu})
    for index in reader.info.frames.count
    {
        let level = reader.info.frames[index].level
        let expected = try reader.read(cast(u32, index))
        let decoded = try Basisu.decodeKtx2(data, {blockPlacement: .Gpu}, level, 0, topDown)
        Swag.require(not decoded.image.pixels.count and decoded.prepared.words.count > 0)

        var image = Image.create(decoded.image.width, decoded.image.height, .RGBA8)
        try Basisu.synthesizeEtc1sGpu(ref image, ref decoded.prepared, device)
        assertExpandedStorage(ref image, ref expected)
    }
}

func verifyEtc1sPlacementDevice(device: Gpu.IDevice) fail
    where waits
{
    for name in ["flighthelmet-rubberwood-basecolor.ktx2", "ktxsoftware-alpha-simple-basislz.ktx2"]
    {
        let file = try File.readAllBytes(getTestFixturePath(name))
        try verifyEtc1sPrepared(device, file.toSlice(), true)
    }

    let clipped = try clippedEtc1sPlacementFixture()
    try verifyEtc1sPrepared(device, clipped.toSlice(), false)
}
