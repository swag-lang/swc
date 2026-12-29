#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux

using Swag, Core

// Positional reads preserve both byte order and the shared descriptor's cursor.
#[Swag.TestTag("stress")]
#test
{
    const BlockSize = 64_u64 * 1024
    const Blocks    = 145_u64
    const Start     = 37_u64
    var original: Array!{u8}
    original.resize(Blocks * BlockSize + 13)
    for block in Blocks
    {
        Slice.fill(original.toSlice()[block * BlockSize until (block + 1) * BlockSize], cast(u8, block))
    }

    Slice.fill(original.toSlice()[Blocks * BlockSize to], 237_u8)

    let path = fontTempPath("font-range", "bin")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, original.toSlice())
    var stream = expect File.openRead(path)
    expect stream.seek(.Begin, 11)

    var destination: Array!{u8}
    destination.resize(original.count)
    let complete = expect readParallelFontRange(ref stream, 0, destination.toSlice(), 4)
    Swag.require(complete.ok and complete.count == original.count)
    Swag.require(Slice.equals(original.toSlice(), destination.toSlice()))

    let partial = expect readParallelFontRange(ref stream, Start, destination.toSlice(), 4)
    Swag.require(partial.ok and partial.count == original.count - Start)
    Swag.require(Slice.equals(original.toSlice()[Start to], destination.toSlice()[0 until partial.count]))
    destination.resize(original.count + 101)
    let short = expect readParallelFontRange(ref stream, 0, destination.toSlice(), 4)
    Swag.require(short.ok and short.count == original.count)
    Swag.require(Slice.equals(original.toSlice(), destination.toSlice()[0 until short.count]))
    Swag.require(expect stream.position() == 11)

    let snapshot = expect FontSource.loadFile(path)
    Swag.require(Slice.equals(original.toSlice(), snapshot.bytes()))
}
