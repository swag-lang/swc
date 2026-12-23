#global internal
#global namespace Viewers.Package.Metafile

using Core

private const EnhancedSignature = 0x464D4520_u32
private const StockObject       = 0x80000000_u32

// What the header of a 32-bit metafile says of the picture.
private struct Header
{
    frame:   Box     // The area that the picture shows, in device pixels.
    metersX: f64     // Device pixels in a meter.
    metersY: f64
    bytes:   u64
    present: bool
}

private func readHeader(bytes: [..] const u8)->Header
{
    var result: #returntype
    var reader = RecordReader{bytes}
    if reader.readU32() != 1
    {
        return result
    }

    result.bytes = reader.readU32()
    let bounds = reader.readBox()
    let frame  = reader.readBox()
    if reader.readU32() != EnhancedSignature
    {
        return result
    }

    reader.skip(28)
    let device      = reader.readPoint(true)
    let millimeters = reader.readPoint(true)
    if reader.short or result.bytes < 88
    {
        return result
    }

    result.metersX = device.x > 0 and millimeters.x > 0 ? device.x / millimeters.x * 1000 : 3780.0
    result.metersY = device.y > 0 and millimeters.y > 0 ? device.y / millimeters.y * 1000 : 3780.0

    // The frame is in hundredths of a millimeter. A picture without one shows the bounds of its drawing.
    if frame.width() > 0 and frame.height() > 0
    {
        let x = result.metersX / 100_000
        let y = result.metersY / 100_000
        result.frame   = {frame.left * x, frame.top * y, frame.right * x, frame.bottom * y}
        result.present = true
    }
    else if bounds.width() > 0 and bounds.height() > 0
    {
        result.frame   = bounds
        result.present = true
    }

    return result
}

func isEmf(bytes: [..] const u8)->bool
{
    var reader = RecordReader{bytes, 40}
    return reader.readU32() == EnhancedSignature
}

// The natural size of a 32-bit metafile, in 96 dpi pixels, or zero when the file does not hold one.
func emfSize(bytes: [..] const u8)->Spot
{
    let header = readHeader(bytes)
    return header.present ? {header.frame.width() / header.metersX * 96 / 0.0254, header.frame.height() / header.metersY * 96 / 0.0254} : Spot{}
}

// Plays the records of a 32-bit metafile over the whole surface of `device`.
func playEmf(device: *Device, bytes: [..] const u8)
{
    let header = readHeader(bytes)
    if not header.present
    {
        device.leaveOut()
        return
    }

    with device
    {
        .unitsPerMeterX = header.metersX
        .unitsPerMeterY = header.metersY
        .toSurface      = Matrix{m11: .surface.width / header.frame.width(), m22: .surface.height / header.frame.height()}
        .toSurface.dx   = -header.frame.left * .toSurface.m11
        .toSurface.dy   = -header.frame.top * .toSurface.m22
        .updateTransform()
    }

    var file    = RecordReader{bytes, header.bytes}
    var records = 0_u64
    while file.remaining() >= 8
    {
        let start = file.at
        let kind  = file.readU32()
        let size  = cast(u64, file.readU32())
        if kind == 14
        {
            return
        }

        records += 1
        if size < 8 or
           size > bytes.count - start or
           device.surface.isExhausted() or
           ((records & 255) == 0 and Swag.isCancelled())
        {
            break
        }

        var record = RecordReader{bytes[start until start + size], 8}
        playEmfRecord(device, kind, ref record)
        if record.short
        {
            device.leaveOut()
        }

        file.at = start + size
    }

    // Only the end record finishes a whole picture.
    device.leaveOut()
}

private func readPoints(record: *RecordReader, count: u64, wide: bool)->Array!{Spot}
{
    var result: #returntype
    for Math.min(count, record.remaining() / (wide ? 8 : 4))
    {
        result.add(record.readPoint(wide))
    }

    if result.count < count
    {
        record.short = true
    }

    return result
}

private func readMatrix(record: *RecordReader)->Matrix
{
    var result: #returntype
    result.m11 = record.readReal()
    result.m12 = record.readReal()
    result.m21 = record.readReal()
    result.m22 = record.readReal()
    result.dx  = record.readReal()
    result.dy  = record.readReal()
    return result
}

private func playEmfRecord(device: *Device, kind: u32, record: *RecordReader)
{
    let state = ref device.state
    switch kind
    {
    // Mapping.
    case 9:
        let extent = record.readPoint(true)
        if extent.x != 0 and extent.y != 0
        {
            state.windowExtent = extent
            device.updateTransform()
        }

    case 10:
        state.windowOrigin = record.readPoint(true)
        device.updateTransform()

    case 11:
        let extent = record.readPoint(true)
        if extent.x != 0 and extent.y != 0
        {
            state.viewportExtent = extent
            device.updateTransform()
        }

    case 12:
        state.viewportOrigin = record.readPoint(true)
        device.updateTransform()

    case 17:
        const Modes: [?] MapMode = [.Text, .LowMetric, .HighMetric, .LowEnglish, .HighEnglish, .Twips, .Isotropic, .Anisotropic]
        let mode = record.readU32()
        if mode >= 1 and mode <= Modes.count
        {
            state.mapMode = Modes[mode - 1]
            device.updateTransform()
        }

    case 31, 32:
        let extent = kind == 31 ? ref state.viewportExtent : ref state.windowExtent
        let ratioX = record.readPoint(true)
        let ratioY = record.readPoint(true)
        if ratioX.x != 0 and ratioX.y != 0 and ratioY.x != 0 and ratioY.y != 0
        {
            extent.x *= ratioX.x / ratioX.y
            extent.y *= ratioY.x / ratioY.y
            device.updateTransform()
        }

    case 35:
        state.world = readMatrix(record)
        device.updateTransform()

    case 36:
        let change = readMatrix(record)
        switch record.readU32()
        {
        case 1: state.world = {}
        case 2: state.world = change.followedBy(state.world)
        case 3: state.world = state.world.followedBy(change)
        case 4: state.world = change
        }

        device.updateTransform()

    // State.
    case 18:
        state.opaque = record.readU32() != 1

    case 19:
        state.evenOdd = record.readU32() != 2

    case 20:
        state.operation = record.readU32()

    case 22:
        state.textAlign = record.readU32()

    case 24:
        state.textColor = device.colorOf(record.readU32())

    case 25:
        state.paperColor = device.colorOf(record.readU32())

    case 27:
        device.moveTo(record.readPoint(true))

    case 33:
        device.save()

    case 34:
        device.restore(record.readS32())

    case 57:
        state.clockwise = record.readU32() == 2

    case 58:
        state.miterLimit = Math.max(cast(f64, record.readU32()), 1)

    // Objects.
    case 37:
        selectEmfObject(device, record.readU32())

    case 40:
        device.deleteObject(record.readU32())

    case 38:
        let index = record.readU32()
        let style = record.readU32()
        let width = record.readPoint(true).x
        device.setObject(index, MetaObject{kind: .Pen, pen: plainPen(style, width, device.colorOf(record.readU32()))})

    case 39:
        let index = record.readU32()
        let style = record.readU32()
        let color = device.colorOf(record.readU32())
        device.setObject(index, MetaObject{kind: .Brush, brush: plainBrush(style, color, record.readU32())})

    case 49:
        let index = record.readU32()
        record.skip(2)
        device.setObject(index, MetaObject{kind: .Palette, palette: readPalette(record, record.readU16())})

    case 48:
        device.select(record.readU32())

    case 82:
        readEmfFont(device, record)

    case 93, 94:
        readTileBrush(device, record)

    case 95:
        readExtendedPen(device, record)

    // Clipping.
    case 26:
        device.leaveOut()

    case 29:
        device.clipBox(record.readBox(), .Diff)

    case 30:
        device.clipBox(record.readBox(), .And)

    case 67:
        let mode = clipMode(record.readU32())
        if mode != .None
        {
            device.clipOutline(ref device.path, state.evenOdd, mode)
        }

        device.path.clear()

    case 75:
        let bytes = cast(u64, record.readU32())
        let mode  = clipMode(record.readU32())
        if not bytes
        {
            device.resetClip()
        }
        else if mode != .None
        {
            let region = readRegion(device, record, device.toSurface)
            device.clipOutline(ref region, false, mode)
        }

    // Paths.
    case 59:
        device.path.clear()
        device.inPath     = true
        device.figureOpen = false

    case 60:
        device.inPath = false

    case 61:
        device.path.close()
        device.figureOpen = false

    case 62:
        device.fillOutline(ref device.path, state.evenOdd)
        device.path.clear()

    case 63:
        device.fillOutline(ref device.path, state.evenOdd)
        device.strokeOutline(ref device.path)
        device.path.clear()

    case 64:
        device.strokeOutline(ref device.path)
        device.path.clear()

    case 65:
        break

    case 66:
        device.leaveOut()

    case 68:
        device.path.clear()
        device.inPath = false

    // Lines and shapes.
    case 2, 85, 3, 86, 4, 87, 5, 88, 6, 89:
        playPoints(device, kind, record)

    case 7, 90, 8, 91:
        playPointLists(device, kind, record)

    case 56, 92:
        playMixedPoints(device, kind == 56, record)

    case 15:
        let at = record.readPoint(true)
        device.drawPixel(at, device.colorOf(record.readU32()))

    case 41:
        let center = record.readPoint(true)
        let radius = cast(f64, record.readU32())
        let start  = record.readReal()
        device.drawAngleArc(center, radius, start, record.readReal())

    case 42:
        device.drawArc(record.readBox(), {}, {}, .Whole)

    case 43:
        device.drawBox(record.readBox())

    case 44:
        let box    = record.readBox()
        let corner = record.readPoint(true)
        device.drawRoundBox(box, corner.x, corner.y)

    case 45, 46, 47, 55:
        let box  = record.readBox()
        let from = record.readPoint(true)
        let last = record.readPoint(true)
        device.drawArc(box, from, last, kind == 45 ? .Arc : kind == 46 ? .Chord : kind == 47 ? .Pie : .ArcTo)

    case 54:
        device.lineTo([record.readPoint(true)])

    case 71, 74:
        record.skip(16)
        let bytes = record.readU32()
        discard bytes
        let brush = state.brush
        if kind == 71
        {
            selectEmfObject(device, record.readU32())
        }

        let region = readRegion(device, record, device.transform)
        device.fillOutline(ref region, false)
        state.brush = brush

    case 118:
        playGradient(device, record)

    // Text.
    case 83, 84:
        playEmfText(device, kind == 84, record)

    case 108:
        playSmallText(device, record)

    // Bitmaps.
    case 76, 77, 80, 81, 114, 116:
        playEmfTransfer(device, kind, record)

    // Records that change nothing here: hints for the device, color management, palette changes, and comments, which
    // hold printer data or another form of the same picture.
    case 13, 16, 21, 23, 28, 50, 51, 52, 70, 98, 99, 100, 101, 104,
         105, 106, 109, 110, 111, 112, 113, 115, 119, 120, 121, 122:
        break

    default:
        device.leaveOut()
    }
}

private func clipMode(value: u32)->ClipMode
{
    const Modes: [?] ClipMode = [.None, .And, .Or, .Xor, .Diff, .Copy]
    return value < Modes.count ? Modes[value] : .None
}

private func selectEmfObject(device: *Device, index: u32)
{
    if not (index & StockObject)
    {
        device.select(index)
        return
    }

    let state = ref device.state
    switch index & 0xFF
    {
    case 0:              state.brush = Brush{color: 0xFFFFFF}
    case 1:              state.brush = Brush{color: 0xC0C0C0}
    case 2:              state.brush = Brush{color: 0x808080}
    case 3:              state.brush = Brush{color: 0x404040}
    case 4:              state.brush = Brush{}
    case 5, 18:          state.brush = Brush{hidden: (index & 0xFF) == 5, color: 0xFFFFFF}
    case 6:              state.pen = Pen{color: 0xFFFFFF, fixedWidth: true}
    case 7, 19:          state.pen = Pen{fixedWidth: true}
    case 8:              state.pen = Pen{hidden: true}
    case 10, 11, 16:     state.font = TextFont{face: "Courier New", height: -12, fixedPitch: true}
    case 12, 13, 14, 17: state.font = TextFont{face: "System", height: -12}
    }
}

private func readUnits(bytes: [..] const u8)->Array!{u16}
{
    var result: #returntype
    for index in bytes.count / 2
    {
        result.add(Math.make16(bytes[index * 2 + 1], bytes[index * 2]))
    }

    return result
}

private func readEmfFont(device: *Device, record: *RecordReader)
{
    let index = record.readU32()
    var font: TextFont
    font.height     = cast(f64, record.readS32())
    font.width      = cast(f64, record.readS32())
    font.escapement = cast(f64, record.readS32())
    record.skip(4)
    font.bold      = record.readS32() >= 600
    font.italic    = record.readU8() != 0
    font.underline = record.readU8() != 0
    font.struck    = record.readU8() != 0
    font.charset   = record.readU8()
    record.skip(3)
    font.fixedPitch = (record.readU8() & 3) == 1
    for 32
    {
        let unit = record.readU16()
        if not unit
        {
            // The rest of the name is not used, and a short record may leave it out.
            record.short = false
            break
        }

        font.face.append(cast(rune, unit))
    }

    device.setObject(index, MetaObject{kind: .Font, font: font})
}

private func readTileBrush(device: *Device, record: *RecordReader)
{
    let index      = record.readU32()
    let usage      = record.readU32()
    let headerAt   = record.readU32()
    let headerSize = record.readU32()
    let pixelsAt   = record.readU32()
    let pixelsSize = record.readU32()
    let pixels     = record.slice(pixelsAt, pixelsSize)
    var tile       = pixels.count ? Dib.read(record.slice(headerAt, headerSize), pixels, usage == 1, device.palette.toSlice()) : Dib{}
    device.setObject(index, MetaObject{kind: .Brush, brush: device.tileBrush(#move tile)})
}

private func readExtendedPen(device: *Device, record: *RecordReader)
{
    let index = record.readU32()
    record.skip(16)
    let style = record.readU32()
    let width = cast(f64, record.readU32())
    let kind  = record.readU32()
    let color = device.colorOf(record.readU32())
    record.skip(4)
    let entries   = record.readU32()
    let geometric = (style & 0xF0000) == 0x10000

    var pen = Pen{hidden: (style & 15) == 5 or kind == 1, color: color, width: width, fixedWidth: not geometric}
    pen.cap  = (style & 0xF00) == 0x100 ? .Square : (style & 0xF00) == 0x200 ? .Flat : LineCap.Round
    pen.join = (style & 0xF000) == 0x1000 ? .Bevel : (style & 0xF000) == 0x2000 ? .Miter : LineJoin.Round
    switch style & 15
    {
    case 7:

        // The marks of an own style are lengths, and those of a thick pen are kept here as multiples of its width.
        for Math.min(entries, 16)
        {
            pen.dashes.add(cast(f64, record.readU32()) / (geometric ? Math.max(width, 1) : 1.0))
        }

    case 8:
        pen.dashes = [1.0_f64, 1]

    default:
        for dash in dashPattern(style & 15)
        {
            // A thick line takes marks as long as three widths, and gaps as long as one.
            pen.dashes.add(geometric and dash > 3 ? (dash == 6 ? 1.0 : 3.0) : geometric ? 1.0 : dash)
        }
    }

    if kind > 1
    {
        // A pattern along a line is drawn in its plain color.
        device.leaveOut()
    }

    device.setObject(index, MetaObject{kind: .Pen, pen: pen})
}

// The rectangles of a region, as contours of the surface.
private func readRegion(device: *Device, record: *RecordReader, transform: Matrix)->Outline
{
    var result: #returntype
    let start = record.at
    let size  = cast(u64, record.readU32())
    record.skip(4)
    let count = cast(u64, record.readU32())
    record.at = start
    record.skip(size)
    for Math.min(count, record.remaining() / 16)
    {
        result.start()
        for corner in record.readBox().corners()
        {
            result.add(transform.apply(deref corner))
        }

        result.close()
    }

    if result.contours.count < count
    {
        device.leaveOut()
    }

    return result
}

private func playPoints(device: *Device, kind: u32, record: *RecordReader)
{
    record.skip(16)
    let count  = cast(u64, record.readU32())
    let points = readPoints(record, count, kind <= 6)
    if points.isEmpty()
    {
        return
    }

    switch kind
    {
    case 3, 86:
        device.drawPolygon(points.toSlice())

    case 4, 87:
        device.drawLine(points.toSlice())

    case 5, 88:
        device.curveTo(points.toSlice())

    case 6, 89:
        device.lineTo(points.toSlice())

    default:
        var shape: Outline
        shape.start()
        shape.add(points[0])
        for index in (points.count - 1) / 3
        {
            shape.addCurve(points[index * 3 + 1], points[index * 3 + 2], points[index * 3 + 3])
        }

        device.draw(ref shape, false)
    }
}

private func playPointLists(device: *Device, kind: u32, record: *RecordReader)
{
    record.skip(16)
    let lists = cast(u64, record.readU32())
    record.skip(4)
    var sizes: Array!{u32}
    for Math.min(lists, record.remaining() / 4)
    {
        sizes.add(record.readU32())
    }

    let closed = kind == 8 or kind == 91
    var shape: Outline
    for size in sizes
    {
        let points = readPoints(record, size, kind <= 8)
        if record.short
        {
            return
        }

        shape.start()
        shape.points.add(points.toSlice())
        if closed
        {
            shape.close()
        }
    }

    if shape.points.count
    {
        device.draw(ref shape, closed)
    }
}

// Points that each say whether they move, end a line or belong to a curve.
private func playMixedPoints(device: *Device, wide: bool, record: *RecordReader)
{
    record.skip(16)
    let count  = cast(u64, record.readU32())
    let points = readPoints(record, count, wide)
    let kinds  = record.slice(record.at, count)
    if points.count < count or kinds.count < count
    {
        record.short = true
        return
    }

    var shape: Outline
    shape.start()
    shape.add(device.state.position)
    var index = 0_u64
    while index < count
    {
        switch kinds[index] & 6
        {
        case 6:
            shape.start()
            shape.add(points[index])

        case 4 where index + 2 < count:
            shape.addCurve(points[index], points[index + 1], points[index + 2])
            index += 2

        default:
            shape.add(points[index])
        }

        if kinds[index] & 1
        {
            shape.close()
        }

        index += 1
    }

    if count
    {
        device.draw(ref shape, false)
        device.moveTo(points[count - 1])
    }
}

private func playEmfText(device: *Device, wide: bool, record: *RecordReader)
{
    record.skip(28)
    let reference = record.readPoint(true)
    let count     = cast(u64, record.readU32())
    let textAt    = record.readU32()
    let options   = record.readU32()
    let box       = record.readBox()
    let spacingAt = record.readU32()
    let bytes     = record.slice(textAt, count * (wide ? 2 : 1))
    if not bytes.count and count
    {
        record.short = true
        return
    }

    var advances: Array!{f64}
    let step    = options & TextFlag.TwoAxes ? 8_u64 : 4_u64
    var spacing = RecordReader{record.slice(spacingAt, count * step)}
    for spacing.bytes.count / step
    {
        advances.add(cast(f64, spacing.readS32()))
        spacing.skip(step - 4)
    }

    let run = wide ? TextRun.fromUnits(readUnits(bytes).toSlice(), advances.toSlice(), (options & TextFlag.Glyphs) != 0) :
              TextRun.fromBytes(bytes, advances.toSlice(), device.state.font.charset)
    drawEmfText(device, ref run, reference, box, options)
}

private func drawEmfText(device: *Device, run: *const TextRun, reference: Spot, box: Box, options: u32)
{
    if device.inPath
    {
        device.leaveOut()
        return
    }

    if run.glyphs
    {
        // Glyph numbers mean nothing in a font that stands in for the named one.
        device.leaveOut()
        return
    }

    device.drawText(run, reference, box, options)
}

private func playSmallText(device: *Device, record: *RecordReader)
{
    const WithoutBox  = 0x0100_u32
    const SingleBytes = 0x0200_u32

    let reference = record.readPoint(true)
    let count     = cast(u64, record.readU32())
    let options   = record.readU32()
    record.skip(12)
    let box   = options & WithoutBox ? Box{} : record.readBox()
    let wide  = not (options & SingleBytes)
    let bytes = record.slice(record.at, count * (wide ? 2 : 1))
    if not bytes.count and count
    {
        record.short = true
        return
    }

    let run = wide ? TextRun.fromUnits(readUnits(bytes).toSlice(), [], (options & TextFlag.Glyphs) != 0) :
              TextRun.fromBytes(bytes, [], device.state.font.charset)
    drawEmfText(device, ref run, reference, box, options)
}

private func playEmfTransfer(device: *Device, kind: u32, record: *RecordReader)
{
    record.skip(16)
    let corner     = record.readPoint(true)
    var size:   Spot
    var source: Spot
    var part:   Spot
    var operation  = 0_u32
    var headerAt, headerSize, pixelsAt, pixelsSize, usage: u32
    let fromBottom = kind == 80 or kind == 81
    if fromBottom
    {
        source     = record.readPoint(true)
        part       = record.readPoint(true)
        headerAt   = record.readU32()
        headerSize = record.readU32()
        pixelsAt   = record.readU32()
        pixelsSize = record.readU32()
        usage      = record.readU32()
        size       = part
        operation  = 0x00CC0020
        if kind == 81
        {
            operation = record.readU32()
            size      = record.readPoint(true)
        }
        else
        {
            record.skip(4)
            part.y = Math.min(part.y, cast(f64, record.readU32()))
            size.y = part.y
        }
    }
    else
    {
        size      = record.readPoint(true)
        operation = record.readU32()
        source    = record.readPoint(true)
        record.skip(28)
        usage      = record.readU32()
        headerAt   = record.readU32()
        headerSize = record.readU32()
        pixelsAt   = record.readU32()
        pixelsSize = record.readU32()
        part       = kind == 76 ? size : record.readPoint(true)
    }

    let box  = Box{corner.x, corner.y, corner.x + size.x, corner.y + size.y}
    let code = kind == 114 or kind == 116 ? Rop.SourceCopy : cast(u32, Math.byteAt(operation, 2))
    if not Rop.readsSource(code)
    {
        device.transferPattern(box, code)
        return
    }

    let pixels = record.slice(pixelsAt, pixelsSize)
    if not pixels.count
    {
        device.leaveOut()
        return
    }

    let bitmap = Dib.read(record.slice(headerAt, headerSize), pixels, usage == 1, device.palette.toSlice())
    var paint  = device.brushPaint(code)
    if kind == 114
    {
        paint.blended  = true
        paint.opacity  = Math.byteAt(operation, 2)
        paint.ownAlpha = (operation >> 24) & 1 != 0 and bitmap.bitsPerPixel == 32
    }
    else if kind == 116
    {
        paint.keyed = true
        paint.key   = device.colorOf(operation)
    }

    let top = fromBottom and not bitmap.topDown ? bitmap.height - source.y - part.y : source.y
    device.transferBox(ref bitmap, source.x, top, part.x, part.y, box, paint)
}

private struct GradientVertex
{
    at:       Spot
    channels: [3] f64
}

// Rectangles and triangles whose colors vary evenly between their corners.
private func playGradient(device: *Device, record: *RecordReader)
{
    record.skip(16)
    let vertexCount = cast(u64, record.readU32())
    let shapeCount  = cast(u64, record.readU32())
    let mode        = record.readU32()
    var vertices: Array!{GradientVertex}
    for Math.min(vertexCount, record.remaining() / 16)
    {
        var vertex: GradientVertex
        vertex.at = device.transform.apply(record.readPoint(true))
        for ref channel in vertex.channels
        {
            deref channel = cast(f64, record.readU16()) / 257
        }

        record.skip(2)
        vertices.add(vertex)
    }

    if mode > 2 or vertices.count < vertexCount
    {
        record.short = true
        return
    }

    let corners = mode == 2 ? 3_u64 : 2_u64
    for Math.min(shapeCount, record.remaining() / (corners * 4))
    {
        var chosen: [3] GradientVertex
        for index in corners
        {
            let number = cast(u64, record.readU32())
            if number >= vertices.count
            {
                record.short = true
                return
            }

            chosen[index] = vertices[number]
        }

        var outline: Outline
        if mode == 2
        {
            outline.addClosed([chosen[0].at, chosen[1].at, chosen[2].at])
        }
        else
        {
            let from = chosen[0].at
            let last = chosen[1].at
            outline.addClosed(Box{from.x, from.y, last.x, last.y}.corners())

            // A third corner with a color of one end makes the colors vary along one direction.
            chosen[2]    = chosen[0]
            chosen[2].at = mode == 0 ? {from.x, last.y} : {last.x, from.y}
        }

        let ramp = rampThrough(chosen)
        device.surface.fill(ref outline, false, Paint{ramp: ref ramp}, device.state.clip)
    }
}

// The ramp that takes the color of three points at their places.
private func rampThrough(points: [3] GradientVertex)->Ramp
{
    var result: #returntype
    let across = Spot{points[1].at.x - points[0].at.x, points[1].at.y - points[0].at.y}
    let down   = Spot{points[2].at.x - points[0].at.x, points[2].at.y - points[0].at.y}
    let area   = across.x * down.y - across.y * down.x
    for index in 3
    {
        let base = points[0].channels[index]
        result.base[index] = base
        if Math.abs(area) > 0.001
        {
            let first = points[1].channels[index] - base
            let last  = points[2].channels[index] - base
            result.alongX[index] = (first * down.y - last * across.y) / area
            result.alongY[index] = (last * across.x - first * down.x) / area
            result.base[index]   = base - result.alongX[index] * points[0].at.x - result.alongY[index] * points[0].at.y
        }
    }

    return result
}
