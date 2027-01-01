#global #[Swag.StrictSafety]
#global namespace TextureBlocks

using Core, Core.Math

// Writes the blocks of an image into `output`, the first row of blocks at the top of
// the image: [[Pixel.Image]] rows are stored bottom first, so block row zero reads the last rows.
// Texels past the right or bottom edge repeat the last column or row. Runs of `RunBlocks` blocks
// are encoded in parallel. With `BLUE`, `blue` receives the BC4 blocks of the third channel.
func encodeBlocks!{FORMAT: CompressedTextureFormat, BLUE: bool = false, MEASURE: bool = false, STEP: u64 = 4}(image: *const Image, output: [..] u8, error: maybe *Bc1Error = null, blue: [..] u8 = [])
    where lends blue
    where lends output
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
    let runs    = (count + RunBlocks - 1) / RunBlocks
    let blocks  = Swag.partsOf(output[until count * BlockBytes], RunBlocks * BlockBytes)
    let blues   = Swag.partsOf(blue, RunBlocks * 8)
    var errors: Array!{Bc1Error}
    #static if MEASURE
    {
        errors.resize(runs)
    }

    let runErrors = errors.toSlice()
    let grid      = {pixels: cast([..] const u8, pixels), width: width, height: height, columns: columns, stride: stride}
    parallel for |const grid, const blocks, const blues, runErrors| run in blocks.count()
    {
        let pixels   = grid.pixels
        let width    = grid.width
        let height   = grid.height
        let columns  = grid.columns
        let stride   = grid.stride
        let bytes    = blocks[run]
        let firstRun = run * RunBlocks
        #static if BLUE
        {
            let tints = blues[run]
        }

        #static if STEP == 4 and (FORMAT == .BC4 or FORMAT == .BC5)
        {
            // A run entirely inside a row of complete blocks shares all
            // four row offsets. The general path handles edges and wraps.
            let row    = firstRun / columns
            let column = firstRun % columns
            let length = bytes.count / BlockBytes
            if (column + length) * 4 <= width and (row + 1) * 4 <= height
            {
                let start = (height - 1 - row * 4) * stride + column * 16
                #static if BLUE
                {
                    encodeRgbaRun!{FORMAT, true}(pixels, start, stride, bytes, tints)
                }
                else
                {
                    encodeRgbaRun!{FORMAT, false}(pixels, start, stride, bytes, [])
                }
                continue
            }
        }

        var texels, previous: [16] u32
        var measured:         Bc1Error
        for block in firstRun until firstRun + bytes.count / BlockBytes
        {
            let row    = block / columns
            let column = block % columns
            for y in 4_u32
            {
                let top    = Math.min(row * 4 + y, height - 1)
                let source = pixels[(height - 1 - top) * stride to][until width * STEP]
                let start = column * 4 * STEP
                #static if STEP == 3
                {
                    // The shuffle consumes twelve bytes. Only load a full
                    // vector if its four unused bytes still belong to the row.
                    if start + 16 <= source.count
                    {
                        const Channels: Simd.U8x16 = [0, 1, 2, 128, 3, 4, 5, 128, 6, 7, 8, 128, 9, 10, 11, 128]
                        let rgb = Slice.loadAt!{Simd.U8x16}(source, start)
                        Slice.storeAt(texels[0 to], y * 4, cast #bit(Simd.U32x4, Simd.shuffle(rgb, Channels)))
                        continue
                    }
                }
                else if STEP == 1
                {
                    if start + 4 <= source.count
                    {
                        let gray = Simd.splat(Slice.loadAt!{u32}(source, start))
                        const Repeat: Simd.U8x16 = [0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3]
                        let values = Simd.shuffle(cast #bit(Simd.U8x16, gray), Repeat)
                        Slice.storeAt(texels[0 to], y * 4, cast #bit(Simd.U32x4, values))
                        continue
                    }
                }
                else
                {
                    if start + 16 <= source.count
                    {
                        Slice.storeAt(texels[0 to], y * 4, Slice.loadAt!{Simd.U32x4}(source, start))
                        continue
                    }
                }

                for x in 4_u32
                {
                    let at = Math.min(column * 4 + x, width - 1) * STEP
                    #static if STEP == 3
                    {
                        texels[y * 4 + x] = cast(u32, source[at]) | (cast(u32, source[at + 1]) << 8) | (cast(u32, source[at + 2]) << 16)
                    }
                    else if STEP == 1
                    {
                        texels[y * 4 + x] = cast(u32, source[at]) * 0x01010101
                    }
                    else
                    {
                        texels[y * 4 + x] = Slice.loadAt!{u32}(source, at)
                    }
                }
            }

            let target = bytes[(block - firstRun) * BlockBytes until (block - firstRun + 1) * BlockBytes]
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
                encodeBc4Block!{8}(texels, target[8 to])
                #static if BLUE
                {
                    encodeBc4Block!{16}(texels, tints[(block - firstRun) * 8 until (block - firstRun + 1) * 8])
                }
            }
            else
            {
                // Repeated rows and tiles can share the previous BC7 fit. Never
                // read across runs, since another worker owns the preceding block.
                if block > firstRun and
                   texels[0] == previous[0] and
                   Slice.equals(texels, previous)
                {
                    Slice.copy(target, bytes[(block - firstRun - 1) * BlockBytes until (block - firstRun) * BlockBytes])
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

// Group the four red and four green samples of each row before joining
// rows. BC5 shares the loads and shuffles between its two planes.
private func encodeRgbaRun!{FORMAT: CompressedTextureFormat, BLUE: bool}(pixels: [..] const u8, start, stride: u64, bytes, blue: [..] u8)
{
    using Simd
    const BlockBytes = FORMAT == .BC4 ? 8_u64 : 16_u64
    const Channels: U8x16 = [0, 4, 8, 12, 1, 5, 9, 13, 2, 6, 10, 14, 3, 7, 11, 15]
    for i in bytes.count / BlockBytes
    {
        let at = start + i * 16
        let a = cast #bit(U32x4, shuffle(Slice.loadAt!{U8x16}(pixels, at), Channels))
        let b = cast #bit(U32x4, shuffle(Slice.loadAt!{U8x16}(pixels, at - stride), Channels))
        let c = cast #bit(U32x4, shuffle(Slice.loadAt!{U8x16}(pixels, at - stride * 2), Channels))
        let d = cast #bit(U32x4, shuffle(Slice.loadAt!{U8x16}(pixels, at - stride * 3), Channels))
        let top    = cast #bit(U64x2, interleaveLow(a, b))
        let bottom = cast #bit(U64x2, interleaveLow(c, d))
        let target = bytes[i * BlockBytes until (i + 1) * BlockBytes]
        encodeBc4Samples(cast #bit(U8x16, interleaveLow(top, bottom)), target)
        #static if FORMAT == .BC5
        {
            encodeBc4Samples(cast #bit(U8x16, interleaveHigh(top, bottom)), target[8 to])
            #static if BLUE
            {
                let topBlue    = cast #bit(U64x2, interleaveHigh(a, b))
                let bottomBlue = cast #bit(U64x2, interleaveHigh(c, d))
                encodeBc4Samples(cast #bit(U8x16, interleaveLow(topBlue, bottomBlue)), blue[i * 8 until (i + 1) * 8])
            }
        }
    }
}
