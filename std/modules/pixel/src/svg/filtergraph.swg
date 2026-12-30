//! Evaluates the ordered filter operations recorded from an SVG drawing.
#global #[Swag.StrictSafety]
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

internal func evaluateFilter(filter: *const SvgFilter, raster: *const Image, scale: Vector2, cancellable: bool)->Image
{
    var graphic = raster.convertedTo(.RGBAF32)
    graphic.convertAlphaTo(.Premultiplied)
    var mask = filterImage(raster.width, raster.height)
    filterAlpha(ref graphic, ref mask)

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
            filterFlood(Vector4{light.x * light.w, light.y * light.w, light.z * light.w, light.w}, ref output)

        case .Offset:
            filterOffset(first, primitive.x * scale.x, primitive.y * scale.y, ref output)

        case .GaussianBlur:
            var across = filterImage(raster.width, raster.height)
            filterGaussianAxis!{false}(first, primitive.radius * scale.x, ref across)
            filterGaussianAxis!{true}(ref across, primitive.radiusY * scale.y, ref output)

        case .ColorMatrix:
            filterColorMatrix(first, primitive.matrix[0 to], ref output)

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
