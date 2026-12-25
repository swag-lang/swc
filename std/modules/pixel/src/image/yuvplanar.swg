#global public

using Core, Core.Math

// Selects the matrix that converts luma and chroma samples to RGB.
enum YuvMatrix
{
    Bt601        // ITU-R BT.601, used by standard-definition video.
    Bt709        // ITU-R BT.709, used by high-definition SDR video.
    Bt2020       // ITU-R BT.2020 non-constant-luminance conversion.
    Identity     // No conversion: the planes hold green, blue and red, all at full resolution.
}

// Borrows one picture in planar YUV from whatever produced it.
//
// Luma has full resolution. Chroma can have half resolution on both axes for 4:2:0, half
// width and full height for 4:2:2, and full resolution for 4:4:4. A view owns nothing and
// stays valid only while the planes behind it do.
//
// The offsets are already applied, so a cropped picture is described by pointing the planes at
// its visible corner. A crop is stated in chroma units — a 4:2:0 one is therefore an even number
// of luma samples — which is what lets a chroma plane be addressed at the shifted coordinates.
//
// Rows run top-down: the plane pointers address the top-left visible sample, which is the order
// every codec reconstructs a picture in. [[Pixel.Image]] stores its rows the other way round, so
// a conversion into one writes them in reverse, and a renderer that samples the planes directly
// accounts for the difference itself.
struct YuvPlanarView
{
    public
    {
        luma:    [*] const u8     // Full-resolution luma of the visible corner.
        chromaB: [*] const u8     // Blue-difference chroma.
        chromaR: [*] const u8     // Red-difference chroma.

        lumaStride:   u64     // Bytes between luma rows.
        chromaStride: u64     // Bytes between chroma rows.

        width:  s32     // Visible width in luma samples.
        height: s32     // Visible height in luma samples.

        // The horizontal chroma shift. Use one for 4:2:0 or 4:2:2, and zero for 4:4:4.
        chromaShift: s32 = 1

        matrix:           YuvMatrix = .Bt601     // Matrix used when the planes are converted to RGB.
        studioRange:      bool      = true       // Whether luma uses 16..235 rather than the full 0..255 range.
        fullHeightChroma: bool     // Keeps chroma at full height when it has half width.

        // Opacity of every luma sample over the full range of 0 to 255, or null for an opaque picture.
        //
        // The colors are not multiplied by it.
        alpha:       maybe [*] const u8
        alphaStride: u64     // Bytes between opacity rows; unused without them.
    }
}

impl YuvPlanarView
{
    internal mtd const planarFormat()->PixelFormat
    {
        if not .chromaShift
        {
            return .Yuv444
        }

        return .fullHeightChroma ? .Yuv422 : .Yuv420
    }

    // Reports whether dimensions, chroma subsampling, and row strides form a supported layout.
    //
    // Plane pointers must still refer to readable storage for the described rows.
    public mtd const isValidLayout()->bool
    {
        if .width <= 0 or .height <= 0 or (.chromaShift != 0 and .chromaShift != 1)
        {
            return false
        }

        if .matrix == .Identity and .chromaShift
        {
            return false
        }

        if .alpha and .alphaStride < cast(u64, .width)
        {
            return false
        }

        let divisor     = 1_s32 << .chromaShift
        let chromaWidth = .width / divisor + (.width % divisor != 0 ? 1 : 0)
        return .lumaStride >= cast(u64, .width) and .chromaStride >= cast(u64, chromaWidth)
    }

    // Returns the width of one chroma plane, in samples.
    #[Swag.Inline]
    mtd const chromaWidth()->s32
    {
        Swag.assert(.isValidLayout(), "YUV planar view has an invalid layout")
        let divisor = 1_s32 << .chromaShift
        return .width / divisor + (.width % divisor != 0 ? 1 : 0)
    }

    // Returns the number of rows of one chroma plane.
    #[Swag.Inline]
    mtd const chromaHeight()->s32
    {
        Swag.assert(.isValidLayout(), "YUV planar view has an invalid layout")
        return .chromaShift == 0 or .fullHeightChroma ? .height : .height / 2 + .height % 2
    }

    // Converts the picture into `target`, which is created or reused as RGB8. The opacity is left out;
    // [[Pixel.YuvPlanarView.convertToImage]] keeps it.
    //
    // Subsampled chroma is linearly upsampled at luma pixel centers, matching texture sampling
    // used by hardware video renderers.
    // Bands of rows are independent, so the work fans through the scheduler when one is running.
    // A caller drawing through a renderer should not need this at all: converting a large picture
    // costs more processor time than decoding it, and a renderer converts where it draws.
    mtd const convertToRgb(target: *Image)
        where ends target
    {
        Swag.assert(.isValidLayout(), "YUV planar view has an invalid layout")
        if target.width != .width or target.height != .height or target.pixelFormat != .RGB8
        {
            deref target = Image.create(.width, .height, .RGB8)
        }

        // Group the luma rows sharing one chroma row. The scheduler batches these independent
        // bands by cost and keeps small conversions on the caller.
        let view  = me
        let band  = .chromaShift != 0 and not .fullHeightChroma ? 2_s32 : 1_s32
        let count = (cast(u64, .height) + cast(u64, band) - 1) / cast(u64, band)
        parallel for |view, target, band| group in count
        {
            let first = cast(s32, (group * cast(u64, band)))
            view.convertRowsToRgb(target, first, first + Math.min(band, view.height - first))
        }
    }

    // Converts the picture into `target`, with its opacity. The target is created or reused as straight
    // RGBA8 for a picture that has one, and as RGB8 for an opaque picture.
    mtd const convertToImage(target: *Image)
        where ends target
    {
        let alpha = .alpha
        if not alpha
        {
            .convertToRgb(target)
            return
        }

        Swag.assert(.isValidLayout(), "YUV planar view has an invalid layout")
        if target.width != .width or
           target.height != .height or
           target.pixelFormat != .RGBA8 or
           target.alphaMode != .Straight
        {
            deref target = Image.create(.width, .height, .RGBA8)
        }

        let view    = me
        let factors = .conversionFactors()
        parallel for |view, target, alpha, factors| row in cast(u64, .height)
        {
            // The colors are written at the end of the row, then spread from its start: a pixel is
            // read before anything is written over it.
            let width   = cast(u64, view.width)
            let output  = target.pixels.storage() + (cast(u64, view.height) - 1 - row) * cast(u64, target.rowStride)
            let colors  = output + width
            let opacity = (unwrap alpha) + row * view.alphaStride
            view.convertRowToRgb(colors, cast(s32, row), ref factors)
            for column in width
            {
                let red   = colors[column * 3]
                let green = colors[column * 3 + 1]
                let blue  = colors[column * 3 + 2]
                output[column * 4]     = red
                output[column * 4 + 1] = green
                output[column * 4 + 2] = blue
                output[column * 4 + 3] = opacity[column]
            }
        }
    }

    // Converts rows `firstY` until `endY` into an RGB8 `target` of the same geometry.
    //
    // The row range is half-open and must be within the image. Bands write disjoint destination
    // rows, so they run concurrently on one target.
    mtd const convertRowsToRgb(target: *Image, firstY, endY: s32)
    {
        if not .isValidLayout()
        {
            Swag.panic("YUV planar view has an invalid layout", #curlocation)
        }

        if not target.isValid() or
           target.pixelFormat != .RGB8 or
           target.width != .width or
           target.height != .height
        {
            Swag.panic("YUV conversion target must be a matching RGB8 image", #curlocation)
        }

        let targetRowBytes = cast(u64, target.width) * 3
        if targetRowBytes > Swag.S32.Max or
           target.bytesPerPixel != 3 or
           target.rowStride != cast(s32, targetRowBytes) or
           target.byteCount != targetRowBytes * cast(u64, target.height) or
           target.pixels.count != target.byteCount
        {
            Swag.panic("YUV conversion target has invalid pixel storage", #curlocation)
        }

        if firstY < 0 or endY < firstY or endY > .height
        {
            Swag.panic("YUV conversion row range is outside the image", #curlocation)
        }

        let factors = .conversionFactors()
        for y in firstY until endY
        {
            let destination = target.pixels.storage() + cast(u64, (.height - y - 1)) * cast(u64, target.rowStride)
            .convertRowToRgb(destination, y, ref factors)
        }
    }

    // Writes the packed colors of row `y`, three bytes for each pixel.
    private mtd const convertRowToRgb(destination: [*] u8, y: s32, factors: *const YuvConversionFactors)
    {
        let luma      = .luma + cast(u64, y) * .lumaStride
        let chromaRow = cast(u64, y) * .chromaStride
        if .matrix == .Identity
        {
            convertRowRgb(destination, luma, .chromaB + chromaRow, .chromaR + chromaRow, .width, .studioRange)
        }
        else if .chromaShift == 0
        {
            convertRowFullChroma(destination, luma, .chromaB + chromaRow, .chromaR + chromaRow, .width, factors)
        }
        else if .fullHeightChroma
        {
            convertRowHalfChroma!{false}(destination, luma, .chromaB, .chromaR, .width,
                                         .chromaWidth(), .height, .chromaStride, y, factors)
        }
        else
        {
            convertRowHalfChroma!{true}(destination, luma, .chromaB, .chromaR, .width,
                                        .chromaWidth(), .chromaHeight(), .chromaStride, y, factors)
        }
    }

    // Returns the fixed-point factors shared by the scalar, SIMD, CPU-renderer, and shader paths.
    internal mtd const conversionFactors()->YuvConversionFactors
        => yuvConversionFactors(.matrix, .studioRange)
}

// Expands one studio-range sample to the full range, as the luma term of a matrix does.
#[Swag.Inline]
private func expandStudio(sample: u8)->u8
    => clampYuvChannel((Math.max(cast(s32, sample) - 16, 0) * 298 + 128) >> 8)

// Interleaves one row of a picture whose planes already are green, blue and red.
private func convertRowRgb(destination: [*] u8, green, blue, red: [*] const u8, width: s32, studioRange: bool)
{
    let count = cast(u64, width)
    var at    = 0_u64
    if not studioRange
    {
        while count - at >= 16
        {
            storeYuvRgb48(destination + at * 3, Simd.load(red + at), Simd.load(green + at), Simd.load(blue + at))
            at += 16
        }
    }

    while at < count
    {
        let out = destination + at * 3
        out[0] = studioRange ? expandStudio(red[at]) : red[at]
        out[1] = studioRange ? expandStudio(green[at]) : green[at]
        out[2] = studioRange ? expandStudio(blue[at]) : blue[at]
        at     += 1
    }
}

// Converts one row whose chroma planes carry a sample per pixel.
private func convertRowFullChroma(destination: [*] u8, luma, cb, cr: [*] const u8, width: s32, factors: *const YuvConversionFactors)
{
    var out       = destination
    var y         = luma
    var at        = 0_u64
    var remaining = width
    while remaining >= 16
    {
        convertYuvRgb16Colors(out, y, Simd.load(cb + at), Simd.load(cr + at), factors)
        out       += 48
        y         += 16
        at        += 16
        remaining -= 16
    }

    while remaining > 0
    {
        let d = cast(s32, cb[at]) - 128
        let e = cast(s32, cr[at]) - 128
        storeYuvRgbPixel(out,
                         yuvLumaTerm(y[0], factors),
                         factors.redCr * e + 128,
                         factors.greenCb * d + factors.greenCr * e + 128,
                         factors.blueCb * d + 128)
        out       += 3
        y         += 1
        at        += 1
        remaining -= 1
    }
}

// Keeps the vertical interpolation unrounded for the horizontal pass.
#[Swag.Inline]
private func weightChromaRows!{Vertical: bool}(row, adjacent: [*] const u8)->Simd.U16x8
{
    let bytes  = cast #bit(Simd.U8x16, Simd.splat(cast([*] const u64, row)[0]))
    let middle = Simd.widenLow(bytes)
    #static if Vertical
    {
        let other = cast #bit(Simd.U8x16, Simd.splat(cast([*] const u64, adjacent)[0]))
        return (middle << 1) + middle + Simd.widenLow(other)
    }
    else
    {
        return middle
    }
}

// A chroma sample covers exactly two luma samples, whatever the size of the picture, so pixel
// centers lie one quarter of a chroma texel off the nearest center. Combine the passes before rounding once.
#[Swag.Inline]
private func quarterChroma!{Vertical: bool}(row, adjacent: [*] const u8, first, last: bool)->Simd.U8x16
{
    const RepeatLeft  = cast(Simd.U8x16, [0_u8, 1, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13])
    const RepeatRight = cast(Simd.U8x16, [2_u8, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 14, 15])
    const Shift       = Vertical ? 4_u32 : 2_u32
    let middle = weightChromaRows!{Vertical}(row, adjacent)
    let bytes  = cast #bit(Simd.U8x16, middle)
    let left   = first ? cast #bit(Simd.U16x8, Simd.shuffle(bytes, RepeatLeft)) : weightChromaRows!{Vertical}(row - 1, adjacent - 1)
    let right  = last ? cast #bit(Simd.U16x8, Simd.shuffle(bytes, RepeatRight)) : weightChromaRows!{Vertical}(row + 1, adjacent + 1)
    let base   = (middle << 1) + middle + (1_u16 << (Shift - 1))
    let even   = (base + left) >> Shift
    let odd    = (base + right) >> Shift
    let low    = cast #bit(Simd.S16x8, Simd.interleaveLow(even, odd))
    let high   = cast #bit(Simd.S16x8, Simd.interleaveHigh(even, odd))
    return Simd.packUnsigned(low, high)
}

// Converts one row whose chroma planes carry a sample per pair of pixels.
private func convertRowHalfChroma!{Vertical: bool}(destination: [*] u8,
                                                   luma,
                                                   cb,
                                                   cr: [*] const u8,
                                                   width,
                                                   chromaWidth,
                                                   chromaHeight: s32,
                                                   chromaStride: u64,
                                                   y: s32,
                                                   factors: *const YuvConversionFactors)
{
    let row        = Vertical ? y / 2 : y
    let adjacent   = Vertical ? Math.clamp(row + ((y & 1) ? 1 : -1), 0, chromaHeight - 1) : row
    let rowAt      = cast(u64, row) * chromaStride
    let adjacentAt = cast(u64, adjacent) * chromaStride
    var x          = 0_s32
    while width - x >= 16
    {
        // A picture of an odd width has a sample of its own for the last column.
        let column         = cast(u64, x / 2)
        let rowOffset      = rowAt + column
        let adjacentOffset = adjacentAt + column
        let first          = x == 0
        let last           = x + 16 == width
        let blue           = quarterChroma!{Vertical}(cb + rowOffset, cb + adjacentOffset, first, last)
        let red            = quarterChroma!{Vertical}(cr + rowOffset, cr + adjacentOffset, first, last)
        convertYuvRgb16Colors(destination + cast(u64, x * 3), luma + cast(u64, x), blue, red, factors)
        x += 16
    }

    while x < width
    {
        let near = x / 2
        let far  = cast(u64, Math.clamp(near + ((x & 1) ? 1 : -1), 0, chromaWidth - 1))
        let d    = quarterChromaSample!{Vertical}(cb + rowAt, cb + adjacentAt, cast(u64, near), far) - 128
        let e    = quarterChromaSample!{Vertical}(cr + rowAt, cr + adjacentAt, cast(u64, near), far) - 128
        storeYuvRgbPixel(destination + cast(u64, x * 3),
                         yuvLumaTerm(luma[cast(u64, x)], factors),
                         factors.redCr * e + 128,
                         factors.greenCb * d + factors.greenCr * e + 128,
                         factors.blueCb * d + 128)
        x += 1
    }
}

// Reconstructs one sample of [[quarterChroma]]: three quarters of the nearest one on each axis.
#[Swag.Inline]
private func quarterChromaSample!{Vertical: bool}(row, adjacent: [*] const u8, near, far: u64)->s32
{
    let middle = cast(s32, row[near]) * 3 + cast(s32, row[far])
    #static if Vertical
    {
        return (middle * 3 + cast(s32, adjacent[near]) * 3 + cast(s32, adjacent[far]) + 8) >> 4
    }
    else
    {
        return (middle + 2) >> 2
    }
}

// Public only because it is embedded in backend-owned storage; callers never construct it.
internal struct YuvConversionFactors
{
    lumaScale:  s32
    lumaOffset: s32
    redCr:      s32
    greenCb:    s32
    greenCr:    s32
    blueCb:     s32
    sideLuma:   s32 = 1       // Whether red and blue take the luma term as well.
    sideBias:   s32 = 128     // Added to red and blue: the rounding, and the center chroma was taken from.
}

// Returns the fixed-point factors shared by conversion, CPU sampling and the GPU shader.
internal func yuvConversionFactors(matrix: YuvMatrix, studioRange: bool)->YuvConversionFactors
{
    let lumaScale  = studioRange ? 298 : 256
    let lumaOffset = studioRange ? 16 : 0
    switch #complete matrix
    {
    case .Bt601:
        return studioRange ? YuvConversionFactors{lumaScale, lumaOffset, 409, -100, -208, 516} : YuvConversionFactors{lumaScale, lumaOffset, 359, -88, -183, 454}

    case .Bt709:
        return studioRange ? YuvConversionFactors{lumaScale, lumaOffset, 459, -55, -136, 541} : YuvConversionFactors{lumaScale, lumaOffset, 403, -48, -120, 475}

    case .Bt2020:
        return studioRange ? YuvConversionFactors{lumaScale, lumaOffset, 430, -48, -167, 548} : YuvConversionFactors{lumaScale, lumaOffset, 377, -42, -146, 483}

    case .Identity:
        let center = (128 - lumaOffset) * lumaScale + 128
        return YuvConversionFactors{lumaScale, lumaOffset, redCr: lumaScale, greenCb: 0, greenCr: 0, blueCb: lumaScale, sideLuma: 0, sideBias: center}
    }
}

// Returns the scaled luma term of the selected conversion.
#[Swag.Inline]
private func yuvLumaTerm(luma: u8, factors: *const YuvConversionFactors)->s32
{
    let above = cast(s32, luma) - factors.lumaOffset
    return (above & ~(above >> 31)) * factors.lumaScale
}

// Clamps one converted channel to a byte without branching.
#[Swag.Inline]
private func clampYuvChannel(value: s32)->u8
{
    let positive = value & ~(value >> 31)
    return cast(u8, ((positive | ((255 - positive) >> 31)) & 255))
}

// Stores one converted pixel from its scaled luma and the shared chroma terms.
#[Swag.Inline]
private func storeYuvRgbPixel(destination: [*] u8, c298, rTerm, gTerm, bTerm: s32)
{
    destination[0] = clampYuvChannel((c298 + rTerm) >> 8)
    destination[1] = clampYuvChannel((c298 + gTerm) >> 8)
    destination[2] = clampYuvChannel((c298 + bTerm) >> 8)
}

// Interleaves sixteen converted pixels into the 48 output bytes.
//
// Byte k of them is color k % 3 of pixel k / 3; a permutation index of 128 clears the lane, so
// the three spreads combine with plain ors.
#[Swag.Inline]
private func storeYuvRgb48(destination: [*] u8, r8, g8, b8: Simd.U8x16)
{
    const PermR0 = cast(Simd.U8x16, [0_u8, 128, 128, 1, 128, 128, 2, 128, 128, 3, 128, 128, 4, 128, 128, 5])
    const PermG0 = cast(Simd.U8x16, [128_u8, 0, 128, 128, 1, 128, 128, 2, 128, 128, 3, 128, 128, 4, 128, 128])
    const PermB0 = cast(Simd.U8x16, [128_u8, 128, 0, 128, 128, 1, 128, 128, 2, 128, 128, 3, 128, 128, 4, 128])
    const PermR1 = cast(Simd.U8x16, [128_u8, 128, 6, 128, 128, 7, 128, 128, 8, 128, 128, 9, 128, 128, 10, 128])
    const PermG1 = cast(Simd.U8x16, [5_u8, 128, 128, 6, 128, 128, 7, 128, 128, 8, 128, 128, 9, 128, 128, 10])
    const PermB1 = cast(Simd.U8x16, [128_u8, 5, 128, 128, 6, 128, 128, 7, 128, 128, 8, 128, 128, 9, 128, 128])
    const PermR2 = cast(Simd.U8x16, [128_u8, 11, 128, 128, 12, 128, 128, 13, 128, 128, 14, 128, 128, 15, 128, 128])
    const PermG2 = cast(Simd.U8x16, [128_u8, 128, 11, 128, 128, 12, 128, 128, 13, 128, 128, 14, 128, 128, 15, 128])
    const PermB2 = cast(Simd.U8x16, [10_u8, 128, 128, 11, 128, 128, 12, 128, 128, 13, 128, 128, 14, 128, 128, 15])

    Simd.store(destination, Simd.shuffle(r8, PermR0) | Simd.shuffle(g8, PermG0) | Simd.shuffle(b8, PermB0))
    Simd.store(destination + 16, Simd.shuffle(r8, PermR1) | Simd.shuffle(g8, PermG1) | Simd.shuffle(b8, PermB1))
    Simd.store(destination + 32, Simd.shuffle(r8, PermR2) | Simd.shuffle(g8, PermG2) | Simd.shuffle(b8, PermB2))
}

// Converts sixteen luma samples and their per-pixel chroma values with the same
// fixed-point arithmetic and clamping as the scalar path: the products need 32-bit lanes,
// the signed pack keeps the shifted values intact (they stay within about -204..481),
// and the unsigned pack is exactly the scalar clamp.
//
// The sixteen samples widen in order to one wide vector of words. Widening that per half
// gives pixels 0-3 and 8-11 in one vector and 4-7 and 12-15 in the other, and the per-half
// signed pack puts them back in order, so each color takes one wide pass of the arithmetic.
#[Swag.Inline]
private func convertYuvRgb16Colors(destination: [*] u8, luma: [*] const u8, dBytes, eBytes: Simd.U8x16, factors: *const YuvConversionFactors)
{
    let y16 = Simd.subSaturating(Simd.load(luma), Simd.splat(cast(u8, factors.lumaOffset)))
    let yW  = cast #bit(Simd.S16x16, Simd.widen(y16))
    let yA  = Simd.widenLow(yW) * factors.lumaScale
    let yB  = Simd.widenHigh(yW) * factors.lumaScale

    let dW = cast #bit(Simd.S16x16, Simd.widen(dBytes)) - 128
    let eW = cast #bit(Simd.S16x16, Simd.widen(eBytes)) - 128
    let dA = Simd.widenLow(dW)
    let dB = Simd.widenHigh(dW)
    let eA = Simd.widenLow(eW)
    let eB = Simd.widenHigh(eW)

    let r8 = Simd.packUnsigned(Simd.packSigned((yA + eA * factors.redCr + 128) >> 8, (yB + eB * factors.redCr + 128) >> 8))
    let g8 = Simd.packUnsigned(Simd.packSigned((yA + dA * factors.greenCb + eA * factors.greenCr + 128) >> 8, (yB + dB * factors.greenCb + eB * factors.greenCr + 128) >> 8))
    let b8 = Simd.packUnsigned(Simd.packSigned((yA + dA * factors.blueCb + 128) >> 8, (yB + dB * factors.blueCb + 128) >> 8))

    storeYuvRgb48(destination, r8, g8, b8)
}
