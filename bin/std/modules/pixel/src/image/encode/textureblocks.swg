#global namespace TextureBlocks

using Core, Core.Math

// Writes the blocks of an RGBA8 image into `output`, the first row of blocks at the top of
// the image: [[Pixel.Image]] rows are stored bottom first, so block row zero reads the last rows.
// Texels past the right or bottom edge repeat the last column or row. Runs of `RunBlocks` blocks
// are encoded in parallel.
func encodeBlocks!{FORMAT: CompressedTextureFormat, BLUE: bool = false}(image: *const Image, output: [..] u8)
{
    const RunBlocks  = 64_u64
    const BlockBytes = (FORMAT == .BC1 or FORMAT == .BC4) ? 8_u64 : 16_u64
    let width   = cast(u64, image.width)
    let height  = cast(u64, image.height)
    let columns = (width + 3) / 4
    let rows    = (height + 3) / 4
    let stride  = cast(u64, image.rowStride)
    let pixels  = image.pixels.toSlice()
    let count   = columns * rows
    var blocks  = output
    parallel for |pixels, ref blocks, width, height, columns, stride, count| run in (count + RunBlocks - 1) / RunBlocks
    {
        var texels, previous: [16] u32
        for block in run * RunBlocks until Math.min(run * RunBlocks + RunBlocks, count)
        {
            let row    = block / columns
            let column = block % columns
            for y in 4
            {
                let top    = Math.min(row * 4 + y, height - 1)
                let source = cast([*] const u32, pixels.buffer + (height - 1 - top) * stride)
                if column * 4 + 4 <= width
                {
                    Simd.store(texels.buffer + y * 4, Simd.load(source + column * 4))
                    continue
                }

                for x in 4
                {
                    texels[y * 4 + x] = source[Math.min(column * 4 + x, width - 1)]
                }
            }

            let target = blocks.buffer + block * BlockBytes
            #static if FORMAT == .BC1
            {
                encodeBc1Block(texels, target)
            }
            else if FORMAT == .BC4
            {
                encodeBc4Block!{0}(texels, target)
            }
            else if FORMAT == .BC5
            {
                encodeBc4Block!{0}(texels, target)
                encodeBc4Block!{8}(texels, target + 8)
                #static if BLUE
                {
                    encodeBc4Block!{16}(texels, blocks.buffer + count * 16 + block * 8)
                }
            }
            else
            {
                // Repeated rows and tiles can share the previous BC7 fit. Never
                // read across runs, since another worker owns the preceding block.
                if block > run * RunBlocks and
                   texels[0] == previous[0] and
                   Memory.compare(ref texels, ref previous, #sizeof(texels)) == 0
                {
                    Memory.copy(target, target - BlockBytes, BlockBytes)
                    continue
                }

                previous = texels
                encodeBc7Block(texels, target)
            }
        }
    }
}
