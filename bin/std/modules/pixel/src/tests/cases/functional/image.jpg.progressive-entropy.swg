#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    // This single-component scan has 34,181 blocks with no AC coefficients.
    // Its trailing end-of-band run must be split at the 32,767-block limit.
    const Width  = 2049
    const Height = 1057
    var image = Image.create(Width, Height, .Gray8)
    image.fill(Color.fromRgb(192, 192, 192))
    let sequential  = expect image.encodeToBytes("uniform-gray.jpg", Jpg.EncodeOptions{quality: 100})
    let progressive = expect image.encodeToBytes("uniform-gray.jpg", Jpg.EncodeOptions{quality: 100, progressive: true})
    let options     = DecodeOptions{keepJpegGrayscale: true}
    let first       = expect Image.decode("uniform-gray.jpg", sequential.toSlice(), options)
    let second      = expect Image.decode("uniform-gray.jpg", progressive.toSlice(), options)
    Swag.require(progressive.count < sequential.count / 2)
    Swag.require(first.width == second.width and first.height == second.height)
    Swag.require(Slice.equals(first.pixels.toSlice(), second.pixels.toSlice()))
}

#test
{
    // Skewed frequencies produce a tree longer than the JPEG sixteen-bit limit.
    var frequencies: [256] u32
    for i in 22
    {
        let symbol = (i / 10) * 16 + (i % 10) + 1
        frequencies[symbol] = 1_u32 << i
    }

    var table: Jpg.ProgressiveHuffmanTable
    Jpg.Encoder.buildProgressiveHuffman!{true}(ref table, frequencies)
    Swag.require(table.size == 22 and table.counts[15] != 0)
    var occupied: u32
    for i in 16
    {
        occupied += cast(u32, table.counts[i]) << (15 - i)
    }

    Swag.require(occupied < (1_u32 << 16))
    for i in 256 where frequencies[i]
    {
        Swag.require(table.codes[i] != 0)
    }
}
