using Swag, Core

private const LosslessCrc = 1758714424_u32
private const LossyCrc    = 1213111530_u32

// Several workers share pictures of this size, whose dimensions leave a partial tile, a partial
// macroblock, and a partial vector at the edges. Pillow 13.0.0 wrote the files. The checksums come
// from the serial decoder.
#test
{
    for name, index in ["rows.lossless.webp", "rows.lossy-with-alpha.webp"]
    {
        let image = expect Image.load(getTestFixturePath(name))
        Swag.require(image.width == 1031 and image.height == 263 and image.pixelFormat == .RGBA8)
        Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == (index ? LossyCrc : LosslessCrc))
    }
}

// Decoders that occupy every worker still advance, because none of them waits for a stage that
// did not start.
#test
{
    let lossless = expect File.readAllBytes(getTestFixturePath("rows.lossless.webp"))
    let lossy    = expect File.readAllBytes(getTestFixturePath("rows.lossy-with-alpha.webp"))
    let sources  = [lossless.toSlice(), lossy.toSlice()]
    var checksums: [24] u32
    expect parallel for |sources, ref checksums| i in 24
    {
        let image = try Image.decode("rows.webp", sources[i & 1])
        checksums[i] = Hash.Crc32.compute(image.pixels.toSlice())
    }

    for checksum, i in checksums
    {
        Swag.require(checksum == (i & 1 ? LossyCrc : LosslessCrc))
    }
}
