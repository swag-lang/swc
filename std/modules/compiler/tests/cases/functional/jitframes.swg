#global #[Swag.StrictSafety]
#global private

// Windows leaves the functions of a program in memory with a table, which counts from the start of the code.
#test
{
    var b: IrBuilder
    let index = b.begin("leaf", .I64, [IrType.I64])
    b.ret(.I64, 0)
    discard b.begin("caller", .I64, [IrType.I64])
    b.ret(.I64, b.binary(.Add, .I64, b.call(.Call, .I64, index, [0_u32]), 0))

    let known = expect JitImage.make(ref b.module, {}, X64.abiOf(.SystemV))
    Swag.require(known.frameCount == 0)

    let image = expect JitImage.make(ref b.module, {}, X64.abiOf(.Windows))
    Swag.require(image.frameCount == 1)

    let poolStart     = image.layout.pool
    let poolByteCount = image.pool.count * 8
    Swag.require(image.frames >= poolStart)
    let entryOffset = image.frames - poolStart
    Swag.require(entryOffset <= poolByteCount)
    Swag.require(#sizeof(Pe.UnwindEntry) <= poolByteCount - entryOffset)
    Swag.require(entryOffset % #alignof(Pe.UnwindEntry) == 0)

    var entry: Pe.UnwindEntry
    var version: u8
    #[Swag.Trusted("The checked pool offsets address one aligned unwind entry and its version byte")]
    {
        let pool = cast([*] const u8, image.pool.storage())
        entry = deref cast(*const Pe.UnwindEntry, pool + entryOffset)

        let info = entry.info
        Swag.require(info >= poolStart)
        let infoOffset = info - poolStart
        Swag.require(infoOffset % 4 == 0 and infoOffset < poolByteCount)
        version = pool[infoOffset]
    }

    Swag.require(entry.start >= image.first and entry.start < entry.end and entry.end <= image.end)
    Swag.require(entry.info == image.frames + #sizeof(Pe.UnwindEntry) and entry.info % 4 == 0)
    Swag.require(version == 1)
}
