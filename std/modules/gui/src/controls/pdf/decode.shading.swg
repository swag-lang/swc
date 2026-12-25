#global namespace Pdf

using Core, Core.Math, Pixel, Swag

private func shadingNumbers(parser: *PdfParser, node: u32, values: [..] f64)->bool
{
    if node == InvalidNode or
       parser.nodes[node].kind != .Array or
       parser.nodes[node].values.count != values.count
    {
        return false
    }

    for index in values.count
    {
        let element = parser.resolve(parser.nodes[node].values[index])
        if element == InvalidNode or (parser.nodes[element].kind != .Integer and parser.nodes[element].kind != .Real)
        {
            return false
        }

        let number = parser.nodes[element].real
        if not Math.isFinite(number)
        {
            return false
        }

        values[index] = number
    }

    return true
}

internal struct LinearShadingFunction
{
    domain:   [2] f64
    start:    [4] f64
    slope:    [4] f64
    minimum:  [4] f64
    maximum:  [4] f64
    last:     [4] f64
    range:    [8] f64
    hasRange: bool
    channels: u64
}

private func readLinearShadingFunction(parser: *PdfParser, node: u32, channels: u64)->LinearShadingFunction
{
    if parser.integer(parser.dict(node, "FunctionType"), -1) != 2 or parser.number(parser.dict(node, "N"), 0.0) != 1.0
    {
        return {}
    }

    var result: #returntype
    if not shadingNumbers(parser, parser.dict(node, "Domain"), result.domain) or result.domain[0] > result.domain[1]
    {
        return {}
    }

    let c0    = parser.dictRaw(node, "C0")
    let c1    = parser.dictRaw(node, "C1")
    let range = parser.dictRaw(node, "Range")
    if channels != 1 and (c0 == InvalidNode or c1 == InvalidNode)
    {
        return {}
    }

    var last: [4] f64 = [1.0, 1.0, 1.0, 1.0]
    if (c0 != InvalidNode and not shadingNumbers(parser, parser.resolve(c0), result.start[until channels])) or
       (c1 != InvalidNode and not shadingNumbers(parser, parser.resolve(c1), last[until channels]))
    {
        return {}
    }

    var ranges: [8] f64 = [0.0, 1.0, 0.0, 1.0, 0.0, 1.0, 0.0, 1.0]
    if range != InvalidNode and not shadingNumbers(parser, parser.resolve(range), ranges[until channels * 2])
    {
        return {}
    }

    for channel in channels
    {
        let low   = ranges[channel * 2]
        let high  = ranges[channel * 2 + 1]
        let slope = last[channel] - result.start[channel]
        if low > high or
           not Math.isFinite(slope) or
           not Math.isFinite(result.start[channel] + result.domain[0] * slope) or
           not Math.isFinite(result.start[channel] + result.domain[1] * slope)
        {
            return {}
        }

        result.minimum[channel] = Math.saturate(low)
        result.maximum[channel] = Math.saturate(high)
        result.slope[channel]   = slope
    }

    result.last     = last
    result.range    = ranges
    result.hasRange = range != InvalidNode
    result.channels = channels
    return result
}

private func linearShadingComponents(source: *const LinearShadingFunction, value: f64)->[4] f64
{
    let input = Math.clamp(value, source.domain[0], source.domain[1])
    var result: [4] f64
    for channel in source.channels
    {
        result[channel] = Math.clamp(source.start[channel] + input * source.slope[channel], source.minimum[channel], source.maximum[channel])
    }

    return result
}

private func linearShadingColor(source: *const LinearShadingFunction, value: f64)->Color
{
    let result = linearShadingComponents(source, value)
    if source.channels == 1
    {
        return grayColor(result[0])
    }
    else if source.channels == 4
    {
        return cmykColor(result[0], result[1], result[2], result[3])
    }

    return rgbColor(result[0], result[1], result[2])
}

// A linear PDF function can acquire extra stops when its input or output reaches a clamp.
private func addLinearShadingStops(brush: *Brush, source: *const LinearShadingFunction, first, last: f64)
{
    brush.addGradientStop(0, linearShadingColor(source, first))
    if first != last
    {
        // Ten domain/clamp boundaries can create at most nine intervals and 27 CMYK crossovers.
        var changes: [37] f64
        changes[0] = source.domain[0]
        changes[1] = source.domain[1]
        var count = 2_u64
        for channel in source.channels where source.slope[channel] != 0
        {
            for boundary in [source.minimum[channel], source.maximum[channel]]
            {
                let change = (boundary - source.start[channel]) / source.slope[channel]
                if change > source.domain[0] and change < source.domain[1]
                {
                    changes[count] = change
                    count += 1
                }
            }
        }

        // CMYK conversion clamps each ink-plus-black sum, adding up to three more linear breaks.
        for index in 1 until count
        {
            let value = changes[index]
            var at    = index
            while at and changes[at - 1] > value
            {
                changes[at] = changes[at - 1]
                at -= 1
            }

            changes[at] = value
        }

        let boundaryCount = count
        if source.channels == 4
        {
            for index in 1 until boundaryCount
            {
                let segmentStart = changes[index - 1]
                let segmentEnd   = changes[index]
                let firstCmyk    = linearShadingComponents(source, segmentStart)
                let lastCmyk     = linearShadingComponents(source, segmentEnd)
                for channel in 3
                {
                    let firstSum = firstCmyk[channel] + firstCmyk[3]
                    let lastSum  = lastCmyk[channel] + lastCmyk[3]
                    if (firstSum < 1 and lastSum > 1) or (firstSum > 1 and lastSum < 1)
                    {
                        let fraction = (1 - firstSum) / (lastSum - firstSum)
                        changes[count] = segmentStart + (segmentEnd - segmentStart) * fraction
                        count += 1
                    }
                }
            }
        }

        for value in changes[until count] where value > first and value < last
        {
            brush.addGradientStop(cast(f32, (value - first) / (last - first)), linearShadingColor(source, value))
        }
    }

    brush.addGradientStop(1, linearShadingColor(source, last))
}

// A stitching function (FunctionType 3) over linear pieces: `bounds` splits `domain` into
// `pieces.count` intervals and `encode` holds the input range each piece sees.
internal struct ShadingStitch
{
    domain: [2] f64
    bounds: Array!{f64}
    encode: Array!{f64}
    pieces: Array!{LinearShadingFunction}
}

private const MaxStitchPieces = 256_u64

// Reads a stitching function whose pieces are all linear functions in `channels` components.
private func readStitchedShadingFunction(parser: *PdfParser, node: u32, channels: u64)->ShadingStitch
{
    if parser.integer(parser.dict(node, "FunctionType"), -1) != 3
    {
        return {}
    }

    var result: #returntype
    if not shadingNumbers(parser, parser.dict(node, "Domain"), result.domain) or result.domain[0] >= result.domain[1]
    {
        return {}
    }

    let functions = parser.dict(node, "Functions")
    if functions == InvalidNode or parser.nodes[functions].kind != .Array
    {
        return {}
    }

    let count = parser.nodes[functions].values.count
    if not count or count > MaxStitchPieces
    {
        return {}
    }

    var bounds: Array!{f64}
    bounds.resize(count - 1)
    if count > 1 and not shadingNumbers(parser, parser.dict(node, "Bounds"), bounds.toSlice())
    {
        return {}
    }

    var encode: Array!{f64}
    encode.resize(count * 2)
    if not shadingNumbers(parser, parser.dict(node, "Encode"), encode.toSlice())
    {
        return {}
    }

    var previous = result.domain[0]
    for value in bounds
    {
        if value < previous or value > result.domain[1]
        {
            return {}
        }

        previous = value
    }

    for index in count
    {
        let piece = readLinearShadingFunction(parser, parser.resolve(parser.nodes[functions].values[index]), channels)
        if not piece.channels
        {
            return {}
        }

        result.pieces.add(piece)
    }

    result.bounds = #move bounds
    result.encode = #move encode
    return #move result
}

// Adds a circle of four cubic curves, running clockwise on the page or the other way.
private func addShadingCircle(path: *LinePath, center: Vector2, radius: f32, clockwise: bool)
{
    const Handle = 0.5522847498_f32
    let reach = radius * Handle
    let side  = clockwise ? 1.0_f32 : -1.0_f32
    path.start(center.x, center.y - radius)
    path.bezierTo(center.x + side * radius, center.y, center.x + side * reach, center.y - radius, center.x + side * radius, center.y - reach)
    path.bezierTo(center.x, center.y + radius, center.x + side * radius, center.y + reach, center.x + side * reach, center.y + radius)
    path.bezierTo(center.x - side * radius, center.y, center.x - side * reach, center.y + radius, center.x - side * radius, center.y + reach)
    path.bezierTo(center.x, center.y - radius, center.x - side * radius, center.y - reach, center.x - side * reach, center.y - radius)
    path.close()
}

private struct ShadingPoint
{
    x, y: f64
}

private struct ShadingPolygon
{
    // The convex page rectangle can gain at most one vertex for each of the six cuts.
    points: [10] ShadingPoint
    count:  u64
}

private impl ShadingPolygon
{
    mtd add(point: ShadingPoint)->bool
    {
        if .count == 10
        {
            return false
        }

        .points[.count] = point
        .count += 1
        return true
    }
}

// Intersects the current convex polygon with one closed half-plane in page coordinates.
private func clipShadingPolygon(polygon: *ShadingPolygon, nx, ny, offset: f64)
{
    if not polygon.count
    {
        return
    }

    var clipped: ShadingPolygon
    var previous = polygon.points[polygon.count - 1]
    var before   = nx * previous.x + ny * previous.y + offset
    for point in polygon.points[until polygon.count]
    {
        let after = nx * point.x + ny * point.y + offset
        if (before < 0 and after > 0) or (before > 0 and after < 0)
        {
            let t = before / (before - after)
            let intersection = ShadingPoint{previous.x + (point.x - previous.x) * t,
                                            previous.y + (point.y - previous.y) * t}
            if not clipped.add(intersection)
            {
                polygon.count = 0
                return
            }
        }

        if after >= 0 and not clipped.add(point)
        {
            polygon.count = 0
            return
        }

        previous = point
        before   = after
    }

    deref polygon = clipped
}

// Adds the stops of a stitching function over the function inputs `first` to `last`.
private func addStitchedShadingStops(brush: *Brush, stitch: *const ShadingStitch, first, last: f64)
{
    let span = last - first
    if span <= 0
    {
        return
    }

    for index in stitch.pieces.count
    {
        let low   = index ? stitch.bounds[index - 1] : stitch.domain[0]
        let high  = index + 1 < stitch.pieces.count ? stitch.bounds[index] : stitch.domain[1]
        let since = Math.max(low, first)
        let upper = Math.min(high, last)
        if upper <= since
        {
            continue
        }

        // The piece reads its own input range, which can run backwards.
        let start = stitch.encode[index * 2]
        let end   = stitch.encode[index * 2 + 1]
        let scale = high > low ? (end - start) / (high - low) : 0.0
        let inA   = start + (since - low) * scale
        let inB   = start + (upper - low) * scale
        let at0   = (since - first) / span
        let at1   = (upper - first) / span

        var part: Brush
        addLinearShadingStops(ref part, ref stitch.pieces[index], Math.min(inA, inB), Math.max(inA, inB))
        if inA <= inB
        {
            for stop in part.gradientStops
            {
                brush.addGradientStop(cast(f32, at0 + stop.offset * (at1 - at0)), stop.color)
            }
        }
        else
        {
            for n in reversed(part.gradientStops.count)
            {
                let stop = part.gradientStops[n]
                brush.addGradientStop(cast(f32, at0 + (1 - stop.offset) * (at1 - at0)), stop.color)
            }
        }
    }
}

// The brush owns display stops. The PDF values preserve the same continuous function on save.
internal struct AxialShading
{
    brush:     Brush
    ctm:       Transform2
    pageSize:  Point
    coords:    [4] f64     // Axial endpoints, or center and radii for a concentric radial shading.
    isRadial:  bool
    bbox:      [4] f64
    domain:    [2] f64
    extend:    [2] bool
    hasBBox:   bool
    antialias: bool
    source:    LinearShadingFunction
    stitch:    ShadingStitch     // Pieces of a stitching function, whose first piece is `source`.
}

internal struct AxialShadingMark
{
    shading: AxialShading
    path:    LinePathList
    message: string = ""
    cause:   PageOmissionCause
}

internal func readGradientShading(parser: *PdfParser, resources: u32, name: string, ctm: Transform2, pageSize: Point, clip: Rectangle)->AxialShadingMark
    where result from nothing
    where ends parser
{
    if not name.count
    {
        return {}
    }

    return readGradientShadingNode(parser, resources, parser.dict(parser.dict(resources, "Shading"), name), ctm, pageSize, clip)
}

// Reads the shading dictionary `shading`, from a resource or from a shading pattern.
internal func readGradientShadingNode(parser: *PdfParser, resources: u32, shading: u32, ctm: Transform2, pageSize: Point, clip: Rectangle)->AxialShadingMark
    where ends parser
{
    if clip.isEmpty()
    {
        return {}
    }

    if shading == InvalidNode
    {
        return {message: "PDF shading resource is missing", cause: .Damaged}
    }

    let kind   = parser.integer(parser.dict(shading, "ShadingType"), -1)
    let radial = kind == 3
    if kind != 2 and not radial
    {
        return {message: "PDF shading type is unsupported", cause: .Unsupported}
    }

    let space  = parser.name(parser.dict(shading, "ColorSpace"))
    let spaces = parser.dict(resources, "ColorSpace")
    var channels: u64
    if space == "DeviceGray" and parser.dictRaw(spaces, "DefaultGray") == InvalidNode
    {
        channels = 1
    }
    else if space == "DeviceRGB" and parser.dictRaw(spaces, "DefaultRGB") == InvalidNode
    {
        channels = 3
    }
    else if space == "DeviceCMYK" and parser.dictRaw(spaces, "DefaultCMYK") == InvalidNode
    {
        channels = 4
    }
    else
    {
        return {message: "PDF shading color space is unsupported", cause: .Unsupported}
    }

    let coordinates = parser.dict(shading, "Coords")
    var coords: [4] f64
    if radial
    {
        var circles: [6] f64
        if not shadingNumbers(parser, coordinates, circles) or
           circles[0] != circles[3] or
           circles[1] != circles[4] or
           circles[2] < 0 or
           circles[5] <= circles[2]
        {
            return {message: "PDF radial shading needs increasing concentric circles", cause: .Unsupported}
        }

        coords = [circles[0], circles[1], circles[2], circles[5]]
    }
    else if not shadingNumbers(parser, coordinates, coords)
    {
        return {message: "PDF axial shading coordinates are invalid", cause: .Damaged}
    }

    var domain: [2] f64 = [0.0, 1.0]
    let domainId        = parser.dictRaw(shading, "Domain")
    if (domainId != InvalidNode and not shadingNumbers(parser, parser.resolve(domainId), domain)) or
       domain[0] > domain[1] or
       not Math.isFinite(domain[1] - domain[0])
    {
        return {message: "PDF shading domain is invalid", cause: .Damaged}
    }

    var extend: [2] bool
    let extendId = parser.dictRaw(shading, "Extend")
    if extendId != InvalidNode
    {
        let id = parser.resolve(extendId)
        if id == InvalidNode or parser.nodes[id].kind != .Array or parser.nodes[id].values.count != 2
        {
            return {message: "PDF shading extension flags are invalid", cause: .Damaged}
        }

        for index in 2
        {
            let value = parser.resolve(parser.nodes[id].values[index])
            if value == InvalidNode or parser.nodes[value].kind != .Boolean
            {
                return {message: "PDF shading extension flag is invalid", cause: .Damaged}
            }

            extend[index] = parser.boolean(value)
        }
    }

    // A radial shading that is not extended at an end leaves the area beyond its outer circle, or
    // inside its inner one, unpainted: the mark is then the ring, which a bounding box would cut.
    let ring = radial and (not extend[1] or (not extend[0] and coords[2] > 0))
    if ring and parser.dictRaw(shading, "BBox") != InvalidNode
    {
        return {message: "PDF radial shading with a bounding box is unsupported", cause: .Unsupported}
    }

    var source = readLinearShadingFunction(parser, parser.dict(shading, "Function"), channels)
    var stitch: ShadingStitch
    if not source.channels
    {
        let function = parser.dict(shading, "Function")
        stitch = readStitchedShadingFunction(parser, function, channels)
        if not stitch.pieces.count
        {
            // Sampled and calculator functions, and stitchings of any function, follow linear pieces.
            let general = ShadingFunction.read(parser, function, channels)
            stitch = general.approximate(channels, domain[0], domain[1])
        }

        if not stitch.pieces.count or
           domain[0] >= domain[1] or
           domain[0] < stitch.domain[0] or
           domain[1] > stitch.domain[1]
        {
            return {message: "PDF shading function could not be represented", cause: .Unsupported}
        }

        source = stitch.pieces[0]
    }

    let transform   = Transform2{ctm.m11, -ctm.m12, ctm.m21, -ctm.m22, ctm.tx, pageSize.y - ctm.ty}
    let m11         = cast(f64, transform.m11)
    let m12         = cast(f64, transform.m12)
    let m21         = cast(f64, transform.m21)
    let m22         = cast(f64, transform.m22)
    let tx          = cast(f64, transform.tx)
    let ty          = cast(f64, transform.ty)
    let determinant = m11 * m22 - m12 * m21
    if not determinant or not Math.isFinite(determinant)
    {
        return {message: "PDF shading transformation is singular", cause: .Unsupported}
    }

    let inverseX = ShadingPoint{m22 / determinant, -m21 / determinant}
    let inverseY = ShadingPoint{-m12 / determinant, m11 / determinant}
    let startX   = m11 * coords[0] + m21 * coords[1] + tx
    let startY   = m12 * coords[0] + m22 * coords[1] + ty
    let first    = Vector2{cast(f32, startX), cast(f32, startY)}
    if not first.isFinite()
    {
        return {message: "PDF shading position is not finite", cause: .Damaged}
    }

    var brush:  Brush
    var nx, ny: f64
    if radial
    {
        let scale = Math.abs(m11)
        if m12 or m21 or scale != Math.abs(m22)
        {
            return {message: "PDF radial shading transformation is unsupported", cause: .Unsupported}
        }

        let inner = cast(f32, coords[2] * scale)
        let outer = cast(f32, coords[3] * scale)
        if not Math.isFinite(outer) or outer - inner <= 0.000001
        {
            return {message: "PDF radial shading extent is invalid", cause: .Damaged}
        }

        brush.type = .RadialGradient
        brush.gradientStart   = first
        brush.gradientRadius0 = inner
        brush.gradientRadius1 = outer
    }
    else
    {
        let dx      = coords[2] - coords[0]
        let dy      = coords[3] - coords[1]
        let squared = dx * dx + dy * dy
        if not squared or not Math.isFinite(squared)
        {
            return {message: "PDF axial shading extent is invalid", cause: .Damaged}
        }

        // Under a shear, transforming only the endpoints would rotate the level lines.
        nx = inverseX.x * (dx / squared) + inverseY.x * (dy / squared)
        ny = inverseX.y * (dx / squared) + inverseY.y * (dy / squared)
        let normalSquared = nx * nx + ny * ny
        if not normalSquared or not Math.isFinite(normalSquared)
        {
            return {message: "PDF axial shading transformation is unsupported", cause: .Unsupported}
        }

        let last        = Vector2{cast(f32, startX + nx / normalSquared), cast(f32, startY + ny / normalSquared)}
        let brushLength = (last - first).lengthSquared()
        if not last.isFinite() or brushLength <= 0.000001 or not Math.isFinite(brushLength)
        {
            return {message: "PDF axial shading is too small to represent", cause: .Unsupported}
        }

        brush.type          = .LinearGradient
        brush.gradientStart = first
        brush.gradientEnd   = last
    }

    var polygon: ShadingPolygon
    polygon.points[0] = {cast(f64, clip.x), cast(f64, clip.y)}
    polygon.points[1] = {cast(f64, clip.right()), cast(f64, clip.y)}
    polygon.points[2] = {cast(f64, clip.right()), cast(f64, clip.bottom())}
    polygon.points[3] = {cast(f64, clip.x), cast(f64, clip.bottom())}
    polygon.count     = 4
    let origin = nx * startX + ny * startY
    if not radial and not extend[0]
    {
        clipShadingPolygon(ref polygon, nx, ny, -origin)
    }

    if not radial and not extend[1]
    {
        clipShadingPolygon(ref polygon, -nx, -ny, 1 + origin)
    }

    let bbox = parser.dictRaw(shading, "BBox")
    var box: [4] f64
    if bbox != InvalidNode
    {
        if not shadingNumbers(parser, parser.resolve(bbox), box) or box[0] == box[2] or box[1] == box[3]
        {
            return {message: "PDF shading bounding box is invalid", cause: .Damaged}
        }

        let xOrigin = inverseX.x * tx + inverseX.y * ty
        let yOrigin = inverseY.x * tx + inverseY.y * ty
        clipShadingPolygon(ref polygon, inverseX.x, inverseX.y, -xOrigin - Math.min(box[0], box[2]))
        clipShadingPolygon(ref polygon, -inverseX.x, -inverseX.y, xOrigin + Math.max(box[0], box[2]))
        clipShadingPolygon(ref polygon, inverseY.x, inverseY.y, -yOrigin - Math.min(box[1], box[3]))
        clipShadingPolygon(ref polygon, -inverseY.x, -inverseY.y, yOrigin + Math.max(box[1], box[3]))
    }

    if polygon.count < 3
    {
        return {}
    }

    var result: #returntype
    if ring
    {
        // The outer circle is clockwise like the page rectangle, so an inner circle drawn the other
        // way cuts a hole in either under the nonzero rule.
        let scale = cast(f32, Math.abs(m11))
        if not extend[1]
        {
            addShadingCircle(result.path.newPath(), first, cast(f32, coords[3]) * scale, true)
        }
        else
        {
            let path = result.path.newPath()
            for point, index in polygon.points[until polygon.count]
            {
                if not index
                {
                    path.start(cast(f32, point.x), cast(f32, point.y))
                }
                else
                {
                    path.lineTo(cast(f32, point.x), cast(f32, point.y))
                }
            }

            path.close()
        }

        if not extend[0] and coords[2] > 0
        {
            addShadingCircle(result.path.newPath(), first, cast(f32, coords[2]) * scale, false)
        }
    }
    else
    {
        let path = result.path.newPath()
        for point, index in polygon.points[until polygon.count]
        {
            let x = cast(f32, point.x)
            let y = cast(f32, point.y)
            if not index
            {
                path.start(x, y)
            }
            else
            {
                path.lineTo(x, y)
            }
        }

        path.close()
    }

    if stitch.pieces.count
    {
        addStitchedShadingStops(ref brush, ref stitch, domain[0], domain[1])
    }
    else
    {
        addLinearShadingStops(ref brush, ref source, domain[0], domain[1])
    }

    result.shading.brush     = #move brush
    result.shading.isRadial  = radial
    result.shading.ctm       = ctm
    result.shading.pageSize  = pageSize
    result.shading.coords    = coords
    result.shading.bbox      = box
    result.shading.domain    = domain
    result.shading.extend    = extend
    result.shading.hasBBox   = bbox != InvalidNode
    result.shading.antialias = parser.boolean(parser.dict(shading, "AntiAlias"))
    result.shading.source    = source
    result.shading.stitch    = #move stitch
    return #move result
}
