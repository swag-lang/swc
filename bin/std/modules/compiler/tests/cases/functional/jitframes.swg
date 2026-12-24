#global private

using Core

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
    Swag.require(image.frames >= image.layout.pool and image.frames < image.layout.pool + image.pool.count * 8)
    let entry = cast([*] const Pe.UnwindEntry, cast([*] const u8, image.pool.storage()) + (image.frames - image.layout.pool))
    Swag.require(entry[0].start >= image.first and entry[0].start < entry[0].end and entry[0].end <= image.end)

    // Its description follows, on four bytes, and starts with its version.
    let info = entry[0].info
    Swag.require(info == image.frames + #sizeof(Pe.UnwindEntry) and info % 4 == 0)
    Swag.require((cast([*] const u8, image.pool.storage()) + (info - image.layout.pool))[0] == 1)
}
