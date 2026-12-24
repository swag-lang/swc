// Evaluates the ordered filter operations recorded from an SVG drawing.

#global namespace Svg

using Core, Core.Math

internal const SourceGraphicFilterInput = -1_s32
internal const SourceAlphaFilterInput   = -2_s32
internal const InvalidFilterInput       = -3_s32

internal enum FilterPrimitiveKind
{
    GaussianBlur
    Offset
    Flood
    ColorMatrix
    Composite
}

internal enum FilterComposite
{
    Over
    In
    Out
    Atop
    Xor
    Arithmetic
    Multiply
    Screen
    Darken
    Lighten
}

internal enum FilterColorSpace
{
    Unstated
    Srgb
    Linear
}

internal struct FilterPrimitive
{
    kind:         FilterPrimitiveKind
    first:        s32
    second:       s32
    lastUse:      u64
    x, y:         f32
    radius:       f32
    radiusY:      f32
    color:        Color = Color.fromArgb(Argb.Black)
    matrix:       [20] f32
    composite:    FilterComposite
    coefficients: Vector4
    colorSpace:   FilterColorSpace
    isLinear:     bool     // Works on linear light, once the default of the filter is known.
}

#[Swag.Opaque]
internal struct SvgFilter
{
    primitives:    Array!{FilterPrimitive}
    x, y:          SvgLength
    width, height: SvgLength
    userSpace:     bool     // The region is in the space of the element, not in shares of its box.
    isUnsupported: bool     // Holds a primitive that is not evaluated: the element paints without the filter.
    buffers:       u64
}

// Items that an element's filter or mask applies to as one picture.
internal struct SvgFilterScope
{
    first, end:  u64
    filterId:    u64           // Filter that applies, or zero without one.
    region:      Rectangle     // Extent of the filter, in the space of its element.
    clip:        s64           // Clip of the filtered picture, which its items do not have.
    maskId:      u64
    transform:   Transform2
    nextAtStart: u64
    mask:        u64           // Range plus one that holds the items of the mask.
    maskBounds:  Rectangle     // Drawing rectangle outside which the mask is empty.
    isAlphaMask: bool
}

impl SvgFilter
{
    // Remember when each result can be released, including names that are redefined later.
    internal mtd finishGraph()
    {
        for ref primitive, index in .primitives
        {
            primitive.lastUse = index
        }

        for ref primitive, index in .primitives
        {
            if primitive.first >= 0
            {
                .primitives[primitive.first].lastUse = index
            }

            if primitive.second >= 0
            {
                .primitives[primitive.second].lastUse = index
            }
        }

        var released: Array!{u64}
        released.resize(.primitives.count)
        for primitive in .primitives
        {
            released[primitive.lastUse] += 1
        }

        var live, peak: u64
        for count in released
        {
            live += 1
            peak = Math.max(peak, live)
            live -= count
        }

        // SourceGraphic, SourceAlpha, a separable intermediate, the source raster, and two
        // inputs in another color space.
        .buffers = peak + 6
    }

    // Returns how far, in samples, a result can lie from the input that it depends on.
    internal mtd const reach(scale: Vector2)->Vector2
    {
        var result: #returntype = {1, 1}
        for primitive in .primitives
        {
            if primitive.kind == .Offset
            {
                result.x += Math.abs(primitive.x * scale.x)
                result.y += Math.abs(primitive.y * scale.y)
            }
            else if primitive.kind == .GaussianBlur
            {
                result.x += Math.ceil(3 * primitive.radius * scale.x)
                result.y += Math.ceil(3 * primitive.radiusY * scale.y)
            }
        }

        return result
    }
}

#[Swag.Inline]
private func filterPixels(image: *const Image)->[*] const Vector4
{
    return cast([*] const Vector4, image.pixels.storage())
}

#[Swag.Inline]
private func filterPixel(source: [*] const Vector4, width, height, x, y: s32)->Vector4
{
    if x < 0 or y < 0 or x >= width or y >= height
    {
        return Vector4.Zero
    }

    return source[cast(u64, y) * cast(u64, width) + cast(u64, x)]
}

private func filterImage(width, height: s32)->Image => Image.create(width, height, .RGBAF32, alphaMode: .Premultiplied)

private func filterOffset(input: *const Image, dx, dy: f32, output: *Image)
{
    let src    = filterPixels(input)
    let dst    = cast([*] Vector4, output.pixels.storage())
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
                dst[offset + cast(u64, column)] = filterPixel(src, width, height, x, y)
                continue
            }

            let top = filterPixel(src, width, height, x, y) * (1 - fracX) +
                      filterPixel(src, width, height, x + 1, y) * fracX
            let bottom = filterPixel(src, width, height, x, y + 1) * (1 - fracX) +
                         filterPixel(src, width, height, x + 1, y + 1) * fracX
            dst[offset + cast(u64, column)] = top * (1 - fracY) + bottom * fracY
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
    var line     = buffer.storage()
    var averaged = line + cast(u64, side)

    let src = filterPixels(input)
    let dst = cast([*] Vector4, output.pixels.storage())
    for lineIndex in lines
    {
        let origin = cast(u64, lineIndex) * (Vertical ? 1_u64 : cast(u64, width))
        for index in cast(u64, side)
        {
            line[index] = src[origin + index * step]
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
            dst[origin + index * step] = line[index]
        }
    }
}

private func filterGaussianAxis!{Vertical: bool}(input: *const Image, sigma: f32, output: *Image)
{
    if sigma <= 0
    {
        Memory.copy(output.pixels.storage(), input.pixels.storage(), input.byteCount)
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

    let src = filterPixels(input)
    let dst = cast([*] Vector4, output.pixels.storage())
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
            let line   = src + (Vertical ? cast(u64, column) : offset)

            // Out-of-region inputs are transparent, with the kernel still fully normalized.
            let start = Math.max(0, origin - radius)
            let end   = Math.min(side, origin + radius + 1)
            var value: Vector4
            for sample in start until end
            {
                value += line[cast(u64, sample) * step] * weights[sample - origin + radius]
            }

            dst[offset + cast(u64, column)] = value
        }
    }
}

#[Swag.Inline]
private func filterMatrixComponent(row: [*] const f32, value: Vector4)->f32
{
    let r = cast(f64, row[0]) * cast(f64, value.x)
    let g = cast(f64, row[1]) * cast(f64, value.y)
    let b = cast(f64, row[2]) * cast(f64, value.z)
    let a = cast(f64, row[3]) * cast(f64, value.w)
    return cast(f32, Math.clamp(r + g + b + a + cast(f64, row[4]), 0, 1))
}

private func filterColorMatrix(input: *const Image, matrix: [*] const f32, output: *Image)
{
    let src = filterPixels(input)
    let dst = cast([*] Vector4, output.pixels.storage())
    for index in input.byteCount / 16
    {
        let p     = src[index]
        let rgb   = p.w ? p / p.w : Vector4.Zero
        let rgba  = Vector4{rgb.x, rgb.y, rgb.z, p.w}
        let alpha = filterMatrixComponent(matrix + 15, rgba)
        dst[index] = Vector4{filterMatrixComponent(matrix, rgba) * alpha,
                             filterMatrixComponent(matrix + 5, rgba) * alpha,
                             filterMatrixComponent(matrix + 10, rgba) * alpha,
                             alpha}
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

private func filterComposite(first, second: *const Image, operator: FilterComposite, k: Vector4, output: *Image)
{
    let a   = filterPixels(first)
    let b   = filterPixels(second)
    let dst = cast([*] Vector4, output.pixels.storage())
    for index in output.byteCount / 16
    {
        let left  = a[index]
        let right = b[index]
        switch #complete operator
        {
        case .Over:
            dst[index] = left + right * (1 - left.w)

        case .In:
            dst[index] = left * right.w

        case .Out:
            dst[index] = left * (1 - right.w)

        case .Atop:
            dst[index] = left * right.w + right * (1 - left.w)

        case .Xor:
            dst[index] = left * (1 - right.w) + right * (1 - left.w)

        case .Multiply:
            dst[index] = left * (1 - right.w) + right * (1 - left.w) + left * right

        case .Screen:
            dst[index] = left + right - left * right

        case .Darken:
            dst[index] = left + right - Vector4.max(left * right.w, right * left.w)

        case .Lighten:
            dst[index] = left + right - Vector4.min(left * right.w, right * left.w)

        case .Arithmetic:
            let alpha = filterArithmetic(left.w, right.w, k, 1)
            dst[index] = Vector4{filterArithmetic(left.x, right.x, k, alpha),
                                 filterArithmetic(left.y, right.y, k, alpha),
                                 filterArithmetic(left.z, right.z, k, alpha), alpha}
        }
    }
}

// Returns an input of a primitive in the color space that the primitive works in. `converted` holds a copy when
// the input has another one.
private func graphInput(id: s32, values: [..] const Image, graphic, alpha: *const Image, isLinear: bool, converted: *Image)->*const Image
{
    let image = id >= 0 ? ref values[id] : id == SourceAlphaFilterInput ? alpha : graphic
    if (image.colorEncoding == .Linear) == isLinear
    {
        return image
    }

    deref converted = deref image
    converted.convertAlphaTo(.Straight)
    converted.convertColorEncoding(isLinear ? .Linear : .Srgb)
    converted.convertAlphaTo(.Premultiplied)
    return converted
}

private func evaluateFilter(filter: *const SvgFilter, raster: *const Image, scale: Vector2, cancellable: bool)->Image
{
    var graphic = raster.convertedTo(.RGBAF32)
    graphic.convertAlphaTo(.Premultiplied)
    let graphicPixels = filterPixels(ref graphic)
    var mask          = filterImage(raster.width, raster.height)
    let alpha         = cast([*] Vector4, mask.pixels.storage())
    let count         = graphic.byteCount / 16
    for index in count
    {
        alpha[index] = Vector4{0, 0, 0, graphicPixels[index].w}
    }

    var values: Array!{Image}
    values.resize(filter.primitives.count)
    for ref primitive, index in filter.primitives
    {
        if cancellable and Swag.isCancelled()
        {
            return {}
        }

        var firstCopy, secondCopy: Image
        var output = filterImage(raster.width, raster.height)
        output.setColorEncoding(primitive.isLinear ? .Linear : .Srgb)
        let first = graphInput(primitive.first, values.toSlice(), ref graphic, ref mask, primitive.isLinear, ref firstCopy)
        switch #complete primitive.kind
        {
        case .Flood:
            let light = primitive.isLinear ? primitive.color.toLinear() : primitive.color.toVector4()
            let color = Vector4{light.x * light.w, light.y * light.w, light.z * light.w, light.w}
            let dest  = cast([*] Vector4, output.pixels.storage())
            for pixel in count
            {
                dest[pixel] = color
            }

        case .Offset:
            filterOffset(first, primitive.x * scale.x, primitive.y * scale.y, ref output)

        case .GaussianBlur:
            var across = filterImage(raster.width, raster.height)
            filterGaussianAxis!{false}(first, primitive.radius * scale.x, ref across)
            filterGaussianAxis!{true}(ref across, primitive.radiusY * scale.y, ref output)

        case .ColorMatrix:
            filterColorMatrix(first, primitive.matrix.buffer, ref output)

        case .Composite:
            let second = graphInput(primitive.second, values.toSlice(), ref graphic, ref mask, primitive.isLinear, ref secondCopy)
            filterComposite(first, second, primitive.composite, primitive.coefficients, ref output)
        }

        if index + 1 == filter.primitives.count
        {
            return output.convertedTo(.RGBA8)
        }

        values[index] = #move output
        if primitive.first >= 0 and filter.primitives[primitive.first].lastUse == index
        {
            values[primitive.first] = {}
        }

        if primitive.second >= 0 and filter.primitives[primitive.second].lastUse == index
        {
            values[primitive.second] = {}
        }

        if primitive.lastUse == index
        {
            values[index] = {}
        }
    }

    return {}
}

impl Drawing
{
    internal mtd indexFilterScopes()
        where ends .filterStarts
        where ends .paintUse
    {
        for ref effectRange, index in .filterScopes
        {
            let filter = .filters.tryFind(effectRange.filterId)
            if not effectRange.mask and not filter
            {
                continue
            }

            if .filterStarts.isEmpty()
            {
                .filterStarts.resize(.items.count)
                if .paintUse.isEmpty()
                {
                    .paintUse.add({})
                }
            }

            effectRange.nextAtStart = .filterStarts[effectRange.first]
            .filterStarts[effectRange.first] = index + 1
        }
    }

    // Reports whether the current paint can still compute an effect over some samples, and counts them.
    //
    // Each level of nested effects paints its content more than once, so a small document could
    // otherwise ask for work without end.
    internal mtd useEffectSamples(width, height: f32, passes: u64)->bool
    {
        const MaxSamples   = 128.0 * 1024 * 1024
        const FixedSamples = 4096.0
        let use = ref .paintUse[0]
        use.effects += cast(f64, width) * cast(f64, height) * cast(f64, passes) + FixedSamples
        return use.effects <= MaxSamples
    }

    internal mtd const filterScopeAt(item, enclosing: u64)->u64
    {
        if .filterStarts.isEmpty()
        {
            return 0
        }

        var effectRange = .filterStarts[item]

        // Closing order assigns each nested range a smaller index than its enclosing range.
        while effectRange and enclosing and effectRange >= enclosing
        {
            effectRange = .filterScopes[effectRange - 1].nextAtStart
        }

        return effectRange
    }

    // Paints a range through its filter.
    //
    // The filter works in the axes of its element, at the scale of the painter. An upright element keeps
    // the device grid, so adjacent tiles and viewports agree at their common edge.
    internal mtd paintSvgFilterScope(painter: *Painter, index: u64, drawingToSurface: Transform2, visible: Rectangle, cancellable: bool)
    {
        const TileSide     = 1024.0_f32
        const MaxSide      = 65536.0_f32
        const SampleBudget = 16.0 * 1024 * 1024
        let effectRange = ref .filterScopes[index - 1]
        let entry       = unwrap .filters.tryFind(effectRange.filterId)
        let filter      = ref entry.value
        var toSurface   = effectRange.transform
        toSurface.multiply(drawingToSurface)

        let axes = toSurface.axisScale()
        if not axes.isFinite() or axes.x == 0 or axes.y == 0
        {
            return
        }

        // What remains of the transform once the scale is taken out: a turn, a mirror or a skew.
        let isUpright = toSurface.m12 == 0 and toSurface.m21 == 0 and toSurface.m11 > 0 and toSurface.m22 > 0
        let turn      = isUpright ? Transform2.Identity :
                        Transform2{toSurface.m11 / axes.x, toSurface.m12 / axes.x,
                                   toSurface.m21 / axes.y, toSurface.m22 / axes.y, 0, 0}
        if Math.abs(turn.m11 * turn.m22 - turn.m12 * turn.m21) < 1e-4
        {
            return
        }

        let toUpright = turn.inverse()
        var elementTo = toSurface
        var drawingTo = drawingToSurface
        elementTo.multiply(toUpright)
        drawingTo.multiply(toUpright)
        let region = elementTo.transformBounds(effectRange.region)
        var output = region
        if painter.hasClippingRect()
        {
            output.intersect(toUpright.transformBounds(visible))
        }

        if output.isEmpty()
        {
            return
        }

        // A sample can cover more than a pixel, when the filter reaches so far that its buffers would not fit.
        var device = painter.contentScale()
        var scale: Vector2
        var halo:  Vector2
        while true
        {
            scale = axes * device
            halo  = filter.reach(scale)
            let width  = Math.min(region.width * device, Math.min(output.width * device, TileSide) + 2 * halo.x) + 2
            let height = Math.min(region.height * device, Math.min(output.height * device, TileSide) + 2 * halo.y) + 2
            if not Math.isFinite(width) or not Math.isFinite(height)
            {
                return
            }

            if cast(f64, width) * cast(f64, height) * cast(f64, filter.buffers) <= SampleBudget and
               output.width * device <= MaxSide and
               output.height * device <= MaxSide
            {
                break
            }

            device *= 0.5
        }

        let original      = painter.transform()
        let interpolation = painter.interpolationMode()
        painter.setTransform(turn)
        painter.setInterpolationMode(isUpright and device == painter.contentScale() ? .Pixel : .Linear)
        defer
        {
            painter.setInterpolationMode(interpolation)
            painter.setTransform(original)
        }

        let left   = Math.floor(output.x * device)
        let top    = Math.floor(output.y * device)
        let right  = Math.ceil(output.right() * device)
        let bottom = Math.ceil(output.bottom() * device)
        var tileY  = top
        while tileY < bottom
        {
            let tileHeight = Math.min(TileSide, bottom - tileY)
            var tileX      = left
            while tileX < right
            {
                // Expand the tile by the greatest accumulated displacement and Gaussian footprint.
                // Adjacent tiles then evaluate the same overlapping inputs.
                let tileWidth = Math.min(TileSide, right - tileX)
                let x         = Math.floor(Math.max(region.x * device, tileX - halo.x))
                let y         = Math.floor(Math.max(region.y * device, tileY - halo.y))
                let width     = Math.ceil(Math.min(region.right() * device, tileX + tileWidth + halo.x)) - x
                let height    = Math.ceil(Math.min(region.bottom() * device, tileY + tileHeight + halo.y)) - y
                if width >= 1 and height >= 1
                {
                    if (cancellable and Swag.isCancelled()) or
                       not .useEffectSamples(width, height, filter.primitives.count + 1)
                    {
                        return
                    }

                    var toRaster = drawingTo
                    toRaster.multiply(Transform2.createScale(device, device, 0, 0))
                    toRaster.tx -= x
                    toRaster.ty -= y
                    let source = .rasterizeSvgFilterSource(cast(s32, width), cast(s32, height), toRaster, index)
                    if not source.isValid()
                    {
                        return
                    }

                    let result = evaluateFilter(filter, ref source, scale, cancellable)
                    if result.isValid()
                    {
                        let texture = painter.renderer().addImage(result)
                        let part    = Rectangle{tileX - x, tileY - y, tileWidth, tileHeight}
                        painter.drawTexture(Rectangle{tileX / device, tileY / device, tileWidth / device, tileHeight / device}, part, texture)
                        painter.releaseTexture(texture)
                    }
                }

                tileX += TileSide
            }

            tileY += TileSide
        }
    }
}
