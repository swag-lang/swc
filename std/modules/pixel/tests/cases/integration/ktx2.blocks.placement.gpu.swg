#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    const VulkanFormats = [131_u32, 135, 137, 139, 141]
    for format, index in BcPlacementFormats
    {
        let payload = bcPlacementPayload(format, 7, 5)
        for topDown in [false, true]
        {
            let fixture = ktx2BcFixture(VulkanFormats[index], payload.toSlice(), width: 7, height: 5, topDown: topDown)
            let bytes = fixture.toArray()
            let data = bytes.toSlice()
            let cpu = expect Image.decode("blocks.ktx2", data, {blockPlacement: .Cpu})
            let actual = expect Image.decode("blocks.ktx2", data, {blockPlacement: .Gpu})
            assertExpandedStorage(ref actual, ref cpu)

            var reader = expect ImageReader.decode("blocks.ktx2", data, {blockPlacement: .Gpu})
            let frame = expect reader.read(0)
            assertExpandedStorage(ref frame, ref cpu)

            let levels = expect Ktx2Levels.parse(data)
            let metadata = data[until levels.metadataSize]
            let stored = levels.range(0)
            let level = data[stored.offset until stored.offset + stored.size]
            let streamed = expect levels.decodeLevel(metadata, 0, level, {blockPlacement: .Gpu})
            assertExpandedStorage(ref streamed, ref cpu)

            let blocks = expect levels.readCompressedLevel(metadata, 0, level, {blockPlacement: .Gpu})
            let cpuOwned = expect blocks.decode()
            let gpuOwned = expect blocks.decode(.Gpu)
            assertExpandedStorage(ref gpuOwned, ref cpuOwned)
        }
    }
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let payload = bcPlacementPayload(.BC3, 7, 5)
    let compressed = Compress.Zstd.compress(payload.toSlice())
    let fixture = ktx2BcFixture(137, compressed.toSlice(), true, 2, 7, 5, false, payload.count)
    let bytes = fixture.toArray()
    let data = bytes.toSlice()
    let cpu = expect Image.decode("compressed.ktx2", data, {blockPlacement: .Cpu})
    let gpu = expect Image.decode("compressed.ktx2", data, {blockPlacement: .Gpu})
    assertExpandedStorage(ref gpu, ref cpu)

    let levels = expect Ktx2Levels.parse(data)
    let metadata = data[until levels.metadataSize]
    let stored = levels.range(0)
    let level = data[stored.offset until stored.offset + stored.size]
    let streamed = expect levels.decodeLevel(metadata, 0, level, {blockPlacement: .Gpu})
    assertExpandedStorage(ref streamed, ref cpu)
}
