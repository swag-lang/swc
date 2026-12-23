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
    DropShadow
    Flood
    Blend
    ColorMatrix
    Composite
}

internal enum FilterComposite
{
    Over
    Out
    Arithmetic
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
}

#[Swag.Opaque]
internal struct SvgFilter
{
    primitives:    Array!{FilterPrimitive}
    graph:         bool
    x, y:          SvgLength
    width, height: SvgLength
    userSpace:     bool     // The region is in the space of the element, not in shares of its box.
    isLinear:      bool     // The graph works on linear light.
    buffers:       u64
}

// Items that an element's filter or mask applies to as one picture.
internal struct SvgFilterScope
{
    first, end:  u64
    filterId:    u64
    region:      Rectangle     // Extent of the filter, in the space of its element.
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

        // SourceGraphic, SourceAlpha, a separable intermediate, and the source raster.
        .buffers = peak + 4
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

private func filterGaussianAxis!{Vertical: bool}(input: *const Image, sigma: f32, output: *Image)
{
    if sigma <= 0
    {
        Memory.copy(output.pixels.storage(), input.pixels.storage(), input.byteCount)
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

        case .Out:
            dst[index] = left * (1 - right.w)

        case .Arithmetic:
            let alpha = filterArithmetic(left.w, right.w, k, 1)
            dst[index] = Vector4{filterArithmetic(left.x, right.x, k, alpha),
                                 filterArithmetic(left.y, right.y, k, alpha),
                                 filterArithmetic(left.z, right.z, k, alpha), alpha}
        }
    }
}

private func graphInput(id: s32, values: [..] const Image, graphic, alpha: *const Image)->*const Image
{
    if id >= 0
    {
        return ref values[id]
    }

    return id == SourceAlphaFilterInput ? alpha : graphic
}

private func evaluateFilter(filter: *const SvgFilter, raster: *const Image, scale: Vector2, cancellable: bool)->Image
{
    var graphic = raster.convertedTo(.RGBAF32)
    if filter.isLinear
    {
        graphic.convertColorEncoding(.Linear)
    }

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

        let first  = graphInput(primitive.first, values.toSlice(), ref graphic, ref mask)
        let second = graphInput(primitive.second, values.toSlice(), ref graphic, ref mask)
        var output = filterImage(raster.width, raster.height)
        switch #complete primitive.kind
        {
        case .Flood:
            let light = filter.isLinear ? primitive.color.toLinear() : primitive.color.toVector4()
            let rgb   = Vector4{light.x * light.w, light.y * light.w, light.z * light.w, light.w}
            let dest  = cast([*] Vector4, output.pixels.storage())
            for pixel in count
            {
                dest[pixel] = rgb
            }

        case .Offset:
            filterOffset(first, primitive.x * scale.x, primitive.y * scale.y, ref output)

        case .GaussianBlur:
            var across = filterImage(raster.width, raster.height)
            filterGaussianAxis!{false}(first, primitive.radius * scale.x, ref across)
            filterGaussianAxis!{true}(ref across, primitive.radiusY * scale.y, ref output)

        case .ColorMatrix:
            filterColorMatrix(first, primitive.matrix.buffer, ref output)

        case .Blend, .Composite:
            let compositing = primitive.kind == .Blend ? FilterComposite.Over : primitive.composite
            filterComposite(first, second, compositing, primitive.coefficients, ref output)

        case .DropShadow:
            unreachable
        }

        if index + 1 == filter.primitives.count
        {
            if filter.isLinear
            {
                output.setColorEncoding(.Linear)
            }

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
    {
        if .items.count > .visibleItems
        {
            .filterStarts.resize(.items.count)
        }

        for ref effectRange, index in .filterScopes
        {
            let filter = .filters.tryFind(effectRange.filterId)
            if not effectRange.mask and (not filter or not filter.value.graph or filter.value.primitives.isEmpty())
            {
                continue
            }

            if .filterStarts.isEmpty()
            {
                .filterStarts.resize(.items.count)
            }

            effectRange.nextAtStart = .filterStarts[effectRange.first]
            .filterStarts[effectRange.first] = index + 1
        }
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

    internal mtd paintSvgFilterScope(painter: *Painter, index: u64, drawingToSurface: Transform2, visible: Rectangle, cancellable: bool)->bool
    {
        let effectRange = ref .filterScopes[index - 1]
        let entry       = unwrap .filters.tryFind(effectRange.filterId)
        let filter      = ref entry.value
        var toSurface   = effectRange.transform
        toSurface.multiply(drawingToSurface)
        if toSurface.m12 != 0 or toSurface.m21 != 0 or toSurface.m11 <= 0 or toSurface.m22 <= 0
        {
            return false
        }

        let region = toSurface.transformBounds(effectRange.region)
        var output = region
        if painter.hasClippingRect()
        {
            output.intersect(visible)
        }

        if output.isEmpty()
        {
            return true
        }

        let device = painter.contentScale()
        let scale  = Vector2{toSurface.m11 * device, toSurface.m22 * device}

        // Expand the visible output by the greatest accumulated displacement and Gaussian
        // footprint. Adjacent viewport tiles then evaluate the same overlapping inputs.
        var halo: Vector2 = {1, 1}
        for primitive in filter.primitives
        {
            if primitive.kind == .Offset
            {
                halo.x += Math.abs(primitive.x * scale.x)
                halo.y += Math.abs(primitive.y * scale.y)
            }
            else if primitive.kind == .GaussianBlur
            {
                halo.x += Math.ceil(3 * primitive.radius * scale.x)
                halo.y += Math.ceil(3 * primitive.radiusY * scale.y)
            }
        }

        // Bound both allocation and convolution work before rounding out the device grid.
        const SampleBudget = 8 * 1024 * 1024
        if not Math.isFinite(halo.x) or not Math.isFinite(halo.y) or halo.x + halo.y > SampleBudget
        {
            return false
        }

        let left   = Math.floor(Math.max(region.x * device, output.x * device - halo.x))
        let top    = Math.floor(Math.max(region.y * device, output.y * device - halo.y))
        let right  = Math.ceil(Math.min(region.right() * device, output.right() * device + halo.x))
        let bottom = Math.ceil(Math.min(region.bottom() * device, output.bottom() * device + halo.y))
        let width  = right - left
        let height = bottom - top
        if width <= 0 or
           height <= 0 or
           not Math.isFinite(width) or
           not Math.isFinite(height) or
           cast(f64, width) * cast(f64, height) * cast(f64, filter.buffers) > SampleBudget or
           cast(f64, width) * cast(f64, height) * cast(f64, halo.x + halo.y) > 256 * 1024 * 1024
        {
            return false
        }

        var toRaster = drawingToSurface
        toRaster.multiply(Transform2.createScale(device, device, 0, 0))
        toRaster.tx -= left
        toRaster.ty -= top
        let source = .rasterizeSvgFilterSource(cast(s32, width), cast(s32, height), toRaster, index)
        if not source.isValid()
        {
            return false
        }

        let result = evaluateFilter(filter, ref source, scale, cancellable)
        if not result.isValid()
        {
            return false
        }

        let texture = painter.renderer().addImage(result)
        defer painter.releaseTexture(texture)
        let original = painter.transform()
        painter.setTransform(Transform2.Identity)
        let interpolation = painter.interpolationMode()
        painter.setInterpolationMode(.Pixel)
        painter.drawTexture(Rectangle{left / device, top / device, width / device, height / device}, texture)
        painter.setInterpolationMode(interpolation)
        painter.setTransform(original)
        return true
    }
}
