#global namespace TextureBlocks

using Core, Core.Math

// Writes the blocks of an RGBA8 image into `output`, the first row of blocks at the top of
// the image: [[Pixel.Image]] rows are stored bottom first, so block row zero reads the last rows.
// Texels past the right or bottom edge repeat the last column or row. Runs of `RunBlocks` blocks
// are encoded in parallel.
func encodeBlocks!{FORMAT: CompressedTextureFormat, BLUE: bool = false, MEASURE: bool = false}(image: *const Image, output: [..] u8, error: maybe *Bc1Error = null)
{
    const RunBlocks  = 64_u64
    const BlockBytes = (FORMAT == .BC1 or FORMAT == .BC4) ? 8_u64 : 16_u64
    let width   = cast(u64, image.width)
    let height  = cast(u64, image.height)
    let columns = (width + 3) / 4
    let rows    = (height + 3) / 4
    let stride  = cast(u64, image.rowStride)
    let pixels  = image.pixels.storage()
    let count   = columns * rows
    let runs    = (count + RunBlocks - 1) / RunBlocks
    let blocks  = output.buffer
    var errors: Array!{Bc1Error}
    #static if MEASURE
    {
        errors.resize(runs)
    }

    let runErrors = errors.storage()
    parallel for |pixels, blocks, width, height, columns, stride, count, runErrors| run in runs
    {
        var texels, previous: [16] u32
        var measured:         Bc1Error
        for block in run * RunBlocks until Math.min(run * RunBlocks + RunBlocks, count)
        {
            let row    = block / columns
            let column = block % columns
            for y in 4
            {
                let top    = Math.min(row * 4 + y, height - 1)
                let source = cast([*] const u32, pixels + (height - 1 - top) * stride)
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

            let target = blocks + block * BlockBytes
            #static if FORMAT == .BC1
            {
                #static if MEASURE
                {
                    encodeBc1Block!{true}(texels, target, ref measured, Math.min(4, width - column * 4), Math.min(4, height - row * 4))
                }
                else
                {
                    encodeBc1Block!{false}(texels, target, ref measured, 4, 4)
                }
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
                    encodeBc4Block!{16}(texels, blocks + count * 16 + block * 8)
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

        #static if MEASURE
        {
            runErrors[run] = measured
        }
    }

    #static if MEASURE
    {
        let total = unwrap error
        for measured in errors
        {
            total.maxChannelError = Math.max(total.maxChannelError, measured.maxChannelError)
            total.squaredError    += measured.squaredError
        }
    }
}
