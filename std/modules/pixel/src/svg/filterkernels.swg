#global #[Swag.StrictSafety]

// Computes the primitives of the filters of an SVG drawing, on pictures of premultiplied floating-point pixels.

#global namespace Svg

using Core, Core.Math

// Returns the pixel at `index`, in the order of the rows.
#[Swag.Inline]
private func pixelAt(pixels: [..] const u8, index: u64)->Vector4 => Slice.loadAt!{Vector4}(pixels, index * #sizeof(Vector4))

#[Swag.Inline]
private func setPixel(pixels: [..] u8, index: u64, value: Vector4) => Slice.storeAt(pixels, index * #sizeof(Vector4), value)

#[Swag.Inline]
private func filterPixel(source: [..] const u8, width, height, x, y: s32)->Vector4
{
    if x < 0 or y < 0 or x >= width or y >= height
    {
        return Vector4.Zero
    }

    return pixelAt(source, cast(u64, y) * cast(u64, width) + cast(u64, x))
}

internal func filterImage(width, height: s32)->Image => Image.create(width, height, .RGBAF32, alphaMode: .Premultiplied)

internal func filterOffset(input: *const Image, dx, dy: f32, output: *Image)
{
    let src    = input.pixels.toSlice()
    let dst    = output.pixels.toSlice()
    let width  = input.width
    let height = input.height

    // The image buffer is bottom-up. A positive SVG dy moves pixels downward.
    let shiftX = cast(s32, Math.floor(-dx))
    let shiftY = cast(s32, Math.floor(dy))
    let fracX  = -dx - cast(f32, shiftX)
    let fracY  = dy - cast(f32, shiftY)
    for row in height
    {
        let y      = cast(s32, row) + shiftY
        let offset = cast(u64, row) * cast(u64, width)
        for column in width
        {
            let x = cast(s32, column) + shiftX
            if fracX == 0 and fracY == 0
            {
                setPixel(dst, offset + cast(u64, column), filterPixel(src, width, height, x, y))
                continue
            }

            let top = filterPixel(src, width, height, x, y) * (1 - fracX) +
                      filterPixel(src, width, height, x + 1, y) * fracX
            let bottom = filterPixel(src, width, height, x, y + 1) * (1 - fracX) +
                         filterPixel(src, width, height, x + 1, y + 1) * fracX
            setPixel(dst, offset + cast(u64, column), top * (1 - fracY) + bottom * fracY)
        }
    }
}

// Blurs with three box averages in a row. The specification of SVG filters gives their widths.
private func filterBoxAxis!{Vertical: bool}(input: *const Image, sigma: f32, output: *Image)
{
    let width  = input.width
    let height = input.height
    let side   = Vertical ? height : width
    let lines  = Vertical ? width : height
    let step   = Vertical ? cast(u64, width) : 1_u64

    // Past twice the side, a wider box only makes the picture fainter.
    let extent = Math.min(cast(f64, sigma) * 3 * Math.sqrt(2 * Math.ConstF64.Pi) / 4 + 0.5, 1 << 24)
    let box    = cast(s32, Math.floor(extent))
    let half   = box / 2
    let before = box & 1 ? [half, half, half] : [half, half - 1, half]
    let after  = box & 1 ? [half, half, half] : [half - 1, half, half]
    var buffer: Array!{Vector4}
    buffer.resize(cast(u64, side) * 2)
    var line     = buffer.toSlice()[until cast(u64, side)]
    var averaged = buffer.toSlice()[cast(u64, side) to]

    let src = input.pixels.toSlice()
    let dst = output.pixels.toSlice()
    for lineIndex in lines
    {
        let origin = cast(u64, lineIndex) * (Vertical ? 1_u64 : cast(u64, width))
        for index in cast(u64, side)
        {
            line[index] = pixelAt(src, origin + index * step)
        }

        for pass in 3
        {
            let left   = before[pass]
            let right  = after[pass]
            let weight = 1 / cast(f32, left + right + 1)
            var sum: Vector4
            for index in Math.min(right, side)
            {
                sum += line[index]
            }

            for index in side
            {
                if index + right < side
                {
                    sum += line[index + right]
                }

                averaged[index] = sum * weight
                if index >= left
                {
                    sum -= line[index - left]
                }
            }

            swap(ref line, ref averaged)
        }

        for index in cast(u64, side)
        {
            setPixel(dst, origin + index * step, line[index])
        }
    }
}

internal func filterGaussianAxis!{Vertical: bool}(input: *const Image, sigma: f32, output: *Image)
{
    if sigma <= 0
    {
        Slice.copy(output.pixels.toSlice(), input.pixels.toSlice())
        return
    }

    // The boxes cost the same at every width, and three of them are close to a wide Gaussian.
    const MaxExactSigma = 2.0_f32
    if sigma > MaxExactSigma
    {
        filterBoxAxis!{Vertical}(input, sigma, output)
        return
    }

    let radius = cast(s32, Math.ceil(3 * sigma))
    let width  = input.width
    let height = input.height
    var weights: Array!{f32}
    weights.resize(cast(u64, radius * 2 + 1))
    var total: f32
    for index in weights.count
    {
        let distance = cast(f64, cast(s32, index) - radius) / cast(f64, sigma)
        let weight   = cast(f32, Math.exp(-0.5 * distance * distance))
        weights[index] = weight
        total += weight
    }

    for ref weight in weights
    {
        deref weight /= total
    }

    let src = input.pixels.toSlice()
    let dst = output.pixels.toSlice()
    for row in height
    {
        let offset = cast(u64, row) * cast(u64, width)
        for column in width
        {
            let x      = cast(s32, column)
            let y      = cast(s32, row)
            let origin = Vertical ? y : x
            let side   = Vertical ? height : width
            let step   = Vertical ? cast(u64, width) : 1_u64
            let line   = Vertical ? cast(u64, column) : offset

            // Out-of-region inputs are transparent, with the kernel still fully normalized.
            let start = Math.max(0, origin - radius)
            let end   = Math.min(side, origin + radius + 1)
            var value: Vector4
            for sample in start until end
            {
                value += pixelAt(src, line + cast(u64, sample) * step) * weights[sample - origin + radius]
            }

            setPixel(dst, offset + cast(u64, column), value)
        }
    }
}

#[Swag.Inline]
private func filterMatrixComponent(row: [..] const f32, value: Vector4)->f32
{
    let r = cast(f64, row[0]) * cast(f64, value.x)
    let g = cast(f64, row[1]) * cast(f64, value.y)
    let b = cast(f64, row[2]) * cast(f64, value.z)
    let a = cast(f64, row[3]) * cast(f64, value.w)
    return cast(f32, Math.clamp(r + g + b + a + cast(f64, row[4]), 0, 1))
}

internal func filterColorMatrix(input: *const Image, matrix: [..] const f32, output: *Image)
{
    let src = input.pixels.toSlice()
    let dst = output.pixels.toSlice()
    for index in input.byteCount / 16
    {
        let p     = pixelAt(src, index)
        let rgb   = p.w ? p / p.w : Vector4.Zero
        let rgba  = Vector4{rgb.x, rgb.y, rgb.z, p.w}
        let alpha = filterMatrixComponent(matrix[15 until 20], rgba)
        setPixel(dst,
                 index,
                 Vector4{filterMatrixComponent(matrix[until 5], rgba) * alpha,
                         filterMatrixComponent(matrix[5 until 10], rgba) * alpha,
                         filterMatrixComponent(matrix[10 until 15], rgba) * alpha,
                         alpha})
    }
}

#[Swag.Inline]
private func filterArithmetic(a, b: f32, k: Vector4, maxValue: f32)->f32
{
    let first  = cast(f64, a)
    let second = cast(f64, b)
    let result = first * second * cast(f64, k.x) + first * cast(f64, k.y) +
                 second * cast(f64, k.z) + cast(f64, k.w)
    return cast(f32, Math.clamp(result, 0, cast(f64, maxValue)))
}

internal func filterComposite(first, second: *const Image, operator: FilterComposite, k: Vector4, output: *Image)
{
    let a   = first.pixels.toSlice()
    let b   = second.pixels.toSlice()
    let dst = output.pixels.toSlice()
    for index in output.byteCount / 16
    {
        let left  = pixelAt(a, index)
        let right = pixelAt(b, index)
        switch #complete operator
        {
        case .Over:
            setPixel(dst, index, left + right * (1 - left.w))

        case .In:
            setPixel(dst, index, left * right.w)

        case .Out:
            setPixel(dst, index, left * (1 - right.w))

        case .Atop:
            setPixel(dst, index, left * right.w + right * (1 - left.w))

        case .Xor:
            setPixel(dst, index, left * (1 - right.w) + right * (1 - left.w))

        case .Multiply:
            setPixel(dst, index, left * (1 - right.w) + right * (1 - left.w) + left * right)

        case .Screen:
            setPixel(dst, index, left + right - left * right)

        case .Darken:
            setPixel(dst, index, left + right - Vector4.max(left * right.w, right * left.w))

        case .Lighten:
            setPixel(dst, index, left + right - Vector4.min(left * right.w, right * left.w))

        case .Arithmetic:
            let alpha = filterArithmetic(left.w, right.w, k, 1)
            setPixel(dst,
                     index,
                     Vector4{filterArithmetic(left.x, right.x, k, alpha),
                             filterArithmetic(left.y, right.y, k, alpha),
                             filterArithmetic(left.z, right.z, k, alpha), alpha})
        }
    }
}

// Fills `output` with a premultiplied color.
internal func filterFlood(color: Vector4, output: *Image)
{
    let dst = output.pixels.toSlice()
    for index in output.byteCount / #sizeof(Vector4)
    {
        setPixel(dst, index, color)
    }
}

// Keeps the opacity of `input` alone, over black.
internal func filterAlpha(input: *const Image, output: *Image)
{
    let src = input.pixels.toSlice()
    let dst = output.pixels.toSlice()
    for index in output.byteCount / #sizeof(Vector4)
    {
        setPixel(dst, index, Vector4{0, 0, 0, pixelAt(src, index).w})
    }
}
