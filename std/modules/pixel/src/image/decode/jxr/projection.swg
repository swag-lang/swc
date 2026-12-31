//! JPEG XR direct spatial projection into a bounded tile of pixels.
#global #[Swag.StrictSafety]
#global namespace Jxr

using Swag, Core, Core.Errors

// How the samples of a frame without overlap go directly to the pixels.
internal struct SpatialProjection
{
    channels:       u8
    wide, bottomUp: bool
}

internal impl SpatialProjection
{
    mtd const pixelSize()->u64 => .channels * (.wide ? 2_u64 : 1_u64)
}

#[Swag.Inline]
private func projectSample!{Sample}(value, round: s64, shift: u32)->Sample
{
    const Maximum = #sizeof(Sample) == 2 ? 65535_s64 : 255_s64
    const Offset  = (Maximum + 1) / 2
    return cast(Sample, Math.clamp(((value + round) >> shift) + Offset, 0_s64, Maximum))
}

// Writes the macroblock at `left` and `top`, counted from the tile, into the pixels of its visible part.
internal func projectMacroblock!{Sample, Channels: u32, Bilevel: bool = false}(stream: *const StreamHeader, target: *const SpatialProjection, pixels: *const ([Channels][256]s64), output: Swag.Tile!{u8}, left, top: u64)
{
    const Round = #sizeof(Sample) == 2 or Bilevel ? 4_s64 : 3_s64
    const Size  = #sizeof(Sample) * Channels
    let first    = left * 16 * Size
    let right    = Math.min(output.width() / Size - left * 16, 16_u64)
    let height   = output.count()
    let bottom   = Math.min(height - top * 16, 16_u64)
    let shift    = stream.primary.scaled ? 3_u32 : 0_u32
    let rounding = stream.primary.scaled ? Round : 0_s64
    #static if Bilevel
    {
        let inverted = stream.depth == .BilevelInverted
    }

    #static if Channels == 3 and Sample == u8
    {
        let useVectors = cast(u64, stream.width) * stream.height >= MinimumVectorPixels
    }

    for row in bottom
    {
        let line = top * 16 + row
        let dest = output[target.bottomUp ? height - 1 - line : line][first until first + right * Size]
        let luma = (deref pixels)[0][row * 16 until row * 16 + 16]
        #static if Channels == 1
        {
            for col in right
            {
                #static if Bilevel
                {
                    let positive = ((luma[col] + rounding) >> shift) > 0
                    dest[col] = positive != inverted ? 255 : 0
                }
                else
                {
                    Slice.storeAt(dest, col * Size, projectSample!{Sample}(luma[col], rounding, shift))
                }
            }
        }
        else
        {
            let one = (deref pixels)[1][row * 16 until row * 16 + 16]
            let two = (deref pixels)[2][row * 16 until row * 16 + 16]
            var start: u64
            #static if Sample == u8
            {
                while useVectors and
                      start + 4 <= right and
                      projectFourRgb8(dest[start * 3 until start * 3 + 12], luma[start until start + 4], one[start until start + 4], two[start until start + 4], stream.primary.scaled)
                {
                    start += 4
                }
            }

            for col in start until right
            {
                let c1    = one[col]
                let c2    = two[col]
                let green = luma[col] - ((-c1) >> 1)
                let red   = green - c1 - ((c2 + 1) >> 1)
                Slice.storeAt(dest, col * Size, [projectSample!{Sample}(red, rounding, shift), projectSample!{Sample}(green, rounding, shift), projectSample!{Sample}(red + c2, rounding, shift)])
            }
        }
    }
}

internal func projectGrayAlphaMacroblock!{Sample}(stream: *const StreamHeader, target: *const SpatialProjection, gray, opacity: *const ([256]s64), output: Swag.Tile!{u8}, left, top: u64)
{
    const Size = #sizeof(Sample) * 4
    let first  = left * 16 * Size
    let right  = Math.min(output.width() / Size - left * 16, 16_u64)
    let height = output.count()
    let bottom = Math.min(height - top * 16, 16_u64)
    let bias   = Sample == u8 and stream.alpha.scaled ? 1_s64 : 0_s64
    let vector = Sample == u8 or (not stream.primary.sampleShift and not stream.alpha.sampleShift)
    for row in bottom
    {
        let line   = top * 16 + row
        let dest   = output[target.bottomUp ? height - 1 - line : line][first until first + right * Size]
        let grays  = (deref gray)[row * 16 until row * 16 + 16]
        let alphas = (deref opacity)[row * 16 until row * 16 + 16]
        var start: u64
        while vector and
              start + 4 <= right and
              projectFourGrayAlpha!{Sample}(dest[start * Size until (start + 4) * Size], grays[start until start + 4], alphas[start until start + 4], stream.primary.scaled, stream.alpha.scaled, bias)
        {
            start += 4
        }

        for column in start until right
        {
            #static if Sample == u16
            {
                let value = sampleWord(grays[column], stream.primary.sampleShift, stream.primary.scaled)
                let alpha = sampleWord(alphas[column], stream.alpha.sampleShift, stream.alpha.scaled)
            }
            else
            {
                let value = sampleByte(grays[column], stream.primary.scaled)
                let alpha = sampleByte(alphas[column] + bias, stream.alpha.scaled)
            }

            Slice.storeAt(dest, column * Size, [value, value, value, alpha])
        }
    }
}
