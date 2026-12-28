#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

func compareBlockHardware(name: string, bytes: [..] const u8) fail
    where waits
{
    let cpu = try Image.decode(name, bytes, {blockPlacement: .Cpu})
    let gpu = try Image.decode(name, bytes, {blockPlacement: .Gpu})
    assertExpandedStorage(ref gpu, ref cpu)

    var reader = try ImageReader.decode(name, bytes, {blockPlacement: .Gpu})
    let frame = try reader.read(0)
    assertExpandedStorage(ref frame, ref cpu)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    for format, index in BcPlacementFormats
    {
        let payload = bcPlacementPayload(format, 7, 5)
        for topDown in [false, true]
        {
            let ktx = ktxBcPlacementFixture(BcKtxFormats[index], 7, 5, payload.toSlice(), topDown, bigEndian: not topDown)
            expect compareBlockHardware("blocks.ktx", ktx.toSlice())
            let pvr = pvrBcPlacementFixture(BcPvrFormats[index], 7, 5, payload.toSlice(), topDown,
                                            premultiplied: format == .BC2 or format == .BC3)
            expect compareBlockHardware("blocks.pvr", pvr.toSlice())

            if index < 3
            {
                const LegacyFormats = [0x20_u32, 0x21, 0x23]
                let legacy = legacyPvrBcPlacementFixture(LegacyFormats[index], 7, 5, payload.toSlice(), topDown)
                expect compareBlockHardware("legacy.pvr", legacy.toSlice())
            }
        }
    }
}
