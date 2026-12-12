#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// Returns a legacy DDS file of one level with `blocks` under the four-character code `fourCc`.
func topDownDds(fourCc: u32, width, height: u32, blocks: [..] const u8)->Array!{u8}
{
    var header: [32] u32
    header[0]  = 0x20534444
    header[1]  = 124
    header[2]  = 0x00081007
    header[3]  = height
    header[4]  = width
    header[5]  = cast(u32, blocks.count)
    header[19] = 32
    header[20] = 4
    header[21] = fourCc
    header[27] = 0x1000

    var result: #returntype
    result.add(Swag.makeSlice(cast([*] const u8, header.buffer), 128))
    result.add(blocks)
    return result
}

// BC1 to BC5 blocks of whole block rows come out bottom-up and turn back to the file's
// top-down order, decoding to the same pixels either way; blocks that cannot turn say so.
#test
{
    const Codes:  [5] u32 = [0x31545844, 0x33545844, 0x35545844, 0x31495441, 0x32495441]
    const Sizes:  [5] u64 = [8, 16, 16, 8, 16]
    const Format: [5] CompressedTextureFormat = [.BC1, .BC2, .BC3, .BC4, .BC5]
    for index in 5
    {
        var blocks: Array!{u8}
        blocks.resize(Sizes[index] * 2 * 3)
        for i in blocks.count
        {
            blocks[i] = cast #wrap(u8, i * 37 + index * 11 + 5)
        }

        let file   = topDownDds(Codes[index], 8, 12, blocks.toSlice())
        var reader = expect ImageReader.decode("blocks.dds", file.toSlice())
        var source = expect reader.readCompressedTexture(0)
        Swag.require(source.format == Format[index] and not source.isTopDown())
        Swag.require(not Slice.equals(source.data(), blocks.toSlice()))
        let bottomUp = expect source.decode()

        Swag.require(source.turnTopDown() and source.isTopDown())
        Swag.require(Slice.equals(source.data(), blocks.toSlice()))
        let topDown = expect source.decode()
        Swag.require(Slice.equals(topDown.pixels.toSlice(), bottomUp.pixels.toSlice()))
        Swag.require(source.turnTopDown())
    }

    // A partial last row of blocks keeps the file's order from the start.
    var blocks: Array!{u8}
    blocks.resize(8 * 2 * 2)
    let file   = topDownDds(0x31545844, 8, 6, blocks.toSlice())
    var reader = expect ImageReader.decode("partial.dds", file.toSlice())
    var source = expect reader.readCompressedTexture(0)
    Swag.require(source.isTopDown() and source.turnTopDown())
}
