#global namespace Pdf

using Core, Core.Errors, Core.Math, Pixel, Core.Directory

// What a page decode keeps of its content stream.
//
// A display needs every mark. A search or a copy reads the text alone, and reading it must not
// cost the images, the paths, the clips and the masks around it: on this corpus an image costs
// what a thousand text runs cost. A text-only decode produces the same text items, in the same
// order and with the same geometry, as a complete one, so the text a search finds on a page is
// byte for byte the text the displayed page indexes.
internal enum PageDecode
{
    Complete     // Every mark: what a display paints.
    TextOnly     // The text runs alone, with their geometry: what a search or a copy reads.
}

// Everything a content stream can set before it paints.
//
// `q` and `Q` push and pop a whole value of this type, which is why it owns its color
// spaces rather than pointing at them.
private struct GraphicsState
{
    ctm:                 Transform2 = Transform2.Identity
    fillColor:           Color      = Color.fromArgb(Argb.Black)
    strokeColor:         Color      = Color.fromArgb(Argb.Black)
    strokeWidth:         f32        = 1
    strokeStyle:         PathStrokeStyle
    fillSpace:           ImageSpace
    strokeSpace:         ImageSpace
    coloredPatternSpace: bool
    patternComponents:   u32
    fillPattern:         u32        = InvalidNode

    fontName:    String
    fontSize:    f32 = 12
    charSpacing: f32
    wordSpacing: f32
    horizScale:  f32 = 1
    leading:     f32
    rise:        f32
    renderMode:  s64

    textMatrix: Transform2 = Transform2.Identity
    lineMatrix: Transform2 = Transform2.Identity

    // Constant alpha, blend mode, and soft mask, from `/ca`, `/CA`, `/BM` and `/SMask`.
    //
    // These are what a document sets a watermark, an overlay, and a feathered shadow with. A mark
    // painted without them arrives at full strength over what it was meant to let through.
    fillAlpha:   f32 = 1
    strokeAlpha: f32 = 1
    blend:       BlendingMode = .Alpha
    softMask:    SoftMaskRef

    // Region every mark is confined to, in the page's own top-left coordinates.
    //
    // A clip is bounded by its enclosing rectangle, which is exact for the axis-aligned
    // rectangles clip paths and form bounding boxes are almost always written as, and
    // conservative otherwise: it can leave a mark that a shaped clip would have removed,
    // and never removes one the page meant to show.
    clip:    Math.Rectangle
    hasClip: bool

    // Shape the clip has beyond its rectangle, as the page records it, once a `W` has marked a
    // path that is not an axis-aligned rectangle.
    clipPath: u32 = InvalidClipPath
}

impl GraphicsState
{
    // Narrows the clip to `rect`, which is what nesting a clip inside another means.
    mtd intersectClip(rect: Math.Rectangle)
    {
        if not .hasClip
        {
            .clip    = rect
            .hasClip = true
            return
        }

        .clip.intersect(rect)
    }
}

// Returns the page-space rectangle enclosing a form's bounding box under `state`.
private func transformedBounds(state: *const GraphicsState, page: *const Page, x0, y0, x1, y1: f32)->Math.Rectangle
{
    let corners: [4] Vector2 = [
        transformPoint(state, page, x0, y0),
        transformPoint(state, page, x1, y0),
        transformPoint(state, page, x1, y1),
        transformPoint(state, page, x0, y1)]

    var minX = corners[0].x
    var minY = corners[0].y
    var maxX = corners[0].x
    var maxY = corners[0].y
    for corner in corners
    {
        minX = Math.min(minX, corner.x)
        minY = Math.min(minY, corner.y)
        maxX = Math.max(maxX, corner.x)
        maxY = Math.max(maxY, corner.y)
    }

    return Math.Rectangle{minX, minY, maxX - minX, maxY - minY}
}

private func transformPoint(state: *const GraphicsState, page: *const Page, x, y: f32)->Vector2
{
    let point = state.ctm.transformPoint(Math.Vector2{x, y})
    return Math.Vector2{point.x, page.height - point.y}
}

// One operand waiting for the operator that consumes it.
//
// Numbers are almost every operand a content stream carries, and a number is its value. Giving
// each one a parser node instead costs a hash table, two arrays and a string it never uses, and
// leaves the content parser's node table holding the whole stream at once.
internal struct ContentOperand
{
    number: f32
    node:   u32 = InvalidNode
}

// Reads one number straight out of a content stream, without building a node for it.
private func parseContentNumber(content: *PdfParser)->f32
{
    let bytes = content.bytes
    var pos   = content.pos
    var sign  = 1.0_f32
    if pos < bytes.count and (bytes[pos] == '+' or bytes[pos] == '-')
    {
        if bytes[pos] == '-'
        {
            sign = -1
        }

        pos += 1
    }

    var value = 0.0_f32
    while pos < bytes.count and isDigit(bytes[pos])
    {
        value = value * 10 + cast(f32, (bytes[pos] - '0'))
        pos   += 1
    }

    if pos < bytes.count and bytes[pos] == '.'
    {
        pos += 1
        var scale = 0.1_f32
        while pos < bytes.count and isDigit(bytes[pos])
        {
            value += scale * cast(f32, (bytes[pos] - '0'))
            scale *= 0.1
            pos   += 1
        }
    }

    content.pos = pos
    return sign * value
}

#[Swag.Inline]
private func readContentOperator(content: *PdfParser)->string
{
    let start = content.pos
    let bytes = content.bytes
    while content.pos < bytes.count and not isDelimiter(bytes[content.pos])
    {
        content.pos += 1
    }

    if content.pos == start
    {
        content.pos += 1
        return ""
    }

    return Swag.makeString(bytes.buffer + start, content.pos - start)
}

private func prepareFormSyntax(bytes: [..] const u8)->FormSyntax
{
    var content = PdfParser{bytes: bytes}
    var result: #returntype
    var first:  u32
    while content.pos < bytes.count
    {
        content.skip()
        if content.pos == bytes.count
        {
            break
        }

        let c = bytes[content.pos]
        if isDigit(c) or c == '+' or c == '-' or c == '.'
        {
            if result.operands.count == 128
            {
                return {}
            }

            result.operands.add({number: parseContentNumber(ref content), node: InvalidNode})
            continue
        }

        // Complex values and inline images keep the normal parser, which can resolve
        // operands and consume binary data after BI.
        if c == '/' or c == '(' or c == '[' or c == '<'
        {
            return {}
        }

        let token = readContentOperator(ref content)

        // Unexpected delimiters must go through the interpreter's error recovery.
        if not token.count
        {
            return {}
        }

        if token == "BI" or result.commands.count == 64
        {
            return {}
        }

        let size  = cast(u32, token.count)
        let count = cast(u32, result.operands.count) - first
        result.commands.add({offset: cast(u32, content.pos) - size, size: size, first: first, count: count})
        first += count
    }

    return #move result
}

private func cachedFormSyntax(parser: *PdfParser, formId: u32, bytes: [..] const u8)->maybe *const FormSyntax
{
    if not bytes.count or bytes.count > 512
    {
        return null
    }

    if let entry = parser.formSyntaxCache.tryFind(formId)
    {
        // A form painted only once uses the ordinary parser without a second scan.
        if not entry.value.checked
        {
            entry.value         = #move prepareFormSyntax(bytes)
            entry.value.checked = true
        }

        return entry.value.commands.count ? ref entry.value : null
    }

    if parser.formSyntaxCache.count < 128
    {
        discard parser.formSyntaxCache.add(formId, {})
    }

    return null
}

private func operandNumber(parser: *PdfParser, operands: [..] const ContentOperand, index: u64)->f32
{
    if index >= operands.count
    {
        return 0
    }

    let operand = operands[index]
    if operand.node == InvalidNode
    {
        return operand.number
    }

    let value = parser.number(operand.node)
    return value < 0 ? -cast(f32, (-value)) : cast(f32, value)
}

// Returns the node of one operand, for the few operators that need more than a number.
private func operandNode(operands: [..] const ContentOperand, index: u64)->u32
{
    if index >= operands.count
    {
        return InvalidNode
    }

    return operands[index].node
}

// Returns one operand as a whole number, or reports that it is not one.
private func operandInteger(parser: *PdfParser, operands: [..] const ContentOperand, index: u64)->struct { value: s64, found: bool }
{
    var result: #returntype
    if index >= operands.count
    {
        return result
    }

    let operand = operands[index]
    if operand.node == InvalidNode
    {
        if operand.number != Math.trunc(operand.number) or not Math.isFinite(operand.number)
        {
            return result
        }

        result.value = cast(s64, operand.number)
        result.found = true
        return result
    }

    let id = parser.resolve(operand.node)
    if id == InvalidNode or parser.nodes[id].kind != .Integer
    {
        return result
    }

    result.value = parser.nodes[id].integer
    result.found = true
    return result
}

private func nodeNumber(parser: *PdfParser, nodeId: u32)->f32
{
    let value = parser.number(nodeId)
    return value < 0 ? -cast(f32, (-value)) : cast(f32, value)
}

// Collects the trailing numeric operands of a color operator.
private func colorComponents(parser: *PdfParser, operands: [..] const ContentOperand, target: [..] f32)->u32
{
    var count = 0_u64
    while count < operands.count and count < target.count
    {
        let operand = operands[operands.count - count - 1]
        if operand.node != InvalidNode
        {
            let id = parser.resolve(operand.node)
            if id == InvalidNode or (parser.nodes[id].kind != .Integer and parser.nodes[id].kind != .Real)
            {
                break
            }
        }

        count += 1
    }

    for i in count
    {
        target[i] = operandNumber(parser, operands, operands.count - count + i)
    }

    return cast(u32, count)
}

private func currentPath(path: *LinePathList, current: *maybe *LinePath, start: Vector2)->*LinePath
{
    let result = path.newPath()
    result.start(start.x, start.y)
    deref current = result
    return result
}

// Largest distance between two coordinates that still reads as the same edge of a rectangle.
private const RectangleEpsilon = 0.001_f32

// Reports whether a path is one closed axis-aligned rectangle, the shape almost every clip is.
private func isAxisAlignedRectangle(path: *const LinePathList)->bool
{
    if path.count() != 1
    {
        return false
    }

    // Four corners: the start and three lines, or four lines when the last returns to the start.
    let contour = path.at(0)
    var corners: [5] Vector2
    corners[0] = contour.startPoint
    var count = 1_u64
    for elem in contour.elements
    {
        if elem.type != .Line or count >= corners.count
        {
            return false
        }

        corners[count] = elem.position
        count += 1
    }

    if count == 5
    {
        if not corners[4].isEqualEpsilon(corners[0], RectangleEpsilon)
        {
            return false
        }

        count = 4
    }

    if count != 4
    {
        return false
    }

    // Every edge runs along one axis and none is a point, which is what makes four of them a
    // rectangle once they close.
    for i in 4_u64
    {
        let a          = corners[i]
        let b          = corners[(i + 1) % 4]
        let horizontal = Math.isEqualEpsilon(a.y, b.y, RectangleEpsilon)
        let vertical   = Math.isEqualEpsilon(a.x, b.x, RectangleEpsilon)
        if horizontal == vertical
        {
            return false
        }
    }

    return true
}

// Narrows the graphics state to the next path marked by a `W` or `W*` operator.
private func applyPendingClip(page: *Page, state: *GraphicsState, path: *LinePathList, evenOdd: bool, pending: *bool, decode: PageDecode)
{
    if not deref pending
    {
        return
    }

    deref pending = false
    if decode == .TextOnly or not path.count()
    {
        return
    }

    state.intersectClip(path.controlBounds())
    if isAxisAlignedRectangle(path)
    {
        return
    }

    var shape: LinePathList = deref path
    state.clipPath = page.addClipPath(#move shape, evenOdd, state.clipPath)
}

private func makePathMark(state: *const GraphicsState, fill, stroke, evenOdd: bool)->Item
{
    var result = Item.createPath()
    result.hasFill     = fill
    result.hasStroke   = stroke
    result.evenOddFill = evenOdd
    result.fillColor   = dimmed(state.fillColor, state.fillAlpha)
    result.strokeColor = dimmed(state.strokeColor, state.strokeAlpha)
    result.strokeWidth = state.strokeWidth
    result.strokeStyle = state.strokeStyle
    result.clip        = state.clip
    result.hasClip     = state.hasClip
    result.clipPath    = state.clipPath
    return #move result
}

private func appendPathItem(parser: *PdfParser, page: *Page, path: *LinePathList, state: *const GraphicsState, fill, stroke, close: bool, depth: u32, decode: PageDecode, evenOdd = false)
{
    if not path.count()
    {
        return
    }

    // A paint operation whose color space could not be reduced paints nothing rather than a
    // color of this module's own choosing, and a text extraction keeps no path at all.
    let paintFill   = fill and not state.fillSpace.unsupported
    let paintStroke = stroke and not state.strokeSpace.unsupported
    if decode == .TextOnly or (not paintFill and not paintStroke)
    {
        path.clear()
        return
    }

    if close
    {
        if path.count()
        {
            path.atMutable(path.count() - 1).close()
        }
    }

    var item = makePathMark(state, paintFill, paintStroke, evenOdd)
    item.path = #move deref path

    appendPaintedItem(parser, page, state, #move item, depth, decode)
    Swag.init(path, 1)
}

private struct RectangularTilingPattern
{
    mark:         Math.Rectangle
    secondMark:   Math.Rectangle
    extent:       Math.Rectangle
    markCount:    u32
    xStep, yStep: f64
    color:        Color
    uncolored:    bool
}

private func patternBaseComponents(parser: *PdfParser, resourcesId: u32, name: string)->u32
{
    let id = parser.dict(parser.dict(resourcesId, "ColorSpace"), name)
    if id == InvalidNode or parser.nodes[id].kind != .Array
    {
        return 0
    }

    let values = parser.nodes[id].values
    if values.count != 2 or parser.name(values[0]) != "Pattern"
    {
        return 0
    }

    switch parser.name(values[1])
    {
    case "DeviceGray": return 1
    case "DeviceRGB":  return 3
    default: return 0
    }
}

private func isColoredPatternSpace(parser: *PdfParser, resourcesId: u32, name: string)->bool
{
    if name == "Pattern"
    {
        return true
    }

    let id = parser.dict(parser.dict(resourcesId, "ColorSpace"), name)
    if parser.name(id) == "Pattern"
    {
        return true
    }

    if id == InvalidNode or parser.nodes[id].kind != .Array
    {
        return false
    }

    let values = parser.nodes[id].values
    return values.count == 1 and parser.name(values[0]) == "Pattern"
}

private struct TilingCell
{
    rect:       Math.Rectangle
    secondRect: Math.Rectangle
    rectCount:  u32
    color:      Color
}

private func placeTilingMark(matrix: Transform2, rect: Math.Rectangle, pageHeight: f32)->Math.Rectangle
{
    let topLeft     = matrix.transformPoint({rect.x, rect.bottom()})
    let bottomRight = matrix.transformPoint({rect.right(), rect.y})
    return {topLeft.x, pageHeight - topLeft.y, bottomRight.x - topLeft.x, topLeft.y - bottomRight.y}
}

// PaintType 2 cells inherit their tint from the scn operator. Keep this parser
// limited to one or two independently filled rectangles; reject all other operators.
private func readUncoloredTilingCell(bytes: [..] const u8)->TilingCell
{
    var content = PdfParser{bytes: bytes}
    var values:        [4] f32
    var count:         u64
    var rectCount:     u32
    var awaitingFill:  bool
    var first, second: Math.Rectangle
    for
    {
        content.skip()
        if content.pos == bytes.count
        {
            if not awaitingFill and rectCount > 0
            {
                return {first, second, rectCount, {}}
            }

            return {}
        }

        let c = bytes[content.pos]
        if isDigit(c) or c == '+' or c == '-' or c == '.'
        {
            if awaitingFill or count == values.count
            {
                return {}
            }

            var digit = content.pos + (c == '+' or c == '-' ? 1 : 0)
            if digit < bytes.count and bytes[digit] == '.'
            {
                digit += 1
            }

            let value = parseContentNumber(ref content)
            if digit >= content.pos or
               not isDigit(bytes[digit]) or
               not Math.isFinite(value) or
               (content.pos < bytes.count and not isDelimiter(bytes[content.pos]))
            {
                return {}
            }

            values[count] = value
            count         += 1
            continue
        }

        let op = readContentOperator(ref content)
        if awaitingFill
        {
            if count or (op != "f" and op != "F" and op != "f*")
            {
                return {}
            }

            awaitingFill = false
            rectCount    += 1
            continue
        }

        if op != "re" or count != 4 or rectCount == 2 or values[2] <= 0 or values[3] <= 0
        {
            return {}
        }

        var rect = Math.Rectangle{values[0], values[1], values[2], values[3]}
        if not Math.isFinite(rect.right()) or not Math.isFinite(rect.bottom())
        {
            return {}
        }

        if rectCount == 0
        {
            first = rect
        }
        else
        {
            second = rect
        }

        count        = 0
        awaitingFill = true
    }
}

// Validates the whole cell before lowering it to a rectangle. A skipped paint operator
// in the general content parser could otherwise make a complex cell look like this subset.
private func readTilingCell(bytes: [..] const u8)->TilingCell
{
    var content = PdfParser{bytes: bytes}
    var values: [4] f32
    var count:  u64
    var phase:  u32
    var rect:   Math.Rectangle
    var color:  Color
    for
    {
        content.skip()
        if content.pos == bytes.count
        {
            if phase == 3 and not count
            {
                return {rect, {}, 1, color}
            }

            return {}
        }

        let c = bytes[content.pos]
        if isDigit(c) or c == '+' or c == '-' or c == '.'
        {
            if count == values.count or phase == 3
            {
                return {}
            }

            var digit = content.pos + (c == '+' or c == '-' ? 1 : 0)
            if digit < bytes.count and bytes[digit] == '.'
            {
                digit += 1
            }

            let value = parseContentNumber(ref content)
            if digit >= content.pos or
               not isDigit(bytes[digit]) or
               not Math.isFinite(value) or
               (content.pos < bytes.count and not isDelimiter(bytes[content.pos]))
            {
                return {}
            }

            values[count] = value
            count         += 1
            continue
        }

        let op = readContentOperator(ref content)
        switch phase
        {
        case 0:
            if op == "g" and count == 1
            {
                color = grayColor(values[0])
            }
            else if op == "rg" and count == 3
            {
                color = rgbColor(values[0], values[1], values[2])
            }
            else if op == "k" and count == 4
            {
                color = cmykColor(values[0], values[1], values[2], values[3])
            }
            else
            {
                return {}
            }

        case 1:
            if op != "re" or count != 4 or values[2] <= 0 or values[3] <= 0
            {
                return {}
            }

            rect = {values[0], values[1], values[2], values[3]}
            if not Math.isFinite(rect.right()) or not Math.isFinite(rect.bottom())
            {
                return {}
            }

        case 2:
            if count or (op != "f" and op != "F" and op != "f*")
            {
                return {}
            }

        default:
            return {}
        }

        count = 0
        phase += 1
    }
}

private func readRectangularTilingPattern(parser: *PdfParser, id: u32, base: Transform2, pageHeight: f32)->RectangularTilingPattern
{
    let paintType = parser.integer(parser.dict(id, "PaintType"))
    if parser.integer(parser.dict(id, "PatternType")) != 1 or
       (paintType != 1 and paintType != 2) or
       parser.integer(parser.dict(id, "TilingType")) != 1
    {
        return {}
    }

    let box = parser.dict(id, "BBox")
    if box == InvalidNode or parser.nodes[box].kind != .Array or parser.nodes[box].values.count != 4
    {
        return {}
    }

    var edges: [4] f32
    for value, index in parser.nodes[box].values
    {
        edges[index] = cast(f32, parser.number(value, Swag.F64.NaN))
        if not Math.isFinite(edges[index])
        {
            return {}
        }
    }

    let bbox  = Math.Rectangle{edges[0], edges[1], edges[2] - edges[0], edges[3] - edges[1]}
    let xStep = parser.number(parser.dict(id, "XStep"))
    let yStep = parser.number(parser.dict(id, "YStep"))
    if bbox.width <= 0 or
       bbox.height <= 0 or
       not Math.isFinite(xStep) or
       not Math.isFinite(yStep) or
       xStep < bbox.width or
       yStep < bbox.height
    {
        return {}
    }

    var matrix    = Transform2.Identity
    let transform = parser.dict(id, "Matrix")
    if transform != InvalidNode
    {
        if parser.nodes[transform].kind != .Array or parser.nodes[transform].values.count != 6
        {
            return {}
        }

        var values: [6] f32
        for value, index in parser.nodes[transform].values
        {
            values[index] = cast(f32, parser.number(value, Swag.F64.NaN))
            if not Math.isFinite(values[index])
            {
                return {}
            }
        }

        matrix = {values[0], values[1], values[2], values[3], values[4], values[5]}
        if matrix.m12 or matrix.m21 or matrix.m11 <= 0 or matrix.m22 <= 0
        {
            return {}
        }
    }

    // The grid follows the initial coordinate system of the page or Form, even if a
    // subsequent cm transforms the path that is filled.
    matrix.multiply(base)
    if matrix.m12 or matrix.m21 or matrix.m11 <= 0 or matrix.m22 <= 0
    {
        return {}
    }

    let scaledXStep = xStep * matrix.m11
    let scaledYStep = yStep * matrix.m22
    if not Math.isFinite(scaledXStep) or
       not Math.isFinite(scaledYStep) or
       scaledXStep < Swag.F64.MinNormal or
       scaledYStep < Swag.F64.MinNormal
    {
        return {}
    }

    const MaxCellBytes = 512_u64
    var bytes = parser.nodes[id].stream
    if not bytes.count or bytes.count > MaxCellBytes
    {
        return {}
    }

    var owned: Array!{u8}
    let filterId = parser.dictRaw(id, "Filter")
    if filterId != InvalidNode
    {
        let filter = parser.name(filterId)
        if (filter != "FlateDecode" and filter != "Fl") or parser.dictRaw(id, "DecodeParms") != InvalidNode
        {
            return {}
        }

        var zlib: Compress.ZLib
        catch { owned = #move try zlib.decompress(bytes, maxOutputSize: MaxCellBytes) }
        bytes = owned.toSlice()
    }

    let cell = paintType == 1 ? readTilingCell(bytes) : readUncoloredTilingCell(bytes)
    if cell.rectCount == 0
    {
        return {}
    }

    var mark = Math.Rectangle.intersect(cell.rect, bbox)
    var secondMark: Math.Rectangle
    if cell.rectCount == 2
    {
        secondMark = Math.Rectangle.intersect(cell.secondRect, bbox)
    }

    if mark.width <= 0 or
       mark.height <= 0 or
       (cell.rectCount == 2 and (secondMark.width <= 0 or secondMark.height <= 0))
    {
        return {}
    }

    var extent = mark
    if cell.rectCount == 2
    {
        let left = Math.min(mark.x, secondMark.x)
        let top  = Math.min(mark.y, secondMark.y)
        extent = {left, top, Math.max(mark.right(), secondMark.right()) - left,
                  Math.max(mark.bottom(), secondMark.bottom()) - top}
    }

    let placed       = placeTilingMark(matrix, mark, pageHeight)
    let placedSecond = cell.rectCount == 2 ? placeTilingMark(matrix, secondMark, pageHeight) : Math.Rectangle{}
    let placedExtent = placeTilingMark(matrix, extent, pageHeight)
    if not Math.isFinite(placed.x) or
       not Math.isFinite(placed.y) or
       not Math.isFinite(placed.right()) or
       not Math.isFinite(placed.bottom()) or
       not Math.isFinite(placedExtent.x) or
       not Math.isFinite(placedExtent.y) or
       not Math.isFinite(placedExtent.right()) or
       not Math.isFinite(placedExtent.bottom()) or
       placed.width <= 0 or
       placed.height <= 0 or
       placedExtent.width <= 0 or
       placedExtent.height <= 0 or
       (cell.rectCount == 2 and
        (not Math.isFinite(placedSecond.x) or
         not Math.isFinite(placedSecond.y) or
         not Math.isFinite(placedSecond.right()) or
         not Math.isFinite(placedSecond.bottom()) or
         placedSecond.width <= 0 or
         placedSecond.height <= 0))
    {
        return {}
    }

    return {placed, placedSecond, placedExtent, cell.rectCount, scaledXStep, scaledYStep, cell.color, paintType == 2}
}

// Fills a rectangle with the cells of a tiling pattern made of one or two rectangles, as one
// path. Returns whether it painted or recognized the pattern; any other pattern is left to
// [[appendTilingPattern]].
private func appendRectangularTiling(parser: *PdfParser, page: *Page, state: *const GraphicsState, base: Transform2, path: *const LinePathList, cache: *HashTable!{u32, RectangularTilingPattern}, remaining: *u64)->bool
{
    if state.fillAlpha != 1 or
       state.blend != .Alpha or
       state.softMask.isActive() or
       state.clipPath != InvalidClipPath or
       not deref remaining or
       not isAxisAlignedRectangle(path)
    {
        return false
    }

    var clip = Math.Rectangle.intersect(path.controlBounds(), {0, 0, page.width, page.height})
    if state.hasClip
    {
        clip.intersect(state.clip)
    }

    if clip.width <= 0 or clip.height <= 0
    {
        return true
    }

    let id = state.fillPattern
    if not cache.tryFind(id)
    {
        if cache.count >= 32
        {
            return false
        }

        cache[id] = readRectangularTilingPattern(parser, id, base, page.height)
    }

    let pattern = cache[id]
    if not pattern.extent.width
    {
        return false
    }

    // A translated interval has positive intersection for exactly the integer tile
    // indices within these bounds. In top-left page coordinates Y counts upwards in
    // index as it moves down the page, the reverse of the authored pattern index.
    let mark   = pattern.extent
    let left   = Math.floor((cast(f64, clip.x) - mark.right()) / pattern.xStep) + 1
    let right  = Math.ceil((cast(f64, clip.right()) - mark.x) / pattern.xStep)
    let top    = Math.floor((cast(f64, clip.y) - mark.bottom()) / pattern.yStep) + 1
    let bottom = Math.ceil((cast(f64, clip.bottom()) - mark.y) / pattern.yStep)
    const MaxTileIndex = 1_000_000_000.0
    const MaxFillTiles = 512_u64
    if not (left >= -MaxTileIndex and
            top >= -MaxTileIndex and
            right <= MaxTileIndex and
            bottom <= MaxTileIndex and
            left < right and
            top < bottom)
    {
        return true
    }

    // More tiles than one path can hold go to the general pattern, which replays or averages them.
    if (right - left) * (bottom - top) > Math.min(MaxFillTiles, deref remaining)
    {
        return false
    }

    var item = #move makePathMark(state, true, false, false)
    item.fillColor = pattern.uncolored ? state.fillColor : pattern.color
    item.hasClip   = false
    for y in cast(s64, top) until cast(s64, bottom)
    {
        for x in cast(s64, left) until cast(s64, right)
        {
            for markIndex in pattern.markCount
            {
                let source = markIndex == 0 ? pattern.mark : pattern.secondMark
                var tile   = source
                tile.x = cast(f32, cast(f64, source.x) + x * pattern.xStep)
                tile.y = cast(f32, cast(f64, source.y) + y * pattern.yStep)
                if not Math.isFinite(tile.x) or
                   not Math.isFinite(tile.y) or
                   not Math.isFinite(tile.right()) or
                   not Math.isFinite(tile.bottom())
                {
                    return true
                }

                tile.intersect(clip)
                if tile.width > 0 and tile.height > 0
                {
                    let rectangle = item.path.newPath()
                    rectangle.start(tile.x, tile.y)
                    rectangle.lineTo(tile.right(), tile.y)
                    rectangle.lineTo(tile.right(), tile.bottom())
                    rectangle.lineTo(tile.x, tile.bottom())
                    rectangle.close()
                }
            }
        }
    }

    if item.path.count()
    {
        deref remaining -= cast(u64, (right - left) * (bottom - top))
        page.appendItem(#move item)
    }

    return true
}

// Paints the support of one axial or radial shading dictionary under `ctm` as a gradient mark.
private func appendShadingItem(parser: *PdfParser, page: *Page, state: *const GraphicsState, resourcesId: u32, shadingNode: u32, name: string, ctm: Transform2, depth: u32)
{
    if not state.fillAlpha
    {
        return
    }

    var clip = Math.Rectangle{0, 0, page.width, page.height}
    if state.hasClip
    {
        clip.intersect(state.clip)
    }

    var shading = #move readGradientShadingNode(parser, resourcesId, shadingNode, ctm, {page.width, page.height}, clip)
    if parser.keepPartial and shading.message.count
    {
        page.addOmission(.Shading, name, shading.cause, shading.message, clip)
    }

    if not shading.path.count()
    {
        return
    }

    if page.axialShadings.count >= Swag.U32.Max
    {
        if parser.keepPartial
        {
            var bounds = shading.path.controlBounds()
            bounds.intersect(clip)
            page.addOmission(.Shading, name, .Unsupported, "PDF shading resource limit exceeded", bounds)
        }

        return
    }

    var item = #move makePathMark(state, true, false, false)
    item.fillColor          = dimmed(Color.fromArgb(Argb.White), state.fillAlpha)
    item.path               = #move shading.path
    item.paintResourceIndex = cast(u32, page.axialShadings.count)
    item.hasAxialShading    = true
    page.axialShadings.add(#move shading.shading)
    item.blend = state.blend
    if state.softMask.isActive()
    {
        applyItemSoftMask(parser, page, ref state.softMask, ref item, depth)
        if not item.hasAxialShading or not item.fillColor.a
        {
            // This shading was just added and no other mark references it.
            discard page.axialShadings.popBack()
        }

        if not item.fillColor.a
        {
            return
        }
    }

    page.appendItem(#move item)
}

private func appendGradientShading(parser: *PdfParser, page: *Page, state: *const GraphicsState, resourcesId: u32, name: string, depth: u32)
{
    if not name.count
    {
        return
    }

    appendShadingItem(parser, page, state, resourcesId, parser.dict(parser.dict(resourcesId, "Shading"), name), name, state.ctm, depth)
}

// Reads a pattern's `/Matrix` and composes it with the coordinate system the pattern was
// selected in. Returns false for a matrix that is malformed or cannot be inverted.
private func patternMatrix(parser: *PdfParser, id: u32, base: Transform2, result: *Transform2)->bool
{
    var matrix    = Transform2.Identity
    let transform = parser.dict(id, "Matrix")
    if transform != InvalidNode
    {
        if parser.nodes[transform].kind != .Array or parser.nodes[transform].values.count != 6
        {
            return false
        }

        var values: [6] f32
        for value, index in parser.nodes[transform].values
        {
            values[index] = cast(f32, parser.number(value, Swag.F64.NaN))
            if not Math.isFinite(values[index])
            {
                return false
            }
        }

        matrix = {values[0], values[1], values[2], values[3], values[4], values[5]}
    }

    matrix.multiply(base)
    let determinant = cast(f64, matrix.m11) * cast(f64, matrix.m22) - cast(f64, matrix.m12) * cast(f64, matrix.m21)
    if not determinant or not Math.isFinite(determinant)
    {
        return false
    }

    deref result = matrix
    return true
}

// Narrows `state` to the shape a pattern is painted through: the rectangle around the path, and
// the path itself when it is more than a rectangle.
private func clipToPatternShape(page: *Page, state: *GraphicsState, path: *const LinePathList, evenOdd: bool)
{
    state.intersectClip(path.controlBounds())
    if not isAxisAlignedRectangle(path)
    {
        var shape: LinePathList = deref path
        state.clipPath = page.addClipPath(#move shape, evenOdd, state.clipPath)
    }
}

// A shading pattern paints the shading, under the pattern matrix, through the filled shape.
private func appendShadingPattern(parser: *PdfParser, page: *Page, resourcesId: u32, state: *const GraphicsState, base: Transform2, path: *const LinePathList, evenOdd: bool, depth: u32)
{
    let id = state.fillPattern
    var matrix: Transform2
    if not patternMatrix(parser, id, base, ref matrix)
    {
        reportPatternOmission(parser, page, state, path, .Damaged, "PDF shading pattern matrix is invalid")
        return
    }

    var local = deref state
    clipToPatternShape(page, ref local, path, evenOdd)
    appendShadingItem(parser, page, ref local, resourcesId, parser.dict(id, "Shading"), "", matrix, depth)
}

// Fills `path` with the color one cell of a tiling pattern averages to, over the share of its area
// the cell paints.
//
// This is what a pattern too fine or too large in tile count paints instead of its tiles: at the
// scale where a cell is a few pixels, the pattern is that color. The cell is rendered once, small,
// from its content stream. Returns false when the cell cannot be rendered.
private func appendAveragedTiling(parser: *PdfParser, page: *Page, resourcesId: u32, state: *const GraphicsState, path: *const LinePathList, evenOdd: bool, paintType: s64, left, bottom, right, top, xStep, yStep: f64, depth: u32)->bool fail
{
    const Side = 16.0_f32
    let width  = cast(f32, right - left)
    let height = cast(f32, top - bottom)
    if not Math.isFinite(width) or not Math.isFinite(height) or width <= 0 or height <= 0
    {
        return false
    }

    let id           = state.fillPattern
    let ownResources = parser.dict(id, "Resources")
    let resources    = ownResources != InvalidNode ? ownResources : resourcesId
    var scratch      = Page.create(width, height)
    if resources != InvalidNode
    {
        try decodeFonts(parser, ref scratch, resources, .Complete)
    }

    var cell: GraphicsState
    cell.ctm         = Transform2.createTranslation(cast(f32, -left), cast(f32, -bottom))
    cell.fillAlpha   = 1
    cell.strokeAlpha = 1
    if paintType == 2
    {
        cell.fillColor   = state.fillColor
        cell.strokeColor = state.fillColor
    }

    var owned: Array!{u8}
    let bytes = try formContent(parser, id, ref owned)
    try parseContent(parser, ref scratch, resources, bytes, .Complete, ref cell, depth + 1)

    // The cell over white and over black gives each pixel's coverage and its premultiplied color.
    let scale   = Side / Math.max(width, height)
    let onWhite = try renderPage(ref scratch, {scale: scale, background: Color.fromArgb(Argb.White)})
    let onBlack = try renderPage(ref scratch, {scale: scale, background: Color.fromArgb(Argb.Black)})
    var weight, red, green, blue: f64
    for y in onBlack.height
    {
        for x in onBlack.width
        {
            let light = onWhite.pixelColor(cast(s32, x), cast(s32, y))
            let dark  = onBlack.pixelColor(cast(s32, x), cast(s32, y))
            weight += 255.0 - cast(f64, cast(s32, light.g) - cast(s32, dark.g))
            red    += cast(f64, dark.r)
            green  += cast(f64, dark.g)
            blue   += cast(f64, dark.b)
        }
    }

    if weight <= 0
    {
        // A cell that paints nothing leaves the shape unpainted.
        return true
    }

    // Cells that do not touch leave their gaps unpainted; cells that overlap cover the shape.
    let spacing  = xStep * yStep
    let share    = spacing > 0 ? Math.min(1.0, cast(f64, width) * cast(f64, height) / spacing) : 1.0
    let coverage = cast(f32, weight / (255.0 * cast(f64, onBlack.width) * cast(f64, onBlack.height)) * share)
    var item     = #move makePathMark(state, true, false, evenOdd)
    item.fillColor = dimmed(Color.fromArgb(255, cast(u8, Math.min(red / weight * 255.0 + 0.5, 255.0)), cast(u8, Math.min(green / weight * 255.0 + 0.5, 255.0)), cast(u8, Math.min(blue / weight * 255.0 + 0.5, 255.0))), coverage * state.fillAlpha)
    item.path      = deref path
    appendPaintedItem(parser, page, state, #move item, depth, .Complete)
    return true
}

// Paints the cell of a tiling pattern once for each tile the filled shape reaches.
//
// Each tile is the pattern's content stream interpreted again under that tile's translation of
// the pattern matrix, confined to the cell's bounding box and to the shape. A colored cell chooses
// its own colors; an uncolored one inherits the color the pattern was selected with.
private func appendTilingPattern(parser: *PdfParser, page: *Page, resourcesId: u32, state: *const GraphicsState, base: Transform2, path: *const LinePathList, evenOdd: bool, remaining: *u64, depth: u32) fail
{
    const MaxPatternTiles = 4096_u64
    let id        = state.fillPattern
    let paintType = parser.integer(parser.dict(id, "PaintType"))
    if (paintType != 1 and paintType != 2) or not parser.nodes[id].stream.count
    {
        reportPatternOmission(parser, page, state, path, .Damaged, "PDF tiling pattern paint type or stream is missing")
        return
    }

    if depth >= MaxFormDepth
    {
        fail UnsupportedFormatError{"PDF pattern nesting exceeds the supported depth"}
    }

    let box = parser.dict(id, "BBox")
    if box == InvalidNode or parser.nodes[box].kind != .Array or parser.nodes[box].values.count != 4
    {
        reportPatternOmission(parser, page, state, path, .Damaged, "PDF tiling pattern bounding box is invalid")
        return
    }

    var edges: [4] f64
    for value, index in parser.nodes[box].values
    {
        edges[index] = parser.number(value, Swag.F64.NaN)
        if not Math.isFinite(edges[index])
        {
            reportPatternOmission(parser, page, state, path, .Damaged, "PDF tiling pattern bounding box is invalid")
            return
        }
    }

    let left   = Math.min(edges[0], edges[2])
    let bottom = Math.min(edges[1], edges[3])
    let right  = Math.max(edges[0], edges[2])
    let top    = Math.max(edges[1], edges[3])
    if right <= left or top <= bottom
    {
        reportPatternOmission(parser, page, state, path, .Damaged, "PDF tiling pattern bounding box is empty")
        return
    }

    var xStep = Math.abs(parser.number(parser.dict(id, "XStep"), 0.0))
    var yStep = Math.abs(parser.number(parser.dict(id, "YStep"), 0.0))
    if not xStep
    {
        xStep = right - left
    }

    if not yStep
    {
        yStep = top - bottom
    }

    var matrix: Transform2
    if not Math.isFinite(xStep) or
       not Math.isFinite(yStep) or
       not patternMatrix(parser, id, base, ref matrix)
    {
        reportPatternOmission(parser, page, state, path, .Damaged, "PDF tiling pattern steps or matrix are invalid")
        return
    }

    var shape = deref state
    clipToPatternShape(page, ref shape, path, evenOdd)
    var area = Math.Rectangle{0, 0, page.width, page.height}
    if shape.hasClip
    {
        area.intersect(shape.clip)
    }

    if area.width <= 0 or area.height <= 0
    {
        return
    }

    // The visible region, back in pattern space, bounds the tiles that can show.
    let inverse = matrix.inverse()
    var minX    = Swag.F64.Max
    var maxX    = -Swag.F64.Max
    var minY    = Swag.F64.Max
    var maxY    = -Swag.F64.Max
    for corner in [Vector2{area.x, page.height - area.y}, Vector2{area.right(), page.height - area.y}, Vector2{area.right(), page.height - area.bottom()}, Vector2{area.x, page.height - area.bottom()}]
    {
        let point = inverse.transformPoint(corner)
        minX = Math.min(minX, cast(f64, point.x))
        maxX = Math.max(maxX, cast(f64, point.x))
        minY = Math.min(minY, cast(f64, point.y))
        maxY = Math.max(maxY, cast(f64, point.y))
    }

    let first = Math.floor((minX - right) / xStep) + 1
    let last  = Math.ceil((maxX - left) / xStep)
    let lower = Math.floor((minY - top) / yStep) + 1
    let upper = Math.ceil((maxY - bottom) / yStep)
    const Limit = 1_000_000_000.0
    if not (first >= -Limit and
            lower >= -Limit and
            last <= Limit and
            upper <= Limit and
            first < last and
            lower < upper)
    {
        return
    }

    let tiles = (last - first) * (upper - lower)
    if tiles > cast(f64, Math.min(MaxPatternTiles, deref remaining))
    {
        // Too many tiles to replay: the shape takes the color the cell averages to.
        var outcome: Swag.Error
        catch { discard try appendAveragedTiling(parser, page, resourcesId, state, path, evenOdd, paintType, left, bottom, right, top, xStep, yStep, depth) } into outcome
        try omitOrRaise(parser, page, .Pattern, "", ref outcome, path.controlBounds())
        return
    }

    let ownResources = parser.dict(id, "Resources")
    let resources    = ownResources != InvalidNode ? ownResources : resourcesId
    if resources != InvalidNode
    {
        try decodeFonts(parser, page, resources, .Complete)
    }

    var owned:   Array!{u8}
    let bytes    = try formContent(parser, id, ref owned)
    let syntax   = cachedFormSyntax(parser, id, bytes)
    let straight = not matrix.m12 and not matrix.m21
    var outcome: Swag.Error
    for y in cast(s64, lower) until cast(s64, upper)
    {
        for x in cast(s64, first) until cast(s64, last)
        {
            var cell: GraphicsState
            var transform = Transform2.createTranslation(cast(f32, x * xStep), cast(f32, y * yStep))
            transform.multiply(matrix)
            if not Math.isFinite(transform.tx) or not Math.isFinite(transform.ty)
            {
                continue
            }

            cell.ctm         = transform
            cell.clip        = shape.clip
            cell.hasClip     = shape.hasClip
            cell.clipPath    = shape.clipPath
            cell.fillAlpha   = state.fillAlpha
            cell.strokeAlpha = state.fillAlpha
            cell.blend       = state.blend
            cell.softMask    = state.softMask
            if paintType == 2
            {
                cell.fillColor   = state.fillColor
                cell.strokeColor = state.fillColor
            }

            let cellLeft  = cast(f32, left)
            let cellRight = cast(f32, right)
            let cellTop   = cast(f32, top)
            let cellBase  = cast(f32, bottom)
            cell.intersectClip(transformedBounds(ref cell, page, cellLeft, cellBase, cellRight, cellTop))
            if not straight
            {
                // A turned or sheared cell is cut by its true outline, not by the box around it.
                var outline: LinePathList
                let contour = outline.newPath()
                let corners: [4] Vector2 = [transformPoint(ref cell, page, cellLeft, cellBase), transformPoint(ref cell, page, cellRight, cellBase), transformPoint(ref cell, page, cellRight, cellTop), transformPoint(ref cell, page, cellLeft, cellTop)]
                contour.start(corners[0].x, corners[0].y)
                contour.lineTo(corners[1].x, corners[1].y)
                contour.lineTo(corners[2].x, corners[2].y)
                contour.lineTo(corners[3].x, corners[3].y)
                contour.close()
                cell.clipPath = page.addClipPath(#move outline, false, cell.clipPath)
            }

            if cell.clip.width <= 0 or cell.clip.height <= 0
            {
                continue
            }

            deref remaining -= 1
            if syntax
            {
                catch { try interpretContent!{true}(parser, page, resources, bytes, .Complete, ref cell, depth + 1, syntax) } into outcome
            }
            else
            {
                catch { try parseContent(parser, page, resources, bytes, .Complete, ref cell, depth + 1) } into outcome
            }

            if not outcome.isEmpty()
            {
                break
            }
        }

        if not outcome.isEmpty()
        {
            break
        }
    }

    try omitOrRaise(parser, page, .Pattern, "", ref outcome, path.controlBounds())
}

private func resolveFillPattern(parser: *PdfParser, page: *Page, resourcesId: u32, name: string, visible: bool)->u32
{
    let id = parser.dict(parser.dict(resourcesId, "Pattern"), name)
    if parser.keepPartial and visible and id == InvalidNode
    {
        page.addOmission(.Pattern, name, .Damaged, "PDF fill pattern resource is missing or invalid")
    }

    return id
}

private func reportPatternOmission(parser: *PdfParser, page: *Page, state: *const GraphicsState, path: *const LinePathList, cause: PageOmissionCause, message: string)
{
    if parser.keepPartial and state.fillAlpha
    {
        var bounds = path.controlBounds()
        if state.hasClip
        {
            bounds.intersect(state.clip)
        }

        bounds.intersect({0, 0, page.width, page.height})
        if not bounds.isEmpty()
        {
            page.addOmission(.Pattern, "", cause, message, bounds)
        }
    }
}

// Fills `path` with the pattern the fill color space selected, whichever kind it is.
private func appendPatternFill(parser: *PdfParser, page: *Page, resourcesId: u32, state: *const GraphicsState, base: Transform2, path: *const LinePathList, evenOdd, opaqueBase: bool, cache: *HashTable!{u32, RectangularTilingPattern}, remaining: *u64, depth: u32, decode: PageDecode) fail
{
    if decode != .Complete or not path.count()
    {
        return
    }

    let kind = parser.integer(parser.dict(state.fillPattern, "PatternType"))
    if kind == 2
    {
        appendShadingPattern(parser, page, resourcesId, state, base, path, evenOdd, depth)
    }
    else if kind == 1
    {
        if not (opaqueBase and appendRectangularTiling(parser, page, state, base, path, cache, remaining))
        {
            try appendTilingPattern(parser, page, resourcesId, state, base, path, evenOdd, remaining, depth)
        }
    }
    else
    {
        reportPatternOmission(parser, page, state, path, .Damaged, "PDF pattern type is invalid")
    }
}

private func fontIndex(parser: *PdfParser, page: *const Page, resourcesId: u32, name: string)->u32
{
    let fonts = parser.dict(resourcesId, "Font")
    let raw   = parser.dictRaw(fonts, name)
    let id    = parser.resolve(raw)
    if id != InvalidNode
    {
        for font, index in page.fonts where font.objectId == id
        {
            return cast(u32, index)
        }
    }

    for font, index in page.fonts where font.name == name
    {
        return cast(u32, index)
    }

    return Swag.U32.Max
}

// Moves the text position on the current font's writing axis.
private func advanceText(state: *GraphicsState, amount: f32, vertical = false)
{
    var moved = vertical ? Transform2.createTranslation(0, amount) : Transform2.createTranslation(amount, 0)
    moved.multiply(state.textMatrix)
    state.textMatrix = moved
}

// Starts a new line relative to the current one, which is what `Td`, `TD`, `T*` all do.
private func moveTextLine(state: *GraphicsState, x, y: f32)
{
    var moved = Transform2.createTranslation(x, y)
    moved.multiply(state.lineMatrix)
    state.lineMatrix = moved
    state.textMatrix = moved
}

private const MaxType3GlyphBytes = 16 * 1024_u64

private enum Type3FillKind
{
    Unsupported
    Colored
    Stencil
}

// Check the complete program before replay so a partial glyph never replaces fallback text.
private func simpleType3Glyph(bytes: [..] const u8)->Type3FillKind
{
    if not bytes.count or bytes.count > MaxType3GlyphBytes
    {
        return .Unsupported
    }

    var content = PdfParser{bytes: bytes}
    var numbers:         [6] f32 = [0_f32, 0, 0, 0, 0, 0]
    var count:           u64
    var kind:            Type3FillKind
    var hasPath, filled: bool
    while content.pos < bytes.count
    {
        content.skip()
        if content.pos == bytes.count
        {
            break
        }

        if filled
        {
            return .Unsupported
        }

        let start = content.pos
        let c     = bytes[start]
        if isDigit(c) or c == '+' or c == '-' or c == '.'
        {
            if count == numbers.count
            {
                return .Unsupported
            }

            var digit = start + (c == '+' or c == '-' ? 1 : 0)
            if digit < bytes.count and bytes[digit] == '.'
            {
                digit += 1
            }

            let number = parseContentNumber(ref content)
            if digit >= content.pos or
               not isDigit(bytes[digit]) or
               not Math.isFinite(number) or
               (content.pos < bytes.count and not isDelimiter(bytes[content.pos]))
            {
                return .Unsupported
            }

            numbers[count] = number
            count += 1
            continue
        }

        while content.pos < bytes.count and not isDelimiter(bytes[content.pos])
        {
            content.pos += 1
        }

        let op = cast(string, Swag.makeSlice(bytes.buffer + start, content.pos - start))
        if kind == .Unsupported
        {
            if op == "d0" and count == 2 and numbers[1] == 0
            {
                kind = .Colored
            }
            else if op == "d1" and
                    count == 6 and
                    numbers[1] == 0 and
                    numbers[2] <= numbers[4] and
                    numbers[3] <= numbers[5]
            {
                // The d1 box bounds a conforming outline. Because marks outside it are
                // implementation-defined, use the authored path like PDFium and Ghostscript.
                kind = .Stencil
            }
            else
            {
                return .Unsupported
            }

            count = 0
            continue
        }

        var expected: u64
        switch op
        {
        case "g":                 expected = 1
        case "m", "l":            expected = 2
        case "rg":                expected = 3
        case "k", "re", "v", "y": expected = 4
        case "c":                 expected = 6
        case "h", "f", "F", "f*": break
        default:                  return .Unsupported
        }

        if count != expected
        {
            return .Unsupported
        }

        switch op
        {
        case "g", "rg", "k":
            if hasPath or kind == .Stencil
            {
                return .Unsupported
            }

        case "m", "re":
            hasPath = true

        default:
            if not hasPath
            {
                return .Unsupported
            }

            filled = op == "f" or op == "F" or op == "f*"
        }

        count = 0
    }

    return count or (hasPath and not filled) ? .Unsupported : kind
}

private struct Type3Glyph
{
    program: [..] const u8 = []     // A colored program lives in the document stream.
    #[Swag.View]
    stencil: maybe *const Type3Stencil
}

private struct Type3Bitmap
{
    path:     LinePathList
    accepted: bool
}

private func readType3BitmapNumbers(content: *PdfParser, values: [..] f32, op: string)->bool
{
    for index in values.count
    {
        content.skip()
        let bytes = content.bytes
        if content.pos >= bytes.count
        {
            return false
        }

        let c     = bytes[content.pos]
        var digit = content.pos + (c == '+' or c == '-' ? 1 : 0)
        if digit < bytes.count and bytes[digit] == '.'
        {
            digit += 1
        }

        if digit >= bytes.count or not isDigit(bytes[digit])
        {
            return false
        }

        let value = parseContentNumber(content)
        if not Math.isFinite(value) or
           (content.pos < bytes.count and not isDelimiter(bytes[content.pos]))
        {
            return false
        }

        values[index] = value
    }

    return content.consumeWord(op)
}

// Turns the one-bit coverage into glyph-space spans. The existing stencil cache can then
// place and color the shape without decoding a new image on every use of the glyph.
private func outlineType3Bitmap(image: *const Image, matrix: Transform2)->Type3Bitmap
{
    const SpanLimit = 1024_u64
    var result: #returntype
    for row in cast(u64, image.height)
    {
        let y      = cast(s32, row)
        let top    = cast(f32, image.height - y)
        let bottom = top - 1
        var start  = -1_s32
        for column in cast(u64, image.width) + 1
        {
            let x = cast(s32, column)
            if x < image.width and image.pixelColor(x, y).a
            {
                if start < 0
                {
                    start = x
                }

                continue
            }

            if start < 0
            {
                continue
            }

            if result.path.count() == SpanLimit
            {
                return {}
            }

            let left  = cast(f32, start)
            let right = cast(f32, x)
            let span  = result.path.newPath()
            span.start(left, bottom)
            span.lineTo(right, bottom)
            span.lineTo(right, top)
            span.lineTo(left, top)
            span.close()
            start = -1
        }
    }

    if result.path.count()
    {
        // Adjacent spans share integer edges here. Merge those edges before applying the
        // fractional glyph scale, so the painter antialiases only the bitmap's perimeter.
        result.path.flatten()
        result.path.clean()
        var placement = Transform2{1 / cast(f32, image.width), 0, 0, 1 / cast(f32, image.height), 0, 0}
        placement.multiply(matrix)
        result.path.transform(placement)
    }

    result.accepted = true
    return #move result
}

// TeX printer fonts can express a glyph as one inline bitmap under a graphics-state wrapper.
// Validate the entire program before accepting it as a stencil in the current fill color.
private func type3BitmapOutline(program: [..] const u8)->Type3Bitmap fail
{
    const MaxSide = 128_s64
    var content = PdfParser{bytes: program}
    var metrics, matrix: [6] f32
    if not readType3BitmapNumbers(ref content, metrics, "d1") or
       metrics[1] != 0 or
       metrics[2] > metrics[4] or
       metrics[3] > metrics[5] or
       not content.consumeWord("q") or
       not readType3BitmapNumbers(ref content, matrix, "cm") or
       not content.consumeWord("BI")
    {
        return {}
    }

    var mask: PdfParser
    let id = try readInlineImageDictionary(ref mask, ref content)
    for key, value in mask.nodes[id].entries
    {
        if mask.nodes[value].kind == .Reference
        {
            return {}
        }

        switch key.toString()
        {
        case "Width", "Height", "ImageMask", "BitsPerComponent", "Decode": break
        default: return {}
        }
    }

    let width  = mask.integer(mask.dict(id, "Width"))
    let height = mask.integer(mask.dict(id, "Height"))
    let depth  = mask.dict(id, "BitsPerComponent")
    if width <= 0 or
       height <= 0 or
       width > MaxSide or
       height > MaxSide or
       not mask.boolean(mask.dict(id, "ImageMask")) or
       (depth != InvalidNode and mask.integer(depth) != 1) or
       content.pos >= program.count or
       not isWhite(program[content.pos])
    {
        return {}
    }

    let decode = mask.dict(id, "Decode")
    if decode != InvalidNode
    {
        let range = mask.nodes[decode].values
        if mask.nodes[decode].kind != .Array or range.count != 2
        {
            return {}
        }

        let first  = mask.number(range[0], Swag.F64.NaN)
        let second = mask.number(range[1], Swag.F64.NaN)
        if not ((first == 0 and second == 1) or (first == 1 and second == 0))
        {
            return {}
        }
    }

    let start = content.pos + 1
    let count = cast(u64, ((width + 7) / 8) * height)
    let end   = start + count
    if end >= program.count or not isWhite(program[end])
    {
        return {}
    }

    content.pos = end
    if not content.consumeWord("EI") or not content.consumeWord("Q")
    {
        return {}
    }

    content.skip()
    if content.pos != program.count
    {
        return {}
    }

    mask.nodes[id].stream = program[start until end]
    let decoded = try decodeImage(ref mask, id, InvalidNode, Color.fromArgb(Argb.White))
    if let image = decoded.value()
    {
        let transform = Transform2{matrix[0], matrix[1], matrix[2], matrix[3], matrix[4], matrix[5]}
        return outlineType3Bitmap(image, transform)
    }

    return {}
}

// Parses each stencil once. The cache owns glyph-space geometry and the page owns each mark.
private func type3Glyph(parser: *PdfParser, id: u32)->Type3Glyph
{
    const MaxCachedGlyphs = 1024
    const CacheBudget     = 1024 * 1024_u64
    let stored = parser.nodes[id].stream
    if not stored.count or stored.count > MaxType3GlyphBytes
    {
        return {}
    }

    if let cached = parser.type3StencilIndex.tryFind(id)
    {
        return {stencil: cached.value == InvalidNode ? null : parser.type3Stencils[cached.value]}
    }

    let filterId = parser.dictRaw(id, "Filter")
    var decoded: Array!{u8}
    var program  = stored
    if filterId != InvalidNode
    {
        let filter = parser.name(filterId)
        if (filter != "FlateDecode" and filter != "Fl") or
           parser.dictRaw(id, "DecodeParms") != InvalidNode or
           parser.type3StencilIndex.count >= MaxCachedGlyphs
        {
            return {}
        }

        var zlib: Compress.ZLib
        catch { decoded = #move try zlib.decompress(stored, maxOutputSize: MaxType3GlyphBytes) }
        program = decoded.toSlice()
    }

    let kind = simpleType3Glyph(program)
    if kind == .Colored and filterId == InvalidNode
    {
        return {program: stored}
    }

    if parser.type3StencilIndex.count >= MaxCachedGlyphs
    {
        return {}
    }

    // Remember a refusal as well: a broken glyph may appear in many text runs.
    parser.type3StencilIndex[id] = InvalidNode
    var stencil: Type3Stencil
    var path:    LinePathList
    if kind == .Stencil
    {
        // A zero-height sink and a flipped Y axis let the normal path parser keep authored
        // glyph coordinates rather than converting PDF's bottom-left origin to page coordinates.
        var geometry: Page
        var glyphState = GraphicsState{ctm: Transform2{1, 0, 0, -1, 0, 0}}
        var outcome:  Swag.Error
        catch { try parseContent(parser, ref geometry, InvalidNode, program, .Complete, ref glyphState) } into outcome
        if not outcome.isEmpty()
        {
            return {}
        }

        if geometry.items.count
        {
            let item = geometry.itemAt(0)
            path = #move item.path
            stencil.evenOdd = item.evenOddFill
        }
    }
    else
    {
        var bitmap = catch type3BitmapOutline(program) { return {} }
        if not bitmap.accepted
        {
            return {}
        }

        path = #move bitmap.path
    }

    stencil.bytes  = path.memoryUsage()
    stencil.stream = id
    if stencil.bytes > CacheBudget - parser.type3StencilBytes
    {
        return {}
    }

    if path.count()
    {
        stencil.outline = #move Type3Outline.create(#move path)
    }

    parser.type3StencilBytes     += stencil.bytes
    parser.type3StencilIndex[id] = cast(u32, parser.type3Stencils.count)
    let cached = parser.type3Stencils.addNew()
    deref cached = #move stencil
    return {stencil: cached}
}

private func appendSimpleType3(parser: *PdfParser, page: *Page, resourcesId: u32, state: *const GraphicsState, font: *const FontResource, item: *const Item, depth: u32)->bool fail
{
    const ProgramBudget = 4 * 1024 * 1024_u64
    const PlacedBudget  = 32 * 1024 * 1024_u64
    if depth >= MaxFormDepth
    {
        return false
    }

    var glyphs: HashTable!{u32, Type3Glyph}
    var programBytes = parser.type3Bytes
    var placedBytes  = parser.type3PlacedBytes
    for code in item.textCodes
    {
        let cached = glyphs.tryFind(code)
        var mark: Type3Glyph
        if cached
        {
            mark = cached.value
        }
        else
        {
            let name = font.glyphNames.tryFind(code)
            if not name or not font.widths.tryFind(code)
            {
                return false
            }

            let id = parser.dict(font.type3CharProcs, name.value.toString())
            if id == InvalidNode
            {
                return false
            }

            mark = type3Glyph(parser, id)
            if not mark.program.count and not mark.stencil
            {
                return false
            }

            glyphs[code] = mark
        }

        programBytes += mark.program.count
        if let stencil = mark.stencil
        {
            placedBytes += stencil.bytes + cast(u64, #sizeof(Item))
        }

        if programBytes > ProgramBudget or placedBytes > PlacedBudget
        {
            return false
        }
    }

    parser.type3Bytes       = programBytes
    parser.type3PlacedBytes = placedBytes
    let first = page.items.count
    defer #fail
    {
        while page.items.count > first
        {
            page.removeItem(page.items.count - 1)
        }
    }

    var offset     = 0.0_f32
    var glyphState = deref state
    let scale      = state.fontSize * state.horizScale
    for code, index in item.textCodes
    {
        var glyph = font.type3Matrix
        glyph.multiply(Transform2{scale, 0, 0, state.fontSize, offset * state.horizScale, state.rise})
        glyph.multiply(state.textMatrix)
        glyph.multiply(state.ctm)
        glyphState.ctm = glyph
        let mark = glyphs[code]
        if let stencil = mark.stencil
        {
            if let outline = stencil.outline.path() where not glyphState.fillSpace.unsupported
            {
                glyph.multiply(Transform2{1, 0, 0, -1, 0, page.height})
                let share = not glyphState.hasClip and
                            glyphState.clipPath == InvalidClipPath and
                            not glyphState.softMask.isActive()
                let index = share ? page.cacheType3Path(stencil, glyph) : InvalidNode
                if index != InvalidNode
                {
                    var item = makePathMark(ref glyphState, true, false, stencil.evenOdd)
                    item.type3Outline       = stencil.outline
                    item.paintResourceIndex = index
                    item.type3Placement     = glyph
                    appendPaintedItem(parser, page, ref glyphState, #move item, depth + 1, .Complete)
                }
                else
                {
                    var path = deref outline
                    path.transform(glyph)
                    let first = page.items.count
                    appendPathItem(parser, page, ref path, ref glyphState, true, false, false, depth + 1, .Complete, stencil.evenOdd)
                    if not share and page.items.count != first and not page.items[first].hasMask
                    {
                        let item = page.itemAt(first)
                        item.paintResourceIndex = page.cacheType3Path(stencil, glyph)
                        item.type3Placement     = glyph
                    }
                }
            }
        }
        else
        {
            try parseContent(parser, page, resourcesId, mark.program, .Complete, ref glyphState, depth + 1)
        }

        offset += item.textAdvances[index]
    }

    return true
}

// Stores the outlines of a clipping-only text object until its `ET`. An incomplete outline
// must not cut away content based on just the glyphs we could resolve.
private struct TextClip
{
    path:       LinePathList
    fonts:      FontCache
    glyphs:     u64
    segments:   u64
    incomplete: bool
}

impl TextClip
{
    mtd reset()
    {
        if not .glyphs and not .incomplete
        {
            return
        }

        .path.clear()
        .glyphs     = 0
        .segments   = 0
        .incomplete = false
    }

    mtd append(resource: *const FontResource, item: *const Item)->bool fail
    {
        const ReferenceSize = 64_u32
        const GlyphLimit    = 4096_u64
        const SegmentLimit  = 65536_u64
        let vertical = resource.usesVerticalText()
        if item.textCodes.isEmpty() or
           item.textCodes.count > GlyphLimit - .glyphs or
           item.textCodes.count != item.textAdvances.count or
           (vertical and item.verticalOffsets.toSlice().count != item.textCodes.count)
        {
            return false
        }

        // A substitute face has no vertical placement, so such a run stays unresolved.
        if resource.programBytes().count == 0
        {
            return vertical ? false : try .appendSubstitute(resource, item)
        }

        let face  = try TypeFace.create(resource.programKey(), resource.programBytes())
        let font  = .fonts.createFont(face, ReferenceSize)
        let scale = item.fontSize / cast(f32, ReferenceSize)
        var position: f32
        for code, index in item.textCodes
        {
            let glyph = resource.glyphFor(font, code)
            if not glyph.found
            {
                return false
            }

            let shape = try face.buildGlyphOutline(glyph.index, ReferenceSize)

            // A vertical run states the origin of each glyph, with the baseline one em below the top.
            var placed = Transform2{scale, 0, 0, scale, position, item.fontSize}
            if vertical
            {
                let origin = item.verticalOffsets.toSlice()[index]
                placed = {scale, 0, 0, scale, origin.x, item.fontSize + origin.y}
            }

            placed.multiply(item.transform)
            for index in shape.outline.count()
            {
                let contour = shape.outline.at(index)
                if contour.elements.count > SegmentLimit - .segments
                {
                    return false
                }

                .segments += contour.elements.count
                let copy = .path.newPath()
                deref copy = deref contour
                copy.transform(placed)
            }

            position += item.textAdvances[index]
        }

        .glyphs += item.textCodes.count
        return true
    }

    // Adds the outlines of a run whose font program is not embedded, drawn with the face the
    // renderer substitutes for it. Each glyph keeps the position the document gave its code, and
    // the run is condensed or expanded as the renderer does to fit those advances.
    private mtd appendSubstitute(resource: *const FontResource, item: *const Item)->bool fail
    {
        const ReferenceSize = 64_u32
        const SegmentLimit  = 65536_u64
        let face  = try substituteTypeface("", resource)
        let font  = .fonts.createFont(face, ReferenceSize)
        let scale = item.fontSize / cast(f32, ReferenceSize)
        var shapes: Array!{LinePathList}
        var natural, declared: f32
        for code, index in item.textCodes
        {
            // A code the substitute cannot spell would leave a hole in the shape, and a partial
            // outline must not cut away content, so the clip is then left unresolved.
            let runes = resource.codeText(code).toRuneArray()
            let glyph = runes.count ? font.glyphIndex(runes[0]) : 0
            if not glyph
            {
                return false
            }

            var shape = try face.buildGlyphOutline(glyph, ReferenceSize)
            natural  += shape.advance * scale
            declared += item.textAdvances[index]
            shapes.add(#move shape.outline)
        }

        var condense = 1.0_f32
        if natural > 0 and declared > 0
        {
            condense = Math.clamp(declared / natural, 0.5, 2.0)
        }

        var position: f32
        for outline, index in shapes
        {
            var placed = Transform2{scale * condense, 0, 0, scale, position, item.fontSize}
            placed.multiply(item.transform)
            for index in outline.count()
            {
                let contour = outline.at(index)
                if contour.elements.count > SegmentLimit - .segments
                {
                    return false
                }

                .segments += contour.elements.count
                let copy = .path.newPath()
                deref copy = deref contour
                copy.transform(placed)
            }

            position += item.textAdvances[index]
        }

        .glyphs += item.textCodes.count
        return true
    }

    mtd apply(page: *Page, state: *GraphicsState)
    {
        if not .incomplete and .path.count()
        {
            state.intersectClip(.path.controlBounds())
            state.clipPath = page.addClipPath(#move .path, false, state.clipPath)
        }

        .reset()
    }
}

// Fills the glyphs of a run with the pattern the fill color space selected, and returns whether it did.
//
// The pattern paints through the outlines of the glyphs, so a run whose outlines cannot all be
// resolved keeps its flat fill.
private func appendPatternText(parser: *PdfParser, page: *Page, resourcesId: u32, state: *const GraphicsState, font: *const FontResource, item: *const Item, base: Transform2, opaqueBase: bool, cache: *HashTable!{u32, RectangularTilingPattern}, remaining: *u64, depth: u32, decode: PageDecode)->bool
{
    var outlines: TextClip
    var complete: bool
    catch { complete = try outlines.append(font, item) }
    if not complete or not outlines.path.count()
    {
        return false
    }

    catch { try appendPatternFill(parser, page, resourcesId, state, base, ref outlines.path, false, opaqueBase, cache, remaining, depth, decode) }
    return true
}

private func appendText(parser: *PdfParser, page: *Page, resourcesId: u32, state: *GraphicsState, bytes: string, depth: u32, decode: PageDecode, textClip: *TextClip, patternCtm: Transform2, opaquePatternBase: bool, tilingPatterns: *HashTable!{u32, RectangularTilingPattern}, remainingTiles: *u64, visible: bool)
{
    let index = fontIndex(parser, page, resourcesId, state.fontName.toString())
    let font  = index < page.fonts.count ? ref page.fonts[index] : null

    var item    = Item.createText()
    var advance = 0.0_f32
    if font
    {
        advance = font.decodeRun(bytes, state.fontSize, state.charSpacing, state.wordSpacing, ref item)
    }
    else
    {
        advance   = cast(f32, bytes.count) * state.fontSize * 0.5
        item.text = #move Text.decode(cast([..] const u8, bytes), .Windows1252)
    }

    let vertical = font and font.usesVerticalText()
    if not visible
    {
        advanceText(state, vertical ? advance : advance * state.horizScale, vertical)
        return
    }

    // Type 3 glyph programs supply their own paint. Only mode 3 suppresses them (ISO 32000-1, 9.3.6).
    let type3      = font and font.type3CharProcs != InvalidNode
    let renderMode = type3 and state.renderMode != 3 ? 0 : state.renderMode
    if parser.keepPartial and
       decode == .Complete and
       bytes.count and
       renderMode != 3 and
       renderMode != 7
    {
        let name = state.fontName.toString()
        if name.count and (not font or (not type3 and not font.hasStandard and font.program == .None))
        {
            var reported = false
            for omission in page.omissions where omission.kind == .Font and omission.name == name
            {
                reported = true
                break
            }

            if not reported
            {
                let cause   = font ? PageOmissionCause.Unsupported : .Damaged
                let message = font ? "PDF font has no embedded visual program and uses a substitute" : "PDF text refers to an unavailable font"
                page.addOmission(.Font, name, cause, message)
            }
        }
    }

    var paintedType3 = false
    if decode == .Complete and type3 and renderMode == 0 and item.textCodes.count
    {
        catch { paintedType3 = try appendSimpleType3(parser, page, resourcesId, state, unwrap font, ref item, depth) }
    }

    let mappedGlyphs = decode == .Complete and
                       font and
                       item.textCodes.count and
                       ((font.cidMap.isActive() and font.hasWritableCidProgram()) or
                        (vertical and font.programBytes().count))
    let keepRun     = not item.text.isEmpty() or mappedGlyphs
    let clippingRun = decode == .Complete and renderMode >= 4 and renderMode <= 7 and bytes.count
    if keepRun or clippingRun
    {
        var combined = Transform2{state.horizScale, 0, 0, 1, 0, state.rise}
        combined.multiply(state.textMatrix)
        combined.multiply(state.ctm)

        let baseline  = combined.translation()
        let m21       = -combined.m21
        let m22       = combined.m22
        let baselineY = page.height - baseline.y

        // Keep the run for search and selection after its Type3 glyphs have been painted.
        // Filled and stroked clipping modes retain their existing paint fallback.
        item.invisibleText      = paintedType3 or renderMode == 3 or renderMode == 7
        item.textRenderMode     = cast(u8, renderMode)
        item.textClips          = renderMode >= 4
        item.hasFill            = renderMode == 0 or renderMode == 2 or renderMode == 4 or renderMode == 6
        item.hasStroke          = renderMode == 1 or renderMode == 2 or renderMode == 5 or renderMode == 6
        item.textStrokeFallback = item.hasStroke and (vertical or not font or not font.hasStandard)
        item.fontSize           = state.fontSize
        item.fillColor          = dimmed(state.fillColor, state.fillAlpha)
        item.strokeColor        = dimmed(state.strokeColor, state.strokeAlpha)
        item.strokeWidth        = state.strokeWidth
        item.strokeStyle        = state.strokeStyle
        item.fontIndex          = index
        item.transform          = Transform2{combined.m11, -combined.m12, m21, m22, baseline.x - state.fontSize * m21, baselineY - state.fontSize * m22}
        item.clip               = state.clip
        item.hasClip            = state.hasClip
        item.clipPath           = state.clipPath
        if font and font.hasStandard
        {
            item.standardFont = font.standard
        }

        if clippingRun and not textClip.incomplete
        {
            var complete: bool
            if font
            {
                catch { complete = try textClip.append(font, ref item) }
            }

            textClip.incomplete = not complete
        }

        // A pattern fill paints through the glyphs; the run stays, unpainted, for search and selection.
        if decode == .Complete and
           renderMode == 0 and
           state.fillPattern != InvalidNode and
           font and
           not type3 and
           item.textCodes.count and
           appendPatternText(parser, page, resourcesId, state, font, ref item, patternCtm, opaquePatternBase, tilingPatterns, remainingTiles, depth, decode)
        {
            item.invisibleText = true
            item.hasFill       = false
        }

        if keepRun
        {
            appendPaintedItem(parser, page, state, #move item, depth, decode)
        }
    }

    advanceText(state, vertical ? advance : advance * state.horizScale, vertical)
}

#[Swag.Inline]
private func prepareImageItem(page: *Page, state: *const GraphicsState)->Item
{
    var item   = Item.createImage()
    let top    = transformPoint(state, page, 0, 1)
    let right  = transformPoint(state, page, 1, 1)
    let bottom = transformPoint(state, page, 0, 0)
    item.transform = Transform2{right.x - top.x, right.y - top.y, bottom.x - top.x, bottom.y - top.y, top.x, top.y}
    item.clip      = state.clip
    item.hasClip   = state.hasClip
    item.clipPath  = state.clipPath

    // An image carries no colour of its own to dim, so the constant alpha travels as the tint the
    // painter modulates its texture by.
    item.fillColor = dimmed(Color.fromArgb(Argb.White), state.fillAlpha)
    return #move item
}

private func appendDecodedImageItem(parser: *PdfParser, page: *Page, state: *const GraphicsState, image: #move ImageReference, depth: u32)
{
    var item = #move prepareImageItem(page, state)
    item.image = #move image
    appendPaintedItem(parser, page, state, #move item, depth, .Complete)
}

private func appendImageItem(parser: *PdfParser, page: *Page, state: *const GraphicsState, imageId, resourcesId: u32, depth: u32) fail
{
    var item = #move prepareImageItem(page, state)
    if parser.jpxPreviewScale and not depth and not state.softMask.isActive()
    {
        item.image = #move decodeJpxRasterPreview(parser, imageId, resourcesId, item.transform)
    }

    if not item.image.value()
    {
        let keepStencil = not state.softMask.isActive()
        item.image = #move try decodeImage(parser, imageId, resourcesId, state.fillColor, keepStencil, cacheStencil: true)
    }

    appendPaintedItem(parser, page, state, #move item, depth, .Complete)
}

// How deep one form XObject may nest inside another before the page is refused.
const MaxFormDepth = 32_u32

private func formContent(parser: *PdfParser, formId: u32, owned: *Array!{u8})->[..] const u8 fail
{
    if let cached = parser.formContentCache.tryFind(formId)
    {
        return cached.value.toSlice()
    }

    let bytes = try parser.decodeStreamView(formId, owned)

    // A half-full table can grow by as much as four slots per live entry.
    let cost = owned.capacity + 4 * #sizeof(HashTableEntry!{u32, Array!{u8}})
    if not owned.count or cost > formContentCacheBudget() - parser.formContentBytes
    {
        return bytes
    }

    // Only the table entry moves on growth; the buffer remains valid for nested forms.
    let cached = parser.formContentCache.add(formId, #move deref owned)
    parser.formContentBytes += cost
    return cached.value.toSlice()
}

// Places the form's transform under the active graphics state.
private func formTransform(parser: *PdfParser, formId: u32, parent: Transform2)->Transform2
{
    let matrixId = parser.dict(formId, "Matrix")
    if matrixId == InvalidNode or
       parser.nodes[matrixId].kind != .Array or
       parser.nodes[matrixId].values.count < 6
    {
        return parent
    }

    let values = parser.nodes[matrixId].values
    var matrix = Transform2{nodeNumber(parser, values[0]), nodeNumber(parser, values[1]), nodeNumber(parser, values[2]), nodeNumber(parser, values[3]), nodeNumber(parser, values[4]), nodeNumber(parser, values[5])}
    matrix.multiply(parent)
    return matrix
}

private func formBounds(parser: *PdfParser, page: *const Page, formId: u32, state: *const GraphicsState)->struct {bounds: Math.Rectangle, present: bool}
{
    let boxId = parser.dict(formId, "BBox")
    if boxId == InvalidNode or
       parser.nodes[boxId].kind != .Array or
       parser.nodes[boxId].values.count < 4
    {
        return {Math.Rectangle{}, false}
    }

    let box    = parser.nodes[boxId].values
    let bounds = transformedBounds(state,
                                   page,
                                   nodeNumber(parser, box[0]),
                                   nodeNumber(parser, box[1]),
                                   nodeNumber(parser, box[2]),
                                   nodeNumber(parser, box[3]))
    return {bounds, true}
}

// Paints one form XObject's content into the page, under its own matrix and bounding box.
//
// `resourcesId` is what the form inherits when it declares no resources of its own; a form
// reached outside a content stream, such as the group behind a soft mask, inherits nothing.
private func appendForm(parser: *PdfParser, page: *Page, resourcesId: u32, state: *const GraphicsState, formId: u32, depth: u32, decode: PageDecode, alphaMaskRoot = false) fail
{
    if depth >= MaxFormDepth
    {
        fail UnsupportedFormatError{"PDF form nesting exceeds the supported depth"}
    }

    var formState = deref state
    formState.ctm = formTransform(parser, formId, state.ctm)

    // A form may only paint within its bounding box.
    let box = formBounds(parser, page, formId, ref formState)
    if box.present
    {
        formState.intersectClip(box.bounds)
    }

    // A transparency group is composited as a unit before it reaches the page, so the constant
    // alpha and the soft mask around it apply to that result. Inside the group they start
    // cleared: a group's own content states its marks' transparency, and a `gs` there must not
    // be able to remove the mask the page put the whole group behind.
    let group      = parser.dict(formId, "Group")
    let isGroup    = parser.name(parser.dict(group, "S")) == "Transparency"
    let isolated   = isGroup and parser.boolean(parser.dict(group, "I"))
    let knockout   = isGroup and parser.boolean(parser.dict(group, "K"))
    var outerMask: SoftMaskRef
    var outerAlpha = 1.0_f32
    if isGroup
    {
        outerMask             = formState.softMask
        outerAlpha            = formState.fillAlpha
        formState.softMask    = {}
        formState.fillAlpha   = 1
        formState.strokeAlpha = 1
    }

    if isolated or alphaMaskRoot
    {
        formState.blend = .Alpha
    }

    let ownResources = parser.dict(formId, "Resources")
    let resources    = ownResources != InvalidNode ? ownResources : resourcesId
    if resources != InvalidNode
    {
        try decodeFonts(parser, page, resources, decode)
    }

    var owned: Array!{u8}
    let bytes = try formContent(parser, formId, ref owned)
    let first = page.items.count
    if let syntax = cachedFormSyntax(parser, formId, bytes)
    {
        try interpretContent!{true}(parser, page, resources, bytes, decode, ref formState, depth + 1, syntax)
    }
    else
    {
        try parseContent(parser, page, resources, bytes, decode, ref formState, depth + 1)
    }

    if decode != .Complete or not isGroup or first == page.items.count
    {
        return
    }

    if knockout and parser.keepPartial
    {
        page.addOmission(.Form, "", .Unsupported, "PDF knockout group is rendered with ordinary overlap", box.bounds)
    }

    var needsIsolatedSurface = outerMask.isActive() or outerAlpha < 1 or state.blend != .Alpha
    if isolated and not alphaMaskRoot and not needsIsolatedSurface
    {
        // With only normal source-over and no outer compositing state, drawing the group's
        // marks into the page directly is equivalent. Keep its vectors and text at full detail.
        for index in first until page.items.count
        {
            if page.itemAt(index).blend != .Alpha
            {
                needsIsolatedSurface = true
                break
            }
        }
    }

    if isolated and not alphaMaskRoot and needsIsolatedSurface
    {
        let colorSpace = parser.dictRaw(group, "CS")
        if colorSpace == InvalidNode or parser.name(colorSpace) == "DeviceRGB"
        {
            var outcome: Swag.Error
            catch { try compositeIsolatedForm(parser, page, first, ref formState, state.blend, ref outerMask, outerAlpha, depth) } into outcome
            try omitOrRaise(parser, page, .Form, "", ref outcome, box.bounds)
            if outcome.isEmpty()
            {
                return
            }
        }
        else if parser.keepPartial
        {
            page.addOmission(.Form, "", .Unsupported, "PDF isolated group blending color space is unsupported", box.bounds)
        }
    }

    if outerMask.isActive() or outerAlpha < 1
    {
        applyGroupTransparency(parser, page, first, ref outerMask, outerAlpha, depth)
    }
}

// Retains the group's lexical text for selection while replacing its visible marks with one
// image. Opacity, blend mode and the outer mask then apply once to the finished group.
private func compositeIsolatedForm(parser: *PdfParser, page: *Page, first: u64, formState: *const GraphicsState, blend: BlendingMode, mask: *const SoftMaskRef, alpha: f32, depth: u32) fail
{
    var region = Math.Rectangle{0, 0, page.width, page.height}
    if formState.hasClip
    {
        region.intersect(formState.clip)
    }

    // Only bounds known by the item are used to tighten the raster. Text needs the full clip
    // because a substitute font can extend outside an authored advance or text matrix.
    var painted: Math.Rectangle
    for index in first until page.items.count
    {
        let item = page.itemAt(index)
        if item.kind == .Text and item.invisibleText
        {
            continue
        }

        if not item.paintBoxKnown
        {
            painted = region
            break
        }

        let box = item.paintBounds()
        if painted.isEmpty()
        {
            painted = box
        }
        else
        {
            let left = Math.min(painted.x, box.x)
            let top  = Math.min(painted.y, box.y)
            painted = {left, top, Math.max(painted.right(), box.right()) - left, Math.max(painted.bottom(), box.bottom()) - top}
        }
    }

    // Leave room around the marks for a partial edge at the selected sampling rate.
    if not painted.isEmpty()
    {
        painted.inflate(1)
    }

    region.intersect(painted)
    if alpha > 0 and not region.isEmpty()
    {
        const SampleScale   = 2.0_f32
        const MaxSide       = 2_048_s32
        const MaxPagePixels = 16 * 1024 * 1024_u64
        const MaxPageGroups = 256_u32
        const MaxPageMarks  = 131_072_u64

        with var options: RenderOptions
        {
            .scale        = Math.min(SampleScale, cast(f32, MaxSide - 1) / Math.max(region.width, region.height))
            .background   = Color.fromArgb(Argb.Zero)
            .sourceRect   = region
            .maxDimension = MaxSide
        }

        let bounds = try checkRasterBounds(page.width, page.height, options)
        let pixels = cast(u64, bounds.width) * cast(u64, bounds.height)
        let marks  = page.items.count - first
        if parser.isolatedGroupCount >= MaxPageGroups or
           pixels > MaxPagePixels - parser.isolatedGroupPixels or
           marks > MaxPageMarks - parser.isolatedGroupMarks
        {
            fail UnsupportedFormatError{"PDF isolated group raster budget exceeded"}
        }

        parser.isolatedGroupPixels += pixels
        parser.isolatedGroupCount  += 1
        parser.isolatedGroupMarks  += marks
        var image = #move try renderPageRaster(page, options, bounds, isolatedLayer: true, firstItem: first)
        if not image.isValid()
        {
            fail InvalidFormatError{"PDF isolated group could not be rasterized"}
        }

        var composite = #move Item.createImage()
        composite.image     = #move ImageReference.create(#move image)
        composite.transform = {bounds.width / options.scale, 0, 0, bounds.height / options.scale, region.x, region.y}
        composite.fillColor = dimmed(Color.fromArgb(Argb.White), alpha)
        composite.blend     = blend
        if mask.isActive()
        {
            applyItemSoftMask(parser, page, mask, ref composite, depth)
        }

        // Add last so the source marks remain intact until the composite is ready.
        page.appendItem(#move composite)
    }

    // Stable compaction keeps the original text paint order and placement, and keeps any links
    // the page carries independently of its drawing marks.
    var kept     = first
    let hasImage = alpha > 0 and not region.isEmpty()
    let last     = page.items.count - cast(u64, hasImage)
    for index in first until last
    {
        let item = page.itemAt(index)
        if item.kind == .Text
        {
            item.invisibleText = true
            if kept != index
            {
                swap(page.itemAt(kept), item)
            }

            kept += 1
        }
    }

    if hasImage
    {
        if kept != last
        {
            swap(page.itemAt(kept), page.itemAt(last))
        }

        kept += 1
    }

    page.removeItemTail(kept)
}

private enum XObjectKind
{
    Unsupported
    Image
    Form
}

private struct XObjectAddress
{
    id:   u32
    kind: XObjectKind
}

private struct XObjectName
{
    bytes:   u64
    size:    u64
    address: XObjectAddress
}

private struct XObjectLookup
{
    dictionary: u32
    resolved:   bool
    recent:     [8] XObjectName
}

private func readXObjectAddress(parser: *PdfParser, dictionary: u32, name: string)->XObjectAddress
{
    let id = parser.resolve(parser.dictRaw(dictionary, name))
    if id == InvalidNode
    {
        return {}
    }

    let subtype = parser.name(parser.dict(id, "Subtype"))
    if subtype == "Image"
    {
        return {id: id, kind: .Image}
    }

    if subtype == "Form"
    {
        return {id: id, kind: .Form}
    }

    return {}
}

private func resolveXObject(parser: *PdfParser, resourcesId: u32, name: string, lookup: *XObjectLookup)->XObjectAddress
{
    if not lookup.resolved
    {
        lookup.dictionary = parser.dict(resourcesId, "XObject")
        lookup.resolved   = true
    }

    let dictionary = lookup.dictionary
    if dictionary == InvalidNode
    {
        return {}
    }

    if not name.count or name.count > #sizeof(u64)
    {
        return readXObjectAddress(parser, dictionary, name)
    }

    // Copy the short name because operand nodes are recycled after each operator.
    var bytes: u64
    Memory.copy(ref bytes, name.buffer, name.count)
    let words  = bytes ^ (bytes >> 32)
    let halves = words ^ (words >> 16)
    let hash   = halves ^ (halves >> 8)
    let cached = ref lookup.recent[hash & (lookup.recent.count - 1)]
    if cached.size == name.count and cached.bytes == bytes
    {
        return cached.address
    }

    let address = readXObjectAddress(parser, dictionary, name)
    deref cached = {bytes: bytes, size: name.count, address: address}
    return address
}

// Raises a failed item, or records it on the page when the read keeps partial pages.
private func omitOrRaise(parser: *PdfParser, page: *Page, kind: PageOmissionKind, name: string, outcome: *const Swag.Error, bounds = Math.Rectangle{}) fail
{
    if outcome.isEmpty()
    {
        return
    }

    if not parser.keepPartial or outcome.value() is DecodeCancelledError
    {
        try outcome.raise()
    }

    page.addOmission(kind, name, outcome, bounds)
}

// Returns the content of a page, whose streams follow each other as one.
//
// A stream that cannot be decoded is an omission of a partial page. It can change any state carried
// into the next one, so the content stops with what can still be read of it.
private func readPageContent(parser: *PdfParser, page: *Page, contents: u32, owned: *Array!{u8})->[..] const u8 fail
    where ends parser.nodes
    where ends owned
{
    var streams: Array!{u32}
    if parser.nodes[contents].kind != .Array
    {
        streams.add(contents)
    }
    else if parser.tryDecodePageFlateStreams(contents, owned)
    {
        return owned.toSlice()
    }
    else
    {
        streams = parser.nodes[contents].values
    }

    for id in streams
    {
        var decoded: Array!{u8}
        var stream:  [..] const u8 = []
        var outcome: Swag.Error
        catch { stream = try parser.decodeStreamView(id, ref decoded) } into outcome
        if not outcome.isEmpty()
        {
            try omitOrRaise(parser, page, .Content, "", ref outcome)

            // The last token can be cut, and would then have another meaning.
            let start = parser.decodeStreamPrefix(id)
            var count = start.count
            while count and not isDelimiter(start[count - 1])
            {
                count -= 1
            }

            owned.add(start.toSlice()[until count])
            break
        }

        if streams.count == 1
        {
            // The view is inside the document, or inside the buffer that now belongs to the caller.
            deref owned = #move decoded
            return stream
        }

        owned.add(stream)
        owned.add('\n')
    }

    return owned.toSlice()
}

private func appendXObject(parser: *PdfParser, page: *Page, resourcesId: u32, state: *const GraphicsState, address: XObjectAddress, depth: u32, decode: PageDecode) fail
{
    if address.kind == .Unsupported or
       (parser.hasOptionalContent and not parser.isOptionalContentVisible(parser.dict(address.id, "OC")))
    {
        return
    }

    switch address.kind
    {
    case .Form:
        try appendForm(parser, page, resourcesId, state, address.id, depth, decode)

    case .Image:
        if decode != .TextOnly
        {
            try appendImageItem(parser, page, state, address.id, resourcesId, depth)
        }

    case .Unsupported:
        break
    }
}

private func imageOmissionBounds(page: *const Page, state: *const GraphicsState)->Math.Rectangle
{
    var bounds = transformedBounds(state, page, 0, 0, 1, 1)
    if state.hasClip
    {
        bounds.intersect(state.clip)
    }

    return bounds
}

private func xObjectOmissionBounds(parser: *PdfParser, page: *const Page, state: *const GraphicsState, address: XObjectAddress)->Math.Rectangle
{
    if address.kind == .Image
    {
        return imageOmissionBounds(page, state)
    }

    var placed: GraphicsState
    placed.ctm = formTransform(parser, address.id, state.ctm)
    var bounds = formBounds(parser, page, address.id, ref placed).bounds
    if state.hasClip
    {
        bounds.intersect(state.clip)
    }

    return bounds
}

// Expands the abbreviated key an inline image dictionary uses.
private func inlineImageKey(key: string)->string
{
    switch key
    {
    case "BPC": return "BitsPerComponent"
    case "CS":  return "ColorSpace"
    case "D":   return "Decode"
    case "DP":  return "DecodeParms"
    case "F":   return "Filter"
    case "H":   return "Height"
    case "IM":  return "ImageMask"
    case "I":   return "Interpolate"
    case "W":   return "Width"
    case "L":   return "Length"
    }

    return key
}

// A complete content stream supplies one resource dictionary and owns the compared bytes.
private struct InlineJpegCache
{
    bytes: [..] const u8
    image: ImageReference
}

// Rebuilds the abbreviated inline dictionary in the parser that will decode the image.
private func readInlineImageDictionary(parser: *PdfParser, content: *PdfParser)->u32 fail
{
    var node: Node
    node.kind = .Dictionary
    var imported: HashTable!{u32, u32}
    for
    {
        content.skip()
        if content.pos >= content.bytes.count
        {
            fail InvalidFormatError{"PDF inline image has no data marker"}
        }

        if content.consumeWord("ID")
        {
            break
        }

        if content.bytes[content.pos] != '/'
        {
            fail InvalidFormatError{"PDF inline image dictionary needs a name key"}
        }

        let keyNode     = try content.parseName()
        var key: String = inlineImageKey(content.nodes[keyNode].text.toString())
        let value       = try content.parseValue()
        node.entries[key] = parser.importNode(content, value, ref imported)
    }

    return parser.addNode(#move node)
}

// Reads one `BI ... ID ... EI` inline image and paints it.
private func appendInlineImage(parser: *PdfParser, content: *PdfParser, page: *Page, resourcesId: u32, state: *const GraphicsState, cache: *InlineJpegCache, depth: u32, decode: PageDecode) fail
{
    let entry = content.pos
    let bytes = cache.bytes
    if decode == .Complete and bytes.count and bytes.count <= content.bytes.count - entry
    {
        let end = entry + bytes.count
        if (end == content.bytes.count or isDelimiter(content.bytes[end])) and
           not Memory.compare(content.bytes.buffer + entry, bytes.buffer, bytes.count)
        {
            content.pos = end
            var image = cache.image
            appendDecodedImageItem(parser, page, state, #move image, depth)
            return
        }
    }

    let imageId = try readInlineImageDictionary(parser, content)

    // Exactly one whitespace byte separates ID from the samples.
    if content.pos < content.bytes.count and isWhite(content.bytes[content.pos])
    {
        content.pos += 1
    }

    let start = content.pos

    var length = parser.integer(parser.dict(imageId, "Length"), -1)
    if length < 0 and not parser.hasStreamFilters(imageId)
    {
        // Unfiltered samples have a length the dictionary already implies.
        let width   = parser.integer(parser.dict(imageId, "Width"))
        let height  = parser.integer(parser.dict(imageId, "Height"))
        let bits    = parser.boolean(parser.dict(imageId, "ImageMask")) ? 1_s64 : parser.integer(parser.dict(imageId, "BitsPerComponent"), 8)
        let space   = #move try resolveImageSpace(parser, parser.dictRaw(imageId, "ColorSpace"), resourcesId, 0)
        let rowBits = cast(s64, space.components) * bits * width
        if width > 0 and height > 0 and bits > 0
        {
            length = (rowBits + 7) / 8 * height
        }
    }

    var end = Swag.U64.Max
    if length >= 0 and start + cast(u64, length) <= content.bytes.count
    {
        end = start + cast(u64, length)
    }
    else
    {
        end = findInlineImageEnd(content.bytes, start)
    }

    if end == Swag.U64.Max
    {
        fail InvalidFormatError{"PDF inline image has no EI marker"}
    }

    content.pos = end
    let closed = content.consumeWord("EI")
    if decode == .TextOnly
    {
        return
    }

    // The content buffer is alive throughout the synchronous image decode.
    parser.nodes[imageId].stream = Swag.makeSlice(content.bytes.buffer + start, end - start)
    defer { parser.nodes[imageId].stream = [] }
    var imageOutcome: Swag.Error
    var image:        #decltype(expect decodeImage(parser, imageId, resourcesId, state.fillColor))
    catch { image = try decodeImage(parser, imageId, resourcesId, state.fillColor) } into imageOutcome
    if not imageOutcome.isEmpty()
    {
        try omitOrRaise(parser, page, .InlineImage, "", ref imageOutcome, imageOmissionBounds(page, state))
        return
    }

    if closed and content.pos - entry <= 64 * 1024
    {
        let filter = parser.name(parser.dict(imageId, "Filter"))
        if (filter == "DCT" or filter == "DCTDecode") and
           not parser.boolean(parser.dict(imageId, "ImageMask"))
        {
            cache.bytes = Swag.makeSlice(content.bytes.buffer + entry, content.pos - entry)
            cache.image = image
        }
    }

    appendDecodedImageItem(parser, page, state, #move image, depth)
}

// Finds the `EI` that closes an inline image whose length cannot be computed.
private func findInlineImageEnd(bytes: [..] const u8, start: u64)->u64
{
    var pos = start
    while pos + 2 <= bytes.count
    {
        if bytes[pos] == 'E' and bytes[pos + 1] == 'I' and pos > start and isWhite(bytes[pos - 1])
        {
            if pos + 2 == bytes.count or isDelimiter(bytes[pos + 2])
            {
                return pos - 1
            }
        }

        pos += 1
    }

    return Swag.U64.Max
}

// Returns the painter mode a `/BM` name selects.
//
// Every mode the format defines is one the painter composites natively, separable and
// non-separable alike, so a name is either one of these or not a blend mode at all.
private func blendingMode(name: string)->struct { mode: BlendingMode, found: bool }
{
    switch name
    {
    case "Normal", "Compatible": return {mode: .Alpha, found: true}
    case "Multiply":   return {mode: .Multiply, found: true}
    case "Screen":     return {mode: .Screen, found: true}
    case "Overlay":    return {mode: .Overlay, found: true}
    case "Darken":     return {mode: .Darken, found: true}
    case "Lighten":    return {mode: .Lighten, found: true}
    case "ColorDodge": return {mode: .ColorDodge, found: true}
    case "ColorBurn":  return {mode: .ColorBurn, found: true}
    case "HardLight":  return {mode: .HardLight, found: true}
    case "SoftLight":  return {mode: .SoftLight, found: true}
    case "Difference": return {mode: .Difference, found: true}
    case "Exclusion":  return {mode: .Exclusion, found: true}
    case "Hue":        return {mode: .Hue, found: true}
    case "Saturation": return {mode: .Saturation, found: true}
    case "Color":      return {mode: .Color, found: true}
    case "Luminosity": return {mode: .Luminosity, found: true}
    }

    return {mode: .Alpha, found: false}
}

private func readStrokeDash(parser: *PdfParser, arrayId: u32, phase: f32, style: *PathStrokeStyle) fail
{
    if arrayId == InvalidNode or parser.nodes[arrayId].kind != .Array
    {
        fail InvalidFormatError{"PDF dash pattern needs an array"}
    }

    if not Math.isFinite(phase)
    {
        fail InvalidFormatError{"PDF dash phase needs a finite number"}
    }

    var pattern: Array!{f32}
    var hasPositiveLength = false
    for valueId in parser.nodes[arrayId].values
    {
        let value = nodeNumber(parser, valueId)
        if value < 0 or not Math.isFinite(value)
        {
            fail InvalidFormatError{"PDF dash lengths need non-negative finite numbers"}
        }

        pattern.add(value)
        hasPositiveLength = hasPositiveLength or value > 0
    }

    if pattern.count and not hasPositiveLength
    {
        fail InvalidFormatError{"PDF dash pattern needs a positive length"}
    }

    if pattern.count & 1
    {
        let count = pattern.count
        for i in count
        {
            pattern.add(pattern[i])
        }
    }

    style.dashPattern.free()
    style.dashPattern = #move pattern
    style.dashPhase   = phase
}

private func applyStrokeSetting(content: *PdfParser, op: string, ops: [..] const ContentOperand, state: *GraphicsState) fail
{
    switch op
    {
    case "w":
        if ops.count
        {
            let width = operandNumber(content, ops, ops.count - 1)
            if width < 0 or not Math.isFinite(width)
            {
                fail InvalidFormatError{"PDF line width needs a non-negative finite number"}
            }

            state.strokeWidth = width
        }

    case "J":
        if ops.count
        {
            let cap = operandInteger(content, ops, ops.count - 1)
            if not cap.found
            {
                fail InvalidFormatError{"PDF line cap needs an integer from 0 to 2"}
            }

            switch cap.value
            {
            case 0:  state.strokeStyle.cap = .Butt
            case 1:  state.strokeStyle.cap = .Round
            case 2:  state.strokeStyle.cap = .Square
            default: fail InvalidFormatError{"PDF line cap accepts values from 0 to 2"}
            }
        }

    case "j":
        if ops.count
        {
            let join = operandInteger(content, ops, ops.count - 1)
            if not join.found
            {
                fail InvalidFormatError{"PDF line join needs an integer from 0 to 2"}
            }

            switch join.value
            {
            case 0:  state.strokeStyle.join = .Miter
            case 1:  state.strokeStyle.join = .Round
            case 2:  state.strokeStyle.join = .Bevel
            default: fail InvalidFormatError{"PDF line join accepts values from 0 to 2"}
            }
        }

    case "M":
        if ops.count
        {
            let limit = operandNumber(content, ops, ops.count - 1)
            if limit < 1 or not Math.isFinite(limit)
            {
                fail InvalidFormatError{"PDF miter limit needs a finite number of at least 1"}
            }

            state.strokeStyle.miterLimit = limit
        }

    case "d":
        if ops.count >= 2
        {
            let arrayId = content.resolve(operandNode(ops, ops.count - 2))
            let phase   = operandNumber(content, ops, ops.count - 1)
            try readStrokeDash(content, arrayId, phase, ref state.strokeStyle)
        }

    default:
        break
    }
}

private func applyExtGStateFont(parser: *PdfParser, page: *const Page, state: *GraphicsState, font: u32)
{
    if font == InvalidNode or parser.nodes[font].kind != .Array or parser.nodes[font].values.count < 2
    {
        return
    }

    let fontId = parser.resolve(parser.nodes[font].values[0])
    for resource in page.fonts where resource.objectId == fontId
    {
        state.fontName = resource.name
        break
    }

    state.fontSize = nodeNumber(parser, parser.nodes[font].values[1])
}

private func applyExtGStateBlend(parser: *PdfParser, state: *GraphicsState, blend: u32)
{
    if blend == InvalidNode
    {
        return
    }

    if parser.nodes[blend].kind == .Array
    {
        for value in parser.nodes[blend].values
        {
            let picked = blendingMode(parser.name(parser.resolve(value)))
            if picked.found
            {
                state.blend = picked.mode
                break
            }
        }
    }
    else
    {
        let picked = blendingMode(parser.name(blend))
        if picked.found
        {
            state.blend = picked.mode
        }
    }
}

// A graphics state dictionary changes only the parameters it carries. Visiting its entries
// once keeps frequent alpha-only states from looking up each absent stroke attribute.
private func applyExtGState(parser: *PdfParser, page: *Page, resourcesId: u32, state: *GraphicsState, name: string, decode: PageDecode, visible: bool)
{
    let states = parser.dict(resourcesId, "ExtGState")
    let entry  = parser.dict(states, name)
    if entry == InvalidNode or parser.nodes[entry].kind != .Dictionary
    {
        return
    }

    for key, raw in parser.nodes[entry].entries
    {
        switch key.toString()
        {
        case "LW":
            let id = parser.resolve(raw)
            if id != InvalidNode
            {
                state.strokeWidth = nodeNumber(parser, id)
            }

        case "Font":
            applyExtGStateFont(parser, page, state, parser.resolve(raw))

        case "CA":
            let id = parser.resolve(raw)
            if id != InvalidNode
            {
                state.strokeAlpha = Math.saturate(nodeNumber(parser, id))
            }

        case "ca":
            let id = parser.resolve(raw)
            if id != InvalidNode
            {
                state.fillAlpha = Math.saturate(nodeNumber(parser, id))
            }

        case "BM":
            applyExtGStateBlend(parser, state, parser.resolve(raw))

        case "SMask":

            // The mask uses the transform in force at this operator.
            let id = parser.resolve(raw)
            if id != InvalidNode
            {
                state.softMask = readSoftMask(parser, entry, state.ctm)
            }

            if parser.keepPartial and
               decode == .Complete and
               visible and
               (id == InvalidNode or (not state.softMask.isActive() and parser.name(id) != "None"))
            {
                page.addOmission(.SoftMask, name, .Damaged, "PDF soft mask group is missing or invalid")
            }

        case "LC":
            if decode == .Complete
            {
                switch parser.integer(raw, -1)
                {
                case 0: state.strokeStyle.cap = .Butt
                case 1: state.strokeStyle.cap = .Round
                case 2: state.strokeStyle.cap = .Square
                }
            }

        case "LJ":
            if decode == .Complete
            {
                switch parser.integer(raw, -1)
                {
                case 0: state.strokeStyle.join = .Miter
                case 1: state.strokeStyle.join = .Round
                case 2: state.strokeStyle.join = .Bevel
                }
            }

        case "ML":
            if decode == .Complete
            {
                let limit = cast(f32, parser.number(raw, -1.0))
                if limit >= 1 and Math.isFinite(limit)
                {
                    state.strokeStyle.miterLimit = limit
                }
            }

        case "D":
            if decode == .Complete
            {
                let dash = parser.resolve(raw)
                if dash != InvalidNode and
                   parser.nodes[dash].kind == .Array and
                   parser.nodes[dash].values.count >= 2
                {
                    let array   = parser.nodes[dash].values[0]
                    let offset  = parser.nodes[dash].values[1]
                    let arrayId = parser.resolve(array)
                    let phase   = nodeNumber(parser, offset)
                    catch readStrokeDash(parser, arrayId, phase, ref state.strokeStyle)
                }
            }
        }
    }
}

// Decodes the transparency group behind a soft mask, once per group and transform.
//
// The group's marks are read into a page of the same dimensions as the one being decoded, so its
// coverage is expressed in the same coordinates as the marks it covers.
private func softMaskGroup(parser: *PdfParser, page: *const Page, mask: *const SoftMaskRef, transform: Transform2, depth: u32)->*SoftMaskGroup fail
{
    let key    = SoftMaskKey{mask.groupId, transform, page.width, page.height, mask.backdrop, mask.kind}
    let cached = parser.softMaskCache.tryFind(key)
    if cached
    {
        return ref cached.value
    }

    if depth >= MaxFormDepth
    {
        fail UnsupportedFormatError{"PDF soft mask nesting exceeds the supported depth"}
    }

    var group: SoftMaskGroup
    group.backdrop = mask.backdrop
    group.kind     = mask.kind
    group.page     = #move Page.create(page.width, page.height)

    var groupState: GraphicsState
    groupState.ctm = transform

    // An alpha mask's root is isolated by definition. It can paint directly into the mask
    // surface since that surface starts transparent and is used only for coverage.
    try appendForm(parser, ref group.page, InvalidNode, ref groupState, mask.groupId, depth + 1, .Complete, alphaMaskRoot: mask.kind == .Alpha)

    parser.softMaskCache.add(key, #move group)
    return ref parser.softMaskCache.tryFind(key)!.value
}

// Returns a colour dimmed by a constant alpha.
//
// The alpha is rounded the way a sample is, so a half-transparent black is the same 128 a
// document that stated it as a byte would have produced.
private func dimmed(color: Color, alpha: f32)->Color => color.withAlpha(componentByte(cast(f32, color.a) / 255.0 * alpha))

// Returns the mean coverage of an image whose alpha carries it.
private func meanCoverage(coverage: *const Image)->f32
{
    var total = 0_u64
    for y in cast(u64, coverage.height)
    {
        var source = coverage.pixels.storage() + y * cast(u64, coverage.rowStride)
        for _ in cast(u64, coverage.width)
        {
            total  += source[3]
            source += 4
        }
    }

    let count = cast(u64, coverage.width) * cast(u64, coverage.height)
    if not count
    {
        return 1
    }

    return cast(f32, total) / (cast(f32, count) * 255.0)
}

// Multiplies a soft mask's coverage into an image item's own alpha channel.
//
// An image is already a raster, so its coverage belongs in its samples: that is exact, needs no
// second texture, and keeps the item a single draw. The item's transform maps the unit square
// onto the page, which is what turns a sample position into the page point the coverage is
// stated at.
internal func maskImagePixels(item: *Item, coverage: *const Image, region: Math.Rectangle, cached: maybe *MaskedImageCache = null)
{
    let stored = item.image.value()
    if not stored or not stored.isValid() or not coverage.isValid()
    {
        return
    }

    Swag.assert(coverage.pixelFormat == .RGBA8)

    #[Swag.Inline]
    func editableImage(item: *Item, stored: *const Image)->*Image
    {
        if stored.pixelFormat != .RGBA8
        {
            var opaque = #move stored.convertedTo(.RGBA8)
            item.image = #move ImageReference.create(#move opaque)
        }

        return item.image.edit()
    }

    #[Swag.Inline]
    func maskCoordinate(point, origin, length: f32, count: s32)->s32
    {
        return Math.clamp(cast(s32, (point - origin) / length * cast(f32, count)), 0, count - 1)
    }

    let width    = cast(u64, stored.width)
    let height   = cast(u64, stored.height)
    let mask     = coverage.pixels.storage()
    let maskLast = coverage.height - 1
    let stride   = cast(u64, coverage.rowStride)

    if item.transform.m12 == 0 and item.transform.m21 == 0
    {
        // The image's horizontal samples are shared by every row.
        var columns: Array!{u32}
        columns.resize(width)
        for column in width
        {
            let u     = (cast(f32, column) + 0.5) / cast(f32, width)
            let point = item.transform.transformPoint({u, 0})
            columns[column] = cast(u32, maskCoordinate(point.x, region.x, region.width, coverage.width))
        }

        #[Swag.Inline]
        func maskRow(row, height: u64, item: *const Item, coverage: *const Image, region: Math.Rectangle)->u32
        {
            let v     = (cast(f32, height - row - 1) + 0.5) / cast(f32, height)
            let point = item.transform.transformPoint({0, v})
            return cast(u32, maskCoordinate(point.y, region.y, region.height, coverage.height))
        }

        let eligible = width * height * 4 <= SoftMaskImageCacheByteLimit ? cached : null
        var original: ImageReference
        var rows:     Array!{u32}
        if eligible
        {
            rows.resize(height)
            for row in height
            {
                rows[row] = maskRow(row, height, item, coverage, region)
            }

            // Comparing the actual indices preserves sampling at floating-point ties after translation.
            if eligible.source.value() == stored and
               Slice.equals(columns.toSlice(), eligible.columns.toSlice()) and
               Slice.equals(rows.toSlice(), eligible.rows.toSlice())
            {
                item.image = eligible.image
                return
            }

            original = item.image
        }

        let image  = editableImage(item, stored)
        let source = columns.storage()
        for row in height
        {
            let y      = eligible ? rows[row] : maskRow(row, height, item, coverage, region)
            let alpha  = mask + cast(u64, cast(u32, maskLast) - y) * stride
            let words  = cast([*] const s32, alpha)
            let pixels = image.pixels.storage() + row * cast(u64, image.rowStride)
            var column = 0_u64
            while width - column >= 4
            {
                let dst     = pixels + column * 4
                let colors  = cast #bit(Math.Simd.U32x4, Math.Simd.load(dst))
                let weights = cast #bit(Math.Simd.U32x4, Math.Simd.gather(words, Math.Simd.load(source + column))) >> 24
                let product = (colors >> 24) * weights + 1_u32
                let covered = (product + (product >> 8)) >> 8
                let rgba    = (colors & 0x00FF_FFFF_u32) | (covered << 24)
                Math.Simd.store(dst, cast #bit(Math.Simd.U8x16, rgba))
                column += 4
            }

            for i in column until width
            {
                pixels[i * 4 + 3] = cast(u8, (cast(u32, pixels[i * 4 + 3]) * alpha[cast(u64, source[i]) * 4 + 3]) / 255)
            }
        }

        if eligible
        {
            eligible.source  = #move original
            eligible.image   = item.image
            eligible.columns = #move columns
            eligible.rows    = #move rows
        }

        return
    }

    let image = editableImage(item, stored)
    for row in height
    {
        // An image stores its rows bottom-up while its unit square runs top-down.
        let v      = (cast(f32, height - row - 1) + 0.5) / cast(f32, height)
        var pixels = image.pixels.storage() + row * cast(u64, image.rowStride)
        for column in width
        {
            let u     = (cast(f32, column) + 0.5) / cast(f32, width)
            let point = item.transform.transformPoint({u, v})
            let x     = maskCoordinate(point.x, region.x, region.width, coverage.width)
            let y     = maskCoordinate(point.y, region.y, region.height, coverage.height)
            let alpha = mask[cast(u64, maskLast - y) * stride + cast(u64, x) * 4 + 3]
            pixels[3] = cast(u8, ((cast(u32, pixels[3]) * alpha) / 255))
            pixels    += 4
        }
    }
}

// A gradient and its mask both use a brush texture. Rasterize the gradient support at
// the mask's sample density, so the regular image painter can carry both color and coverage.
// The shaped clip stays with the image and is evaluated at the output resolution.
private func maskShading(parser: *PdfParser, page: *Page, group: *SoftMaskGroup, item: *Item, bounds: Math.Rectangle, shift: Math.Vector2) fail
{
    var region = Math.Rectangle.intersect(bounds, {0, 0, page.width, page.height})
    if item.hasClip
    {
        region.intersect(item.clip)
    }

    if not validLinkBounds(region) or not item.fillColor.a
    {
        return
    }

    const MaxPagePixels   = 16 * 1024 * 1024_u64
    const MaxPageShadings = 256_u32
    let options = softMaskRasterOptions(region, Color.fromArgb(Argb.Zero))
    let raster  = try checkRasterBounds(page.width, page.height, options)
    let pixels  = cast(u64, raster.width) * cast(u64, raster.height)
    if parser.maskedShadingCount >= MaxPageShadings or pixels > MaxPagePixels - parser.maskedShadingPixels
    {
        fail UnsupportedFormatError{"PDF masked shading raster budget exceeded"}
    }

    parser.maskedShadingPixels += pixels
    parser.maskedShadingCount  += 1
    try checkDecodeCancellation()

    var local = region
    local.x -= shift.x
    local.y -= shift.y
    let coverage = #move try softMaskCoverage(group, local)
    if not coverage.isValid()
    {
        fail InvalidFormatError{"PDF shading mask coverage could not be rasterized"}
    }

    var shadingPage = #move Page.create(page.width, page.height)
    shadingPage.axialShadings.add(page.axialShadings[item.paintResourceIndex])
    var gradient = deref item
    gradient.fillColor = Color.fromArgb(Argb.White)
    gradient.blend     = .Alpha
    gradient.clipPath  = InvalidClipPath
    gradient.paintResourceIndex = 0
    shadingPage.appendItem(#move gradient)
    var pixelsImage = #move try renderPageRaster(ref shadingPage, options, raster, isolatedLayer: true)
    if not pixelsImage.isValid()
    {
        fail InvalidFormatError{"PDF masked shading could not be rasterized"}
    }

    // The last raster pixel can extend just beyond the logical rectangle. The original
    // rectangle and shape still clip it, while the two raster sources share pixel centers.
    let extent    = Math.Rectangle{region.x, region.y, raster.width / options.scale, raster.height / options.scale}
    var composite = #move Item.createImage()
    composite.image     = #move ImageReference.create(#move pixelsImage)
    composite.transform = {extent.width, 0, 0, extent.height, extent.x, extent.y}
    composite.fillColor = item.fillColor
    composite.blend     = item.blend
    composite.clip      = region
    composite.hasClip   = true
    composite.clipPath  = item.clipPath
    maskImagePixels(ref composite, ref coverage, extent)
    composite.refreshPaintBounds()
    deref item = #move composite
}

// Multiplies a soft mask's coverage into one already-built item.
//
// A mask that cannot be built leaves the mark at full strength, which is what the page showed
// before masks were read at all: losing a shadow's softness beats losing the mark under it.
private func maskItem(parser: *PdfParser, page: *Page, mask: *const SoftMaskRef, item: *Item, depth: u32) fail
{
    item.materializeType3Path()
    if item.kind == .Text and item.invisibleText
    {
        return
    }

    let transform = mask.groupTransform()
    let group     = try softMaskGroup(parser, page, mask, transform, depth)

    item.refreshPaintBounds()
    let region = item.maskRegion()
    if not region.known
    {
        return
    }

    // Page coordinates run downwards, so the PDF translation's y component reverses.
    let shift = Math.Vector2{mask.ctm.tx - transform.tx, transform.ty - mask.ctm.ty}
    if item.hasAxialShading
    {
        try maskShading(parser, page, group, item, region.rect, shift)
        return
    }

    var local = region.rect
    local.x -= shift.x
    local.y -= shift.y
    if item.kind == .Image and local == group.cachedRegion and group.cachedCoverage.isValid()
    {
        maskImagePixels(item, ref group.cachedCoverage, region.rect, ref group.cachedImage)
        return
    }

    var coverage = try softMaskCoverage(group, local)
    if not coverage.isValid()
    {
        return
    }

    switch item.kind
    {
    case .Image:

        // An image is already a raster, so its coverage belongs in its own samples: exact, and it
        // keeps the item a single draw with no second texture.
        if parser.softMaskCache.count <= SoftMaskCoverageCacheGroupLimit and coverage.byteCount <= SoftMaskCoverageCacheByteLimit
        {
            group.cachedRegion   = local
            group.cachedCoverage = #move coverage
            group.cachedImage    = {}
            maskImagePixels(item, ref group.cachedCoverage, region.rect, ref group.cachedImage)
        }
        else
        {
            maskImagePixels(item, ref coverage, region.rect)
        }

    case .Text:

        // A run is drawn from the glyph atlas, which is the one texture the painter samples for
        // it, so its coverage cannot vary across the run. The mean over the run's own box is what
        // remains expressible: exact for the uniform mask a whole faded layer uses, and an
        // approximation for a gradient crossing a single line of text.
        item.fillColor = dimmed(item.fillColor, meanCoverage(ref coverage))

    case .Path:
        item.multiplyMask(#move coverage, region.rect)
    }
}

// Records one item under the transparency the graphics state establishes.
//
// Constant alpha reaches the mark through its own colour, a blend mode travels to the painter,
// and a soft mask becomes the coverage the mark is multiplied by.
private func applyItemSoftMask(parser: *PdfParser, page: *Page, mask: *const SoftMaskRef, item: *Item, depth: u32)
{
    var outcome: Swag.Error
    catch { try maskItem(parser, page, mask, item, depth) } into outcome
    if not outcome.isEmpty() and not (outcome.value() is DecodeCancelledError)
    {
        // Keep a shading under an unreadable mask from painting at full opacity.
        if item.hasAxialShading
        {
            item.fillColor = item.fillColor.withAlpha(0)
        }

        if parser.keepPartial
        {
            item.refreshPaintBounds()
            page.addOmission(.SoftMask, "", ref outcome, item.maskRegion().rect)
        }
    }
}

private func appendPaintedItem(parser: *PdfParser, page: *Page, state: *const GraphicsState, item: #move Item, depth: u32, decode: PageDecode)
{
    item.blend = state.blend
    if decode == .Complete and state.softMask.isActive()
    {
        applyItemSoftMask(parser, page, ref state.softMask, ref item, depth)
    }

    page.appendItem(#move item)
}

// Applies to a transparency group's result the transparency that was in force around it.
//
// A group is composited as a unit and only then combined with the page, so the constant alpha
// and the soft mask outside it belong to that result — not to the marks inside, which state
// their own and must not be able to clear the group's. `first` is where the group's items begin.
//
// The marks are masked one at a time rather than composited together first, which is the same
// result whenever they do not overlap, and every drop shadow, vignette and fade a document
// expresses this way is a single mark under its mask.
private func applyGroupTransparency(parser: *PdfParser, page: *Page, first: u64, mask: *const SoftMaskRef, alpha: f32, depth: u32)
{
    for index in first until page.items.count
    {
        let item = page.itemAt(index)
        if alpha < 1
        {
            item.fillColor   = dimmed(item.fillColor, alpha)
            item.strokeColor = dimmed(item.strokeColor, alpha)
        }

        if mask.isActive()
        {
            applyItemSoftMask(parser, page, mask, item, depth)
        }
    }
}

private func interpretContent!{Replay: bool}(parser: *PdfParser, page: *Page, resourcesId: u32, bytes: [..] const u8, decode: PageDecode, initialState: maybe *const GraphicsState, depth: u32, syntax: maybe *const FormSyntax) fail
{
    var content        = PdfParser{bytes: bytes}
    var operands:       Array!{ContentOperand}
    var state          = initialState ? deref initialState : {}
    var stack:          Array!{GraphicsState}
    var path:           LinePathList
    var current:        maybe *LinePath
    var textClip:       TextClip
    var jpeg           = InlineJpegCache{bytes: [], image: {}}
    var xobjects:       XObjectLookup
    var tilingPatterns: HashTable!{u32, RectangularTilingPattern}
    var remainingTiles = 4096_u64
    let patternCtm     = state.ctm
    state.coloredPatternSpace = false
    state.patternComponents   = 0
    state.fillPattern         = InvalidNode
    let opaquePatternBase = state.fillAlpha == 1 and state.blend == .Alpha and not state.softMask.isActive()

    // A `W` operator names the path under construction as the next clip, and the painting
    // operator that ends the path is what puts it into effect.
    var pendingClip:        bool
    var pendingClipEvenOdd: bool
    var values:             [8] f32

    // Marked-content scopes follow BMC/BDC/EMC, independently of saved graphics states.
    // The first invisible ancestor suffices even when marked-content scopes are nested.
    var markedDepth: u64
    var hiddenDepth: u64

    #static if Replay
    {
        // Nested forms can grow the cache table; these slices own no table pointers.
        let commands       = syntax!.commands.toSlice()
        let cachedOperands = syntax!.operands.toSlice()
        var instruction: u64
    }

    while content.pos < bytes.count
    {
        try checkDecodeCancellation()
        #static if Replay
        {
            if instruction == commands.count
            {
                break
            }

            let command = commands[instruction]
            content.pos = cast(u64, command.offset) + command.size
            let op  = Swag.makeString(bytes.buffer + command.offset, command.size)
            let ops = cachedOperands[command.first until command.first + command.count]
            instruction += 1
        }
        else
        {
            content.skip()
            if content.pos >= bytes.count
            {
                break
            }

            let c = bytes[content.pos]
            if isDigit(c) or c == '+' or c == '-' or c == '.'
            {
                operands.add({number: parseContentNumber(ref content), node: InvalidNode})
                continue
            }

            if c == '/' or c == '(' or c == '[' or c == '<'
            {
                operands.add({number: 0, node: try content.parseValue()})
                continue
            }

            let start = content.pos
            while content.pos < bytes.count and not isDelimiter(bytes[content.pos])
            {
                content.pos += 1
            }

            if content.pos == start
            {
                content.pos += 1
                if c == '>' and content.pos < bytes.count and bytes[content.pos] == '>'
                {
                    content.pos += 1
                }

                // A top-level delimiter has a known end. Drop its operands, which otherwise
                // could turn a later operator with missing operands into a paint command.
                if parser.keepPartial
                {
                    if not hiddenDepth
                    {
                        let token = Swag.makeString(bytes.buffer + start, content.pos - start)
                        page.addOmission(.Content, token, .Damaged, "Unexpected delimiter in PDF content stream")
                    }

                    operands.clear()
                    content.nodes.clear()
                }

                continue
            }

            let op  = cast(string, Swag.makeSlice(bytes.buffer + start, content.pos - start))
            let ops = operands.toSlice()
        }

        let visible = not hiddenDepth
        let paint   = visible ? decode : PageDecode.TextOnly
        switch op
        {
        case "BMC", "BDC":
            markedDepth += 1
            if op == "BDC" and
               parser.hasOptionalContent and
               visible and
               ops.count >= 2 and
               content.name(ops[ops.count - 2].node) == "OC"
            {
                let name     = content.name(ops[ops.count - 1].node)
                let property = parser.dict(parser.dict(resourcesId, "Properties"), name)
                if not parser.isOptionalContentVisible(property)
                {
                    hiddenDepth = markedDepth
                }
            }

        case "EMC":
            if markedDepth
            {
                if markedDepth == hiddenDepth
                {
                    hiddenDepth = 0
                }

                markedDepth -= 1
            }

        case "q":
            stack.add(state)

        case "Q":
            if stack.count
            {
                var restored = #move stack.popBack()
                Swag.drop(ref state, 1)
                Swag.init(ref state, 1)
                state = #move restored
            }

        case "cm":
            if ops.count >= 6
            {
                let n      = ops.count - 6
                let a      = operandNumber(ref content, ops, n)
                let b      = operandNumber(ref content, ops, n + 1)
                let c      = operandNumber(ref content, ops, n + 2)
                let d      = operandNumber(ref content, ops, n + 3)
                let e      = operandNumber(ref content, ops, n + 4)
                let f      = operandNumber(ref content, ops, n + 5)
                var matrix = Transform2{a, b, c, d, e, f}
                matrix.multiply(state.ctm)
                state.ctm = matrix
            }

        case "w", "J", "j", "M", "d":

            // These operators have already consumed their operands and only change state
            // after validation, so a partial read can retain the preceding stroke setting.
            var outcome: Swag.Error
            catch { try applyStrokeSetting(ref content, op, ops, ref state) } into outcome
            try omitOrRaise(parser, page, .Content, op, ref outcome)

        case "gs":
            if ops.count
            {
                applyExtGState(parser, page, resourcesId, ref state, content.name(ops[ops.count - 1].node), decode, visible)
            }

        case "g":
            if ops.count
            {
                state.fillSpace.palette.free()
                state.fillSpace           = deviceSpace(.Gray, 1)
                state.coloredPatternSpace = false
                state.patternComponents   = 0
                state.fillPattern         = InvalidNode
                state.fillColor           = grayColor(operandNumber(ref content, ops, ops.count - 1))
            }

        case "G":
            if ops.count
            {
                state.strokeSpace.palette.free()
                state.strokeSpace = deviceSpace(.Gray, 1)
                state.strokeColor = grayColor(operandNumber(ref content, ops, ops.count - 1))
            }

        case "rg":
            if ops.count >= 3
            {
                state.fillSpace.palette.free()
                state.fillSpace           = deviceSpace(.Rgb, 3)
                state.coloredPatternSpace = false
                state.patternComponents   = 0
                state.fillPattern         = InvalidNode
                state.fillColor           = rgbColor(operandNumber(ref content, ops, ops.count - 3), operandNumber(ref content, ops, ops.count - 2), operandNumber(ref content, ops, ops.count - 1))
            }

        case "RG":
            if ops.count >= 3
            {
                state.strokeSpace.palette.free()
                state.strokeSpace = deviceSpace(.Rgb, 3)
                state.strokeColor = rgbColor(operandNumber(ref content, ops, ops.count - 3), operandNumber(ref content, ops, ops.count - 2), operandNumber(ref content, ops, ops.count - 1))
            }

        case "k":
            if ops.count >= 4
            {
                state.fillSpace.palette.free()
                state.fillSpace           = deviceSpace(.Cmyk, 4)
                state.coloredPatternSpace = false
                state.patternComponents   = 0
                state.fillPattern         = InvalidNode
                state.fillColor           = cmykColor(operandNumber(ref content, ops, ops.count - 4), operandNumber(ref content, ops, ops.count - 3), operandNumber(ref content, ops, ops.count - 2), operandNumber(ref content, ops, ops.count - 1))
            }

        case "K":
            if ops.count >= 4
            {
                state.strokeSpace.palette.free()
                state.strokeSpace = deviceSpace(.Cmyk, 4)
                state.strokeColor = cmykColor(operandNumber(ref content, ops, ops.count - 4), operandNumber(ref content, ops, ops.count - 3), operandNumber(ref content, ops, ops.count - 2), operandNumber(ref content, ops, ops.count - 1))
            }

        case "cs", "CS":
            if ops.count
            {
                // The operand is a name parsed by the content scanner, so it is resolved
                // against the page resources rather than through a document node.
                var picked = deviceSpace(.Gray, 1)
                var spaceErrorOutcome: Swag.Error
                var space: #decltype(expect resolveNamedColorSpace(parser, content.name(ops[ops.count - 1].node), resourcesId, 0))
                catch { space = try resolveNamedColorSpace(parser, content.name(ops[ops.count - 1].node), resourcesId, 0, forPaint: decode == .Complete) } into spaceErrorOutcome
                let spaceError = spaceErrorOutcome.value()
                if spaceError == null
                {
                    picked = space
                }
                else
                {
                    picked.unsupported = true
                }

                if op == "cs"
                {
                    state.coloredPatternSpace = picked.unsupported and
                                                decode == .Complete and
                                                isColoredPatternSpace(parser, resourcesId, content.name(ops[ops.count - 1].node))
                    state.patternComponents = decode == .Complete ? patternBaseComponents(parser, resourcesId, content.name(ops[ops.count - 1].node)) : 0
                    state.fillPattern       = InvalidNode
                    state.fillColor         = initialSpaceColor(ref picked, parser)
                    state.fillSpace.palette.free()
                    state.fillSpace = #move picked
                }
                else
                {
                    state.strokeColor = initialSpaceColor(ref picked, parser)
                    state.strokeSpace.palette.free()
                    state.strokeSpace = #move picked
                }
            }

        case "sc", "scn", "SC", "SCN":
            if op == "scn" and state.patternComponents
            {
                let count = ops.count ? colorComponents(ref content, ops[0 until ops.count - 1], values) : 0
                if count == state.patternComponents and ops.count == cast(u64, count) + 1
                {
                    let name = content.name(ops[ops.count - 1].node)
                    state.fillPattern = resolveFillPattern(parser, page, resourcesId, name, visible)
                    if state.fillPattern != InvalidNode
                    {
                        state.fillColor = count == 1 ? grayColor(values[0]) : rgbColor(values[0], values[1], values[2])
                    }
                }

                break
            }

            if op == "scn" and state.coloredPatternSpace
            {
                state.fillPattern = InvalidNode
                if ops.count == 1
                {
                    let name = content.name(ops[0].node)
                    state.fillPattern = resolveFillPattern(parser, page, resourcesId, name, visible)
                }

                break
            }

            let count = colorComponents(ref content, ops, values)
            if count
            {
                let stroke = op == "SC" or op == "SCN"
                let space  = stroke ? ref state.strokeSpace : ref state.fillSpace
                let color  = spaceColor(space, values[0 until count], parser)
                if stroke
                {
                    state.strokeColor = color
                }
                else
                {
                    state.fillColor = color
                }
            }

        case "m":
            if ops.count >= 2 and decode != .TextOnly
            {
                let start = transformPoint(ref state, page, operandNumber(ref content, ops, ops.count - 2), operandNumber(ref content, ops, ops.count - 1))
                discard currentPath(ref path, ref current, start)
            }

        case "l":
            if current and ops.count >= 2
            {
                let p = transformPoint(ref state, page, operandNumber(ref content, ops, ops.count - 2), operandNumber(ref content, ops, ops.count - 1))
                current.lineTo(p.x, p.y)
            }

        case "c":
            if current and ops.count >= 6
            {
                let n  = ops.count - 6
                let c1 = transformPoint(ref state, page, operandNumber(ref content, ops, n), operandNumber(ref content, ops, n + 1))
                let c2 = transformPoint(ref state, page, operandNumber(ref content, ops, n + 2), operandNumber(ref content, ops, n + 3))
                let p  = transformPoint(ref state, page, operandNumber(ref content, ops, n + 4), operandNumber(ref content, ops, n + 5))
                current.bezierTo(p.x, p.y, c1.x, c1.y, c2.x, c2.y)
            }

        case "v":

            // The first control point of `v` is the current point itself.
            if current and ops.count >= 4
            {
                let n  = ops.count - 4
                let c1 = current.endPoint
                let c2 = transformPoint(ref state, page, operandNumber(ref content, ops, n), operandNumber(ref content, ops, n + 1))
                let p  = transformPoint(ref state, page, operandNumber(ref content, ops, n + 2), operandNumber(ref content, ops, n + 3))
                current.bezierTo(p.x, p.y, c1.x, c1.y, c2.x, c2.y)
            }

        case "y":

            // The second control point of `y` is its own end point.
            if current and ops.count >= 4
            {
                let n  = ops.count - 4
                let c1 = transformPoint(ref state, page, operandNumber(ref content, ops, n), operandNumber(ref content, ops, n + 1))
                let p  = transformPoint(ref state, page, operandNumber(ref content, ops, n + 2), operandNumber(ref content, ops, n + 3))
                current.bezierTo(p.x, p.y, c1.x, c1.y, p.x, p.y)
            }

        case "h":
            current?.close()

        case "re":
            if ops.count >= 4 and decode != .TextOnly
            {
                let n    = ops.count - 4
                let x    = operandNumber(ref content, ops, n)
                let y    = operandNumber(ref content, ops, n + 1)
                let w    = operandNumber(ref content, ops, n + 2)
                let h    = operandNumber(ref content, ops, n + 3)
                let p0   = transformPoint(ref state, page, x, y)
                let p1   = transformPoint(ref state, page, x + w, y)
                let p2   = transformPoint(ref state, page, x + w, y + h)
                let p3   = transformPoint(ref state, page, x, y + h)
                let rect = currentPath(ref path, ref current, p0)
                rect.lineTo(p1.x, p1.y)
                rect.lineTo(p2.x, p2.y)
                rect.lineTo(p3.x, p3.y)
                rect.close()
            }

        case "W", "W*":

            // The operator only marks the path as the next clip; the painting operator that
            // follows is what ends the path and puts the clip into effect.
            pendingClip        = true
            pendingClipEvenOdd = op == "W*"

        case "S":
            applyPendingClip(page, ref state, ref path, pendingClipEvenOdd, ref pendingClip, decode)
            appendPathItem(parser, page, ref path, ref state, false, true, false, depth, paint)
            current = null

        case "s":
            applyPendingClip(page, ref state, ref path, pendingClipEvenOdd, ref pendingClip, decode)
            appendPathItem(parser, page, ref path, ref state, false, true, true, depth, paint)
            current = null

        // A star names the alternating rule, under which two overlapping contours cancel
        // instead of merging; without it a ring drawn as two circles fills solid.
        case "f", "F", "f*":
            applyPendingClip(page, ref state, ref path, pendingClipEvenOdd, ref pendingClip, decode)
            if paint == .Complete and state.fillPattern != InvalidNode
            {
                try appendPatternFill(parser, page, resourcesId, ref state, patternCtm, ref path, op == "f*", opaquePatternBase, ref tilingPatterns, ref remainingTiles, depth, decode)
                path.clear()
            }
            else
            {
                appendPathItem(parser, page, ref path, ref state, true, false, false, depth, paint, op == "f*")
            }

            current = null

        case "B", "B*", "b", "b*":
            applyPendingClip(page, ref state, ref path, pendingClipEvenOdd, ref pendingClip, decode)
            let evenOdd = op == "B*" or op == "b*"
            if paint == .Complete and state.fillPattern != InvalidNode
            {
                // The pattern paints first and the outline follows over it.
                var fillPath: LinePathList = path
                try appendPatternFill(parser, page, resourcesId, ref state, patternCtm, ref fillPath, evenOdd, opaquePatternBase, ref tilingPatterns, ref remainingTiles, depth, decode)
                appendPathItem(parser, page, ref path, ref state, false, true, op == "b" or op == "b*", depth, decode)
            }
            else
            {
                appendPathItem(parser, page, ref path, ref state, true, true, op == "b" or op == "b*", depth, paint, evenOdd)
            }

            current = null

        case "n":
            applyPendingClip(page, ref state, ref path, pendingClipEvenOdd, ref pendingClip, decode)
            path.clear()
            current = null

        case "BT":
            state.textMatrix = Transform2.Identity
            state.lineMatrix = Transform2.Identity
            textClip.reset()

        case "ET":
            if parser.keepPartial and paint == .Complete and textClip.incomplete
            {
                page.addOmission(.TextClip, "", .Unsupported, "PDF text clipping outlines could not be resolved")
            }

            textClip.apply(page, ref state)

        case "Tf":
            if ops.count >= 2
            {
                state.fontName = content.name(operandNode(ops, ops.count - 2))
                state.fontSize = operandNumber(ref content, ops, ops.count - 1)
            }

        case "Tc":
            if ops.count
            {
                state.charSpacing = operandNumber(ref content, ops, ops.count - 1)
            }

        case "Tw":
            if ops.count
            {
                state.wordSpacing = operandNumber(ref content, ops, ops.count - 1)
            }

        case "Tz":
            if ops.count
            {
                state.horizScale = operandNumber(ref content, ops, ops.count - 1) / 100.0
            }

        case "TL":
            if ops.count
            {
                state.leading = operandNumber(ref content, ops, ops.count - 1)
            }

        case "Ts":
            if ops.count
            {
                state.rise = operandNumber(ref content, ops, ops.count - 1)
            }

        case "Tr":
            if ops.count
            {
                // An unknown mode leaves the current one, as in other readers.
                let mode = operandInteger(ref content, ops, ops.count - 1).value
                if mode >= 0 and mode <= 7
                {
                    state.renderMode = mode
                }
            }

        case "Tm":
            if ops.count >= 6
            {
                let n = ops.count - 6
                state.textMatrix = Transform2{operandNumber(ref content, ops, n), operandNumber(ref content, ops, n + 1), operandNumber(ref content, ops, n + 2), operandNumber(ref content, ops, n + 3), operandNumber(ref content, ops, n + 4), operandNumber(ref content, ops, n + 5)}
                state.lineMatrix = state.textMatrix
            }

        case "Td":
            if ops.count >= 2
            {
                moveTextLine(ref state, operandNumber(ref content, ops, ops.count - 2), operandNumber(ref content, ops, ops.count - 1))
            }

        case "TD":
            if ops.count >= 2
            {
                let y = operandNumber(ref content, ops, ops.count - 1)
                state.leading = -y
                moveTextLine(ref state, operandNumber(ref content, ops, ops.count - 2), y)
            }

        case "T*":
            moveTextLine(ref state, 0, -state.leading)

        case "Tj":
            if ops.count
            {
                appendText(parser, page, resourcesId, ref state, content.stringValue(ops[ops.count - 1].node), depth, decode, ref textClip, patternCtm, opaquePatternBase, ref tilingPatterns, ref remainingTiles, visible)
            }

        case "'":
            if ops.count
            {
                moveTextLine(ref state, 0, -state.leading)
                appendText(parser, page, resourcesId, ref state, content.stringValue(ops[ops.count - 1].node), depth, decode, ref textClip, patternCtm, opaquePatternBase, ref tilingPatterns, ref remainingTiles, visible)
            }

        case "\"":
            if ops.count >= 3
            {
                state.wordSpacing = operandNumber(ref content, ops, ops.count - 3)
                state.charSpacing = operandNumber(ref content, ops, ops.count - 2)
                moveTextLine(ref state, 0, -state.leading)
                appendText(parser, page, resourcesId, ref state, content.stringValue(ops[ops.count - 1].node), depth, decode, ref textClip, patternCtm, opaquePatternBase, ref tilingPatterns, ref remainingTiles, visible)
            }

        case "TJ":
            if ops.count
            {
                let arrayId = content.resolve(ops[ops.count - 1].node)
                if arrayId != InvalidNode and content.nodes[arrayId].kind == .Array
                {
                    var vertical: bool
                    if page.hasVerticalFonts
                    {
                        let index = fontIndex(parser, page, resourcesId, state.fontName.toString())
                        vertical = index < page.fonts.count and page.fonts[index].usesVerticalText()
                    }

                    for value in content.nodes[arrayId].values
                    {
                        let id = content.resolve(value)
                        if id != InvalidNode and content.nodes[id].kind == .String
                        {
                            appendText(parser, page, resourcesId, ref state, content.nodes[id].text.toString(), depth, decode, ref textClip, patternCtm, opaquePatternBase, ref tilingPatterns, ref remainingTiles, visible)
                        }
                        else if id != InvalidNode
                        {
                            let adjustment = -cast(f32, content.number(id)) * state.fontSize
                            advanceText(ref state, (vertical ? adjustment : adjustment * state.horizScale) / 1000.0, vertical)
                        }
                    }
                }
            }

        case "Do":
            if visible and ops.count
            {
                let name    = content.name(ops[ops.count - 1].node)
                let address = resolveXObject(parser, resourcesId, name, ref xobjects)
                var outcome: Swag.Error
                catch { try appendXObject(parser, page, resourcesId, ref state, address, depth, decode) } into outcome
                if not outcome.isEmpty()
                {
                    let kind   = address.kind == .Form ? PageOmissionKind.Form : PageOmissionKind.Image
                    let bounds = parser.keepPartial ? xObjectOmissionBounds(parser, page, ref state, address) : Math.Rectangle{}
                    try omitOrRaise(parser, page, kind, name, ref outcome, bounds)
                }
            }

        case "sh":
            #static if not Replay
            {
                // A named resource keeps the Form on this parser path with live operands.
                if paint == .Complete and ops.count
                {
                    let name = content.name(ops[ops.count - 1].node)
                    appendGradientShading(parser, page, ref state, resourcesId, name, depth)
                }
            }

        case "BI":

            // A failed decode is recorded inside; what reaches here is a header the stream
            // cannot be resynchronized after, so the rest of the content is not read.
            var outcome: Swag.Error
            catch { try appendInlineImage(parser, ref content, page, resourcesId, ref state, ref jpeg, depth, paint) } into outcome
            try omitOrRaise(parser, page, .InlineImage, "", ref outcome)
            if not outcome.isEmpty()
            {
                #static if Replay
                {
                    instruction = commands.count
                }
                else
                {
                    content.pos = bytes.count
                }
            }

        default:
            break
        }

        #static if not Replay
        {
            operands.clear()

            // Nothing outlives the operator that consumed it: a name or a string is copied into the
            // state or the item that keeps it, so the nodes behind this operator's operands can go
            // back. Left to grow, the table would hold the whole content stream at once.
            content.nodes.clear()
        }
    }

    try checkDecodeCancellation()
}

private func parseContent(parser: *PdfParser, page: *Page, resourcesId: u32, bytes: [..] const u8, decode: PageDecode, initialState: maybe *const GraphicsState = null, depth = 0_u32) fail
{
    try interpretContent!{false}(parser, page, resourcesId, bytes, decode, initialState, depth, null)
}

private func decodeFonts(parser: *PdfParser, page: *Page, resourcesId: u32, decode: PageDecode) fail
{
    let fontsId = parser.dict(resourcesId, "Font")
    if fontsId == InvalidNode or parser.nodes[fontsId].kind != .Dictionary
    {
        return
    }

    for name, raw in parser.nodes[fontsId].entries
    {
        try checkDecodeCancellation()
        let fontId = parser.resolve(raw)
        if fontId == InvalidNode
        {
            continue
        }

        var found = false
        for font in page.fonts where font.objectId == fontId
        {
            found = true
            break
        }

        if found
        {
            continue
        }

        let cached = parser.fontCache.tryFind(fontId)
        if cached
        {
            page.hasVerticalFonts = page.hasVerticalFonts or cached.value.usesVerticalText()

            // The resource name is the key this page filed the font under, and two pages may
            // file the same object under different names; everything else about the font is a
            // property of the object.
            if decode == .TextOnly
            {
                page.fonts.add(cached.value.copyForText(name.toString()))
                continue
            }

            var shared: FontResource = cached.value
            if shared.pendingProgramDescriptor != InvalidNode
            {
                var programOutcome: Swag.Error
                catch { try loadFontProgram(parser, ref shared) } into programOutcome
                if not programOutcome.isEmpty()
                {
                    try omitOrRaise(parser, page, .Font, name.toString(), ref programOutcome)
                    continue
                }

                parser.fontCache[fontId] = shared
            }

            shared.name = name.toString()
            page.fonts.add(#move shared)
            continue
        }

        var fontOutcome: Swag.Error
        var font:        #decltype(expect decodeFontResource(parser, fontId, name.toString(), decode))
        catch { font = try decodeFontResource(parser, fontId, name.toString(), decode) } into fontOutcome
        if not fontOutcome.isEmpty()
        {
            try omitOrRaise(parser, page, .Font, name.toString(), ref fontOutcome)
            continue
        }

        page.hasVerticalFonts    = page.hasVerticalFonts or font.usesVerticalText()
        parser.fontCache[fontId] = font
        page.fonts.add(#move font)
    }
}

// Returns a page box array as a normalized rectangle in PDF coordinates.
private func boxRectangle(parser: *PdfParser, boxId: u32)->Math.Rectangle
{
    let values = parser.nodes[boxId].values
    let x0     = nodeNumber(parser, values[0])
    let y0     = nodeNumber(parser, values[1])
    let x1     = nodeNumber(parser, values[2])
    let y1     = nodeNumber(parser, values[3])
    return Math.Rectangle{Math.min(x0, x1), Math.min(y0, y1), Math.abs(x1 - x0), Math.abs(y1 - y0)}
}

// Returns the region of a page a reader displays, and the rotation it is displayed through.
//
// The MediaBox bounds the medium; the CropBox, when present, is the region a reader displays.
// The page is their intersection, so the margins an author trimmed away stay trimmed here the
// same way the file shows everywhere else. A malformed crop is ignored rather than costing the
// page.
internal func pageBox(parser: *PdfParser, pageId, inheritedMediaBox, inheritedCropBox: u32, rotate: s64)->PageRegion fail
    where ends parser
{
    let mediaId = parser.dict(pageId, "MediaBox")
    let media   = mediaId != InvalidNode ? mediaId : inheritedMediaBox
    if media == InvalidNode or
       parser.nodes[media].kind != .Array or
       parser.nodes[media].values.count < 4
    {
        fail InvalidFormatError{"PDF page has no valid MediaBox"}
    }

    var result: #returntype
    result.mediaBox = boxRectangle(parser, media)
    result.box      = result.mediaBox

    let cropId = parser.dict(pageId, "CropBox")
    let crop   = cropId != InvalidNode ? cropId : inheritedCropBox
    if crop != InvalidNode and
       parser.nodes[crop].kind == .Array and
       parser.nodes[crop].values.count >= 4
    {
        var cropped = boxRectangle(parser, crop)
        if cropped.width > 0 and
           cropped.height > 0 and
           Math.isFinite(cropped.right()) and
           Math.isFinite(cropped.bottom())
        {
            result.cropBox    = cropped
            result.hasCropBox = true
        }

        cropped.intersect(result.box)
        if cropped.width > 0 and
           cropped.height > 0 and
           Math.isFinite(cropped.width) and
           Math.isFinite(cropped.height)
        {
            result.box = cropped
        }
    }

    if result.box.width <= 0 or
       result.box.height <= 0 or
       not Math.isFinite(result.box.width) or
       not Math.isFinite(result.box.height)
    {
        fail InvalidFormatError{"PDF page has invalid dimensions"}
    }

    result.rotate = ((rotate % 360) + 360) % 360
    if result.rotate != 0 and result.rotate != 90 and result.rotate != 180 and result.rotate != 270
    {
        fail UnsupportedFormatError{"PDF page rotation is not a multiple of 90 degrees"}
    }

    return result
}

// Paints an explicitly authored solid RGB link border when no appearance supplies it.
private func appendLinkBorder(parser: *PdfParser, page: *Page, annotation: u32, rect: Math.Rectangle, pageCtm: Transform2)
{
    if parser.name(parser.dict(annotation, "Subtype")) != "Link" or parser.dictRaw(annotation, "BS") != InvalidNode
    {
        return
    }

    let border = parser.dict(annotation, "Border")
    let color  = parser.dict(annotation, "C")
    if border == InvalidNode or
       parser.nodes[border].kind != .Array or
       parser.nodes[border].values.count != 3 or
       color == InvalidNode or
       parser.nodes[color].kind != .Array or
       parser.nodes[color].values.count != 3
    {
        return
    }

    let style   = parser.nodes[border].values
    let radiusX = parser.number(style[0], Swag.F64.NaN)
    let radiusY = parser.number(style[1], Swag.F64.NaN)
    let width   = cast(f32, parser.number(style[2], Swag.F64.NaN))
    if radiusX != 0 or
       radiusY != 0 or
       not Math.isFinite(width) or
       width <= 0 or
       width >= Math.min(rect.width, rect.height)
    {
        return
    }

    let rgb = parser.nodes[color].values
    let r   = cast(f32, parser.number(rgb[0], Swag.F64.NaN))
    let g   = cast(f32, parser.number(rgb[1], Swag.F64.NaN))
    let b   = cast(f32, parser.number(rgb[2], Swag.F64.NaN))
    if not Math.isFinite(r) or not Math.isFinite(g) or not Math.isFinite(b)
    {
        return
    }

    var state  = GraphicsState{ctm: pageCtm, strokeColor: Color.fromRgbF32(r, g, b), strokeWidth: width}
    var bounds = transformedBounds(ref state, page, rect.x, rect.y, rect.right(), rect.bottom())
    if not validLinkBounds(bounds)
    {
        return
    }

    // The stroke is centered on its path. Inset it so its outer edge stays at the Rect.
    bounds.inflate(-width * 0.5)
    var path: LinePathList
    let shape = path.newPath()
    shape.start(bounds.x, bounds.y)
    shape.lineTo(bounds.right(), bounds.y)
    shape.lineTo(bounds.right(), bounds.bottom())
    shape.lineTo(bounds.x, bounds.bottom())
    appendPathItem(parser, page, ref path, ref state, false, true, true, 0, .Complete)
}

// Paints a highlight annotation that carries no appearance: one quadrilateral of `/QuadPoints`
// per marked piece of text, filled with `/C` under the `/CA` opacity and multiplied with the page
// so that the text stays readable. Without a color the annotation is transparent.
private func appendHighlight(parser: *PdfParser, page: *Page, annotation: u32, pageCtm: Transform2)
{
    if parser.name(parser.dict(annotation, "Subtype")) != "Highlight"
    {
        return
    }

    let quads = parser.dict(annotation, "QuadPoints")
    let color = parser.dict(annotation, "C")
    if quads == InvalidNode or
       parser.nodes[quads].kind != .Array or
       color == InvalidNode or
       parser.nodes[color].kind != .Array
    {
        return
    }

    let components = parser.nodes[color].values
    if components.count != 1 and components.count != 3 and components.count != 4
    {
        return
    }

    var values: [4] f32
    for value, index in components where index < values.count
    {
        values[index] = cast(f32, parser.number(value, Swag.F64.NaN))
        if not Math.isFinite(values[index])
        {
            return
        }

        values[index] = Math.clamp(values[index], 0, 1)
    }

    var rgb: [3] f32 = [values[0], values[0], values[0]]
    if components.count == 3
    {
        rgb = [values[0], values[1], values[2]]
    }
    else if components.count == 4
    {
        for i in 3
        {
            rgb[i] = (1 - values[i]) * (1 - values[3])
        }
    }

    var opacity = cast(f32, parser.number(parser.dict(annotation, "CA"), 1.0))
    if not Math.isFinite(opacity)
    {
        opacity = 1
    }

    var state = GraphicsState{ctm: pageCtm, fillColor: Color.fromRgbF32(rgb[0], rgb[1], rgb[2]), fillAlpha: Math.clamp(opacity, 0, 1), blend: .Multiply}
    let points = parser.nodes[quads].values
    var path: LinePathList
    for quad in points.count / 8
    {
        var corners: [4] Vector2
        var valid = true
        for i in 4
        {
            let x = cast(f32, parser.number(points[quad * 8 + cast(u64, i) * 2], Swag.F64.NaN))
            let y = cast(f32, parser.number(points[quad * 8 + cast(u64, i) * 2 + 1], Swag.F64.NaN))
            if not Math.isFinite(x) or not Math.isFinite(y)
            {
                valid = false
                break
            }

            corners[i] = transformPoint(ref state, page, x, y)
        }

        if not valid
        {
            continue
        }

        // Writers list each quadrilateral as two rows, top then bottom, both left to right.
        let shape = path.newPath()
        shape.start(corners[0].x, corners[0].y)
        shape.lineTo(corners[1].x, corners[1].y)
        shape.lineTo(corners[3].x, corners[3].y)
        shape.lineTo(corners[2].x, corners[2].y)
        shape.close()
    }

    appendPathItem(parser, page, ref path, ref state, true, false, false, 0, .Complete)
}

// Appends normal annotation appearances, supported link borders and highlights without an
// appearance after the page content.
// The appearance Form's transformed BBox is fitted to the annotation's Rect before the
// page crop and rotation are applied.
private func appendAnnotationAppearances(parser: *PdfParser, page: *Page, pageId, resourcesId: u32, pageCtm: Transform2, decode: PageDecode) fail
{
    if decode != .Complete
    {
        return
    }

    let annotations = parser.dict(pageId, "Annots")
    if annotations == InvalidNode or parser.nodes[annotations].kind != .Array
    {
        return
    }

    for annotation in parser.nodes[annotations].values
    {
        if parser.hasOptionalContent and not parser.isOptionalContentVisible(parser.dict(annotation, "OC"))
        {
            continue
        }

        let flags = parser.integer(parser.dict(annotation, "F"))
        if flags >= 0 and (cast(u64, flags) & 35) != 0
        {
            continue
        }

        let rectId = parser.dict(annotation, "Rect")
        if rectId == InvalidNode or
           parser.nodes[rectId].kind != .Array or
           parser.nodes[rectId].values.count != 4
        {
            continue
        }

        let rectValues = parser.nodes[rectId].values

        var rectEdges: [4] f32
        var validRect = true
        for value, index in rectValues where index < rectEdges.count
        {
            rectEdges[index] = cast(f32, parser.number(value, Swag.F64.NaN))
            if not Math.isFinite(rectEdges[index])
            {
                validRect = false
                break
            }
        }

        if not validRect
        {
            continue
        }

        let rect = Math.Rectangle{Math.min(rectEdges[0], rectEdges[2]), Math.min(rectEdges[1], rectEdges[3]),
                                  Math.abs(rectEdges[2] - rectEdges[0]), Math.abs(rectEdges[3] - rectEdges[1])}
        if rect.width <= 0 or
           rect.height <= 0 or
           not Math.isFinite(rect.right()) or
           not Math.isFinite(rect.bottom())
        {
            continue
        }

        let appearanceDict = parser.dictRaw(annotation, "AP")
        if appearanceDict == InvalidNode
        {
            appendLinkBorder(parser, page, annotation, rect, pageCtm)
            appendHighlight(parser, page, annotation, pageCtm)
            continue
        }

        let appearanceNormal = parser.dict(appearanceDict, "N")
        var appearance       = appearanceNormal
        if appearanceNormal != InvalidNode and parser.name(parser.dict(appearanceNormal, "Subtype")) != "Form"
        {
            let appearanceState = parser.name(parser.dict(annotation, "AS"))
            if appearanceState.count
            {
                appearance = parser.dict(appearanceNormal, appearanceState)
            }
        }

        if appearance == InvalidNode or
           parser.nodes[appearance].kind != .Dictionary or
           parser.name(parser.dict(appearance, "Subtype")) != "Form" or
           parser.dict(appearance, "Length") == InvalidNode
        {
            // Other appearance types are not handled here.
            continue
        }

        let boxId = parser.dict(appearance, "BBox")
        if boxId == InvalidNode or
           parser.nodes[boxId].kind != .Array or
           parser.nodes[boxId].values.count != 4
        {
            continue
        }

        var boxEdges: [4] f32
        var validBox = true
        for value, index in parser.nodes[boxId].values where index < boxEdges.count
        {
            boxEdges[index] = cast(f32, parser.number(value, Swag.F64.NaN))
            if not Math.isFinite(boxEdges[index])
            {
                validBox = false
                break
            }
        }

        if not validBox or boxEdges[2] <= boxEdges[0] or boxEdges[3] <= boxEdges[1]
        {
            continue
        }

        var matrix   = Transform2.Identity
        let matrixId = parser.dict(appearance, "Matrix")
        if matrixId != InvalidNode
        {
            if parser.nodes[matrixId].kind != .Array or parser.nodes[matrixId].values.count != 6
            {
                continue
            }

            var m: [6] f32
            var validMatrix = true
            for value, index in parser.nodes[matrixId].values where index < m.count
            {
                m[index] = cast(f32, parser.number(value, Swag.F64.NaN))
                if not Math.isFinite(m[index])
                {
                    validMatrix = false
                    break
                }
            }

            if not validMatrix
            {
                continue
            }

            matrix = {m[0], m[1], m[2], m[3], m[4], m[5]}
        }

        let p0   = matrix.transformPoint({boxEdges[0], boxEdges[1]})
        let p1   = matrix.transformPoint({boxEdges[0], boxEdges[3]})
        let p2   = matrix.transformPoint({boxEdges[2], boxEdges[1]})
        let p3   = matrix.transformPoint({boxEdges[2], boxEdges[3]})
        let minX = Math.min(Math.min(p0.x, p1.x), Math.min(p2.x, p3.x))
        let maxX = Math.max(Math.max(p0.x, p1.x), Math.max(p2.x, p3.x))
        let minY = Math.min(Math.min(p0.y, p1.y), Math.min(p2.y, p3.y))
        let maxY = Math.max(Math.max(p0.y, p1.y), Math.max(p2.y, p3.y))
        if not Math.isFinite(minX) or
           not Math.isFinite(maxX) or
           not Math.isFinite(minY) or
           not Math.isFinite(maxY) or
           maxX <= minX or
           maxY <= minY
        {
            continue
        }

        let scaleX = rect.width / (maxX - minX)
        let scaleY = rect.height / (maxY - minY)
        if not Math.isFinite(scaleX) or not Math.isFinite(scaleY) or scaleX <= 0 or scaleY <= 0
        {
            continue
        }

        var fit = Transform2{scaleX, 0, 0, scaleY, rect.x - minX * scaleX, rect.y - minY * scaleY}
        fit.multiply(pageCtm)
        if not Math.isFinite(fit.m11) or
           not Math.isFinite(fit.m12) or
           not Math.isFinite(fit.m21) or
           not Math.isFinite(fit.m22) or
           not Math.isFinite(fit.tx) or
           not Math.isFinite(fit.ty)
        {
            continue
        }

        var appearanceState: GraphicsState
        appearanceState.ctm = fit
        var outcome: Swag.Error
        catch { try appendForm(parser, page, resourcesId, ref appearanceState, appearance, 0, decode) } into outcome
        if not outcome.isEmpty()
        {
            var annotationState: GraphicsState
            annotationState.ctm = pageCtm
            let bounds = transformedBounds(ref annotationState, page, rect.x, rect.y, rect.right(), rect.bottom())
            try omitOrRaise(parser, page, .Annotation, "", ref outcome, bounds)
        }
    }
}

internal func decodePage(parser: *PdfParser, source: PageSource, decode: PageDecode, sources: [..] const PageSource = [], destinations: maybe *DestinationResolver = null)->Page fail
{
    try checkDecodeCancellation()
    parser.readOptionalContent()
    let pageId           = source.objectId
    let resolved         = try pageBox(parser, pageId, source.mediaBoxId, source.cropBoxId, source.displayRotate())
    let x0               = resolved.box.x
    let y0               = resolved.box.y
    let mediaWidth       = resolved.box.width
    let mediaHeight      = resolved.box.height
    let normalizedRotate = resolved.rotate

    var result: #returntype = normalizedRotate == 90 or normalizedRotate == 270 ? Page.create(mediaHeight, mediaWidth) : Page.create(mediaWidth, mediaHeight)

    let ownResources = parser.dict(pageId, "Resources")
    let resources    = ownResources != InvalidNode ? ownResources : source.resourcesId
    if resources != InvalidNode
    {
        try decodeFonts(parser, ref result, resources, decode)
    }

    parser.type3StencilIndex.clear()
    parser.type3Stencils.clear()
    parser.type3StencilBytes   = 0
    parser.type3PlacedBytes    = 0
    parser.type3Bytes          = 0
    parser.maskedShadingPixels = 0
    parser.maskedShadingCount  = 0
    parser.isolatedGroupPixels = 0
    parser.isolatedGroupCount  = 0
    parser.isolatedGroupMarks  = 0
    var pageState: GraphicsState
    pageState.ctm = Transform2.createTranslation(-x0, -y0)
    switch normalizedRotate
    {
    case 90:  pageState.ctm.multiply(Transform2{0, -1, 1, 0, 0, mediaWidth})
    case 180: pageState.ctm.multiply(Transform2{-1, 0, 0, -1, mediaWidth, mediaHeight})
    case 270: pageState.ctm.multiply(Transform2{0, 1, -1, 0, mediaHeight, 0})
    default:  break
    }

    let pageCtm = pageState.ctm

    let contents = parser.dict(pageId, "Contents")
    if contents != InvalidNode
    {
        var owned: Array!{u8}
        var contentOutcome: Swag.Error
        catch
        {
            let contentBytes = try readPageContent(parser, ref result, contents, ref owned)

            // Marks painted before the failing operator stay on the page.
            try checkDecodeCancellation()
            try parseContent(parser, ref result, resources, contentBytes, decode, ref pageState)
        } into contentOutcome
        try omitOrRaise(parser, ref result, .Content, "", ref contentOutcome)
    }

    var annotationOutcome: Swag.Error
    catch { try appendAnnotationAppearances(parser, ref result, pageId, resources, pageCtm, decode) } into annotationOutcome
    try omitOrRaise(parser, ref result, .Annotation, "", ref annotationOutcome)

    if destinations
    {
        result.setLinks(decodePageLinks(parser, pageId, resolved, sources, destinations))
    }

    try checkDecodeCancellation()
    return result
}

// Adds the pages below one node of the page tree. A node is entered once, so a damaged tree cannot loop.
private func collectPages(parser: *PdfParser, pages: *Array!{PageSource}, entered: *HashTable!{u32, bool}, nodeId, inheritedResources, inheritedMediaBox, inheritedCropBox: u32, inheritedRotate: s64, depth: u32) fail
{
    try checkDecodeCancellation()
    if depth >= 64
    {
        fail UnsupportedFormatError{"PDF page tree nesting exceeds the supported depth"}
    }

    let id = parser.resolve(nodeId)
    if id == InvalidNode
    {
        return
    }

    let rotateId   = parser.dict(id, "Rotate")
    let nextRotate = rotateId != InvalidNode ? parser.integer(rotateId) : inheritedRotate
    let kids       = parser.dict(id, "Kids")

    // A leaf that lost its type is a page by what it holds.
    let isPage = parser.name(parser.dict(id, "Type")) == "Page" or
                 (kids == InvalidNode and parser.dict(id, "Contents") != InvalidNode)
    if isPage
    {
        // The size and content readers resolve a leaf's own fields when they need them.
        pages.add(PageSource{objectId: id, resourcesId: inheritedResources, mediaBoxId: inheritedMediaBox, cropBoxId: inheritedCropBox, rotate: nextRotate})
        return
    }

    if kids == InvalidNode or parser.nodes[kids].kind != .Array or entered.contains(id)
    {
        return
    }

    entered[id] = true
    let resources     = parser.dict(id, "Resources")
    let mediaBox      = parser.dict(id, "MediaBox")
    let cropBox       = parser.dict(id, "CropBox")
    let nextResources = resources != InvalidNode ? resources : inheritedResources
    let nextMediaBox  = mediaBox != InvalidNode ? mediaBox : inheritedMediaBox
    let nextCropBox   = cropBox != InvalidNode ? cropBox : inheritedCropBox

    for child in parser.nodes[kids].values
    {
        try collectPages(parser, pages, entered, child, nextResources, nextMediaBox, nextCropBox, nextRotate, depth + 1)
    }
}

private func metadataString(parser: *PdfParser, dictId: u32, key: string)->String
{
    let id = parser.dict(dictId, key)
    if id == InvalidNode or parser.nodes[id].kind != .String
    {
        return {}
    }

    let raw    = parser.nodes[id].text.toSlice()
    let owner  = parser.nodes[id].hasObjectNumber ? id : dictId
    let method = parser.stringEncryption.toString()

    // Object-stream strings were decrypted as part of their container and have no object key.
    if not parser.isEncrypted or not parser.nodes[owner].hasObjectNumber or method == "Identity"
    {
        return decodeMetadataText(raw)
    }

    if method != "V2" and method != "AESV2" and method != "AESV3"
    {
        return {}
    }

    let plain = catch parser.decryptObjectBytes(owner, raw, method) { return {} }
    return decodeMetadataText(plain.toSlice())
}

internal func decodeMetadataText(raw: [..] const u8)->String
{
    if raw.count >= 2 and raw[0] == 0xFE and raw[1] == 0xFF
    {
        return Text.decode(raw[2 until], .Utf16Be)
    }

    return Text.decode(raw, .Windows1252)
}

// Returns the catalog a trailer named, once the whole chain has been read.
private func resolvedCatalog(parser: *PdfParser, rootRaw: u32)->u32
{
    let catalog = parser.resolve(rootRaw)
    if parser.name(parser.dict(catalog, "Type")) != "Catalog" and parser.dict(catalog, "Pages") == InvalidNode
    {
        return InvalidNode
    }

    return catalog
}

// Returns the information dictionary a trailer named.
private func resolvedInfo(parser: *PdfParser, infoRaw: u32)->u32
{
    let info = parser.resolve(infoRaw)
    if info == InvalidNode or parser.nodes[info].kind != .Dictionary
    {
        return InvalidNode
    }

    return info
}

// Finds the pages of a document, from its page tree or, when that tree is lost, among the objects of the file.
private func findPages(parser: *PdfParser, pages: *Array!{PageSource}, catalog: u32) fail
{
    var entered: HashTable!{u32, bool}
    try collectPages(parser, pages, ref entered, parser.dict(catalog, "Pages"), InvalidNode, InvalidNode, InvalidNode, 0, 0)
    if pages.count
    {
        return
    }

    parser.ensureScanned(cancellable: true)
    try checkDecodeCancellation()
    entered.clear()
    try collectPages(parser, pages, ref entered, parser.dict(catalog, "Pages"), InvalidNode, InvalidNode, InvalidNode, 0, 0)
    if pages.count
    {
        return
    }

    var found: Array!{struct { number: u32, offset: u64 }}
    for number, offset in parser.objectOffsets
    {
        found.add({number, offset})
    }

    Slice.sort(found.toSlice(), func(left, right) => left.offset == right.offset ? left.number <=> right.number : left.offset <=> right.offset)
    for object in found
    {
        let id = parser.objectNode(object.number, 0)
        if parser.name(parser.dict(id, "Type")) == "Page"
        {
            try collectPages(parser, pages, ref entered, id, InvalidNode, InvalidNode, InvalidNode, 0, 0)
        }
    }
}

// Looks for the dictionary of the security handler in a file whose trailers are all lost.
private func findSecurityHandler(parser: *PdfParser)
{
    if parser.trailerRoot != InvalidNode or parser.trailerEncrypt != InvalidNode
    {
        return
    }

    for _, nodeId in parser.objects
    {
        if parser.nodes[nodeId].kind == .Dictionary and
           parser.name(parser.dictRaw(nodeId, "Filter")) == "Standard" and
           parser.dictRaw(nodeId, "R") != InvalidNode
        {
            parser.isEncrypted    = true
            parser.trailerEncrypt = nodeId
            return
        }
    }
}

internal func indexDocument(parser: *PdfParser, metadata: *Metadata, pages: *Array!{PageSource}, password: [..] const u8 = [], authenticated: maybe *const ReaderAuthentication = null) fail
    where ends pages
    where ends parser
{
    try checkDecodeCancellation()
    try parser.locateHeader()

    // The file's own cross-reference chain says where every object is, so opening costs the
    // chain and the page tree rather than the whole file. A chain that is missing or damaged
    // falls back to the scan, which is the only thing that can read such a file at all.
    let hasIndex = parser.readXrefChain()
    try checkDecodeCancellation()
    if not hasIndex
    {
        try parser.scanObjects(cancellable: true)
        findSecurityHandler(parser)
    }

    try parser.initializeEncryption(password, authenticated)
    if parser.hasScanned
    {
        parser.expandObjectStreams()
    }

    // The trailer names the catalog and the metadata; searching for them is the fallback for a
    // file whose trailer is missing or damaged.
    var catalog = resolvedCatalog(parser, parser.trailerRoot)
    var info    = resolvedInfo(parser, parser.trailerInfo)

    // An absent Info entry is valid and must not turn a lazy open into a repair scan.
    // A scan already needed for a damaged index still searches for unnamed dictionaries.
    if parser.hasScanned or
       catalog == InvalidNode or
       (parser.trailerInfo != InvalidNode and info == InvalidNode)
    {
        // The search needs every object, which is exactly what the scan produces.
        parser.ensureScanned(cancellable: true)
        try checkDecodeCancellation()
        if catalog == InvalidNode
        {
            catalog = resolvedCatalog(parser, parser.trailerRoot)
        }

        if info == InvalidNode
        {
            info = resolvedInfo(parser, parser.trailerInfo)
        }

        var scanned: Array!{u32}
        for _, nodeId in parser.objects
        {
            scanned.add(nodeId)
        }

        for nodeId in scanned
        {
            try checkDecodeCancellation()
            let id = parser.resolve(nodeId)
            if id == InvalidNode or parser.nodes[id].kind != .Dictionary
            {
                continue
            }

            if catalog == InvalidNode and parser.name(parser.dict(id, "Type")) == "Catalog"
            {
                catalog = id
            }

            if info == InvalidNode and
               (parser.dict(id, "Producer") != InvalidNode or
                parser.dict(id, "Creator") != InvalidNode or
                parser.dict(id, "Title") != InvalidNode)
            {
                info = id
            }
        }
    }

    parser.catalogId = catalog

    if info != InvalidNode
    {
        metadata.title            = #move metadataString(parser, info, "Title")
        metadata.author           = #move metadataString(parser, info, "Author")
        metadata.subject          = #move metadataString(parser, info, "Subject")
        metadata.keywords         = #move metadataString(parser, info, "Keywords")
        metadata.creator          = #move metadataString(parser, info, "Creator")
        metadata.producer         = #move metadataString(parser, info, "Producer")
        metadata.creationDate     = #move metadataString(parser, info, "CreationDate")
        metadata.modificationDate = #move metadataString(parser, info, "ModDate")
    }

    try findPages(parser, pages, catalog)
    if not pages.count
    {
        if catalog == InvalidNode
        {
            fail InvalidFormatError{"PDF catalog is missing"}
        }

        fail InvalidFormatError{"PDF document has no pages"}
    }
}

func decodeDocument(bytes, password: [..] const u8)->Document fail
{
    var parser = PdfParser{bytes: bytes, retainEncodedStreams: true}
    var sources: Array!{PageSource}
    var result:  #returntype = Document.create()
    try indexDocument(ref parser, ref result.metadata, ref sources, password: password)
    result.uriBase = #move readUriBase(ref parser)
    catch { result.xmpPacket = #move try readXmpPacket(ref parser) }
    var destinations: DestinationResolver
    let pageSources = sources.toSlice()
    result.outline = #move readOutline(ref parser, pageSources, ref destinations, retainUntitled: true)
    let labels = readPageLabelRanges(ref parser)
    var labelCursor: u64
    for source, index in pageSources
    {
        var page = #move try decodePage(ref parser, source, .Complete, pageSources, ref destinations)
        if not labels.isEmpty()
        {
            page.label = #move readPageLabel(labels.toSlice(), index, ref labelCursor)
        }

        result.addPage(#move page)
    }

    return result
}
