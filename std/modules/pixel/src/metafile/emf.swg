#global internal
#global namespace Metafile
#global #[Swag.StrictSafety]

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

// Returns whether the records of a 32-bit metafile follow one another up to the end record.
func isWholeEmf(bytes: [..] const u8)->bool
{
    let header = readHeader(bytes)
    if not header.present
    {
        return false
    }

    var file = RecordReader{bytes, header.bytes}
    while file.remaining() >= 8
    {
        let start = file.at
        let kind  = file.readU32()
        let size  = cast(u64, file.readU32())
        if kind == 14
        {
            return true
        }

        if size < 8 or size > bytes.count - start
        {
            return false
        }

        file.at = start + size
    }

    return false
}

// The 16-bit metafile that a comment at the start of a 32-bit one carries, or nothing.
func windowsCopy(bytes: [..] const u8)->[..] const u8
{
    const CommentMark = 0x43494447
    const WindowsCopy = 0x80000001

    let header = readHeader(bytes)
    var file   = RecordReader{bytes, header.bytes}
    let start  = file.at
    let kind   = file.readU32()
    let size   = cast(u64, file.readU32())
    if not header.present or kind != 70 or size < 8 or size > bytes.count - start
    {
        return []
    }

    var record = RecordReader{bytes[start until start + size], 12}
    if record.readU32() != CommentMark or record.readU32() != WindowsCopy
    {
        return []
    }

    record.skip(12)
    let count = cast(u64, record.readU32())
    let copy  = record.slice(record.at, count)
    return not record.short and isMetafile(copy) and not isEmf(copy) ? copy : []
}

// The natural size of a 32-bit metafile, in 96 dpi pixels, or zero when the file does not hold one.
func emfSize(bytes: [..] const u8)->Spot
{
    let header = readHeader(bytes)
    return header.present ? {header.frame.width() / header.metersX * 96 / 0.0254, header.frame.height() / header.metersY * 96 / 0.0254} : Spot{}
}

// Plays the records of a 32-bit metafile over the whole canvas of `device`. With a `plus` player, its comments draw the picture, and
// the other records only draw where it asks for them.
func playEmf(device: *Device, bytes: [..] const u8, plus: maybe *PlusPlayer = null)
    where ends device.canvas
    where ends plus.objects
    where ends plus.pending
    where ends plus.saved
    where ends device.canvas
    where ends device.fallbacks
    where ends device.fonts
    where ends device.fallbacks
    where ends device.objects
    where ends device.fonts
    where ends device.palette
    where ends device.path.points
    where ends device.path.verbs
    where ends device.saved
    where ends device.state
    where waits
{
    let header = readHeader(bytes)
    if not header.present
    {
        device.leaveOut(.Damage)
        return
    }

    with device
    {
        .unitsPerMeterX = header.metersX
        .unitsPerMeterY = header.metersY
        .toCanvas       = Matrix.fromUnit(header.frame).inverse().followedBy(.placement)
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
            device.canvas.muted = false
            return
        }

        records += 1
        if size < 8 or
           size > bytes.count - start or
           device.canvas.isExhausted() or
           ((records & 255) == 0 and Swag.isCancelled())
        {
            break
        }

        var record = RecordReader{bytes[start until start + size], 8}
        if plus and kind == 70
        {
            plus.playComment(device, ref record)
        }
        else
        {
            device.canvas.muted = plus != null and not plus.sharesDevice
            playEmfRecord(device, kind, ref record)
        }

        if record.short
        {
            device.leaveOut(.Damage)
        }

        file.at = start + size
    }

    // Only the end record finishes a whole picture.
    device.canvas.muted = false
    device.leaveOut(.Damage)
}

private func readPoints(record: *RecordReader, count: u64, wide: bool)->Array!{Spot}
{
    var result: #returntype
    for _ in Math.min(count, record.remaining() / (wide ? 8 : 4))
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
        readTileBrush(device, record, kind == 93)

    case 95:
        readExtendedPen(device, record)

    // Clipping.
    case 26:
        device.offsetClip(record.readPoint(true))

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
            let region = readRegion(device, record, device.toCanvas)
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

        // The path becomes the border of the line that follows it, which only a clip or a fill could use.
        device.leaveOut(.Pen)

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

    case 71, 72, 73, 74:
        record.skip(20)
        let brush = state.brush
        if kind == 71 or kind == 72
        {
            selectEmfObject(device, record.readU32())
        }

        let border = kind == 72 ? record.readPoint(true) : Spot{}
        let region = readRegion(device, record, device.transform)
        switch kind
        {
        case 72: device.frameRegion(ref region, border)
        case 73: device.invertRegion(ref region)
        default: device.fillOutline(ref region, false)
        }

        state.brush = brush

    case 118:
        playGradient(device, record)

    // Text.
    case 83, 84:
        record.skip(28)
        playEmfText(device, kind == 84, record)

    case 96, 97:
        record.skip(28)
        for _ in record.readU32()
        {
            if record.short or device.canvas.isExhausted()
            {
                break
            }

            device.canvas.spend(64)
            playEmfText(device, kind == 97, record)
        }

    case 108:
        playSmallText(device, record)

    // Bitmaps.
    case 76, 77, 78, 79, 80, 81, 114, 116:
        playEmfTransfer(device, kind, record)

    // Records that change nothing here: hints for the device, color management, palette changes, and comments, which
    // hold printer data or another form of the same picture.
    case 13, 16, 21, 23, 28, 50, 51, 52, 70, 98, 99, 100, 101, 104,
         105, 106, 109, 110, 111, 112, 113, 115, 119, 120, 121, 122:
        break

    default:
        device.leaveOut(.Record)
    }
}

func clipMode(value: u32)->ClipMode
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
    for _ in 32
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

private func readTileBrush(device: *Device, record: *RecordReader, isStencil: bool)
{
    let index      = record.readU32()
    let usage      = record.readU32()
    let headerAt   = record.readU32()
    let headerSize = record.readU32()
    let pixelsAt   = record.readU32()
    let pixelsSize = record.readU32()
    let pixels     = record.slice(pixelsAt, pixelsSize)
    var tile       = pixels.count ? Dib.read(record.slice(headerAt, headerSize), pixels, usage == 1, device.palette.toSlice()) : Dib{}
    device.setObject(index, MetaObject{kind: .Brush, brush: device.tileBrush(ref tile, isStencil)})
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
        for _ in Math.min(entries, 16)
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
        device.leaveOut(.Pen)
    }

    device.setObject(index, MetaObject{kind: .Pen, pen: pen})
}

// The rectangles of a region, as contours of the canvas.
private func readRegion(device: *Device, record: *RecordReader, transform: Matrix)->Outline
{
    let start = record.at
    let size  = cast(u64, record.readU32())
    record.skip(4)
    let count = cast(u64, record.readU32())
    record.at = start
    record.skip(size)
    var boxes: Array!{Box}
    for _ in Math.min(count, Math.min(record.remaining() / 16, RegionBoxLimit))
    {
        boxes.add(record.readBox())
    }

    if boxes.count < count
    {
        device.leaveOut(.Damage)
    }

    return device.boxesOutline(boxes.toSlice(), transform)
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
        shape.move(points[0])
        for index in (points.count - 1) / 3
        {
            shape.curve(points[index * 3 + 1], points[index * 3 + 2], points[index * 3 + 3])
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
    for _ in Math.min(lists, record.remaining() / 4)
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

        shape.addOpen(points.toSlice())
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
    shape.move(device.state.position)
    var index = 0_u64
    while index < count
    {
        switch kinds[index] & 6
        {
        case 6:
            shape.move(points[index])

        case 4 where index + 2 < count:
            shape.curve(points[index], points[index + 1], points[index + 2])
            index += 2

        default:
            shape.line(points[index])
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
    for _ in spacing.bytes.count / step
    {
        advances.add(cast(f64, spacing.readS32()))
        spacing.skip(step - 4)
    }

    let run = wide ? TextRun.fromUnits(readUnits(bytes).toSlice(), advances.toSlice(), (options & TextFlag.Glyphs) != 0) :
              TextRun.fromBytes(device, bytes, advances.toSlice())
    device.drawText(ref run, reference, box, options)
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
              TextRun.fromBytes(device, bytes, [])
    device.drawText(ref run, reference, box, options)
}

// Reads the place of a bitmap in its record, then the bitmap.
private func readBitmap(device: *Device, record: *RecordReader)->Dib
{
    let usage      = record.readU32()
    let headerAt   = record.readU32()
    let headerSize = record.readU32()
    let pixelsAt   = record.readU32()
    let pixelsSize = record.readU32()
    let pixels     = record.slice(pixelsAt, pixelsSize)
    return pixels.count ? Dib.read(record.slice(headerAt, headerSize), pixels, usage == 1, device.palette.toSlice()) : Dib{}
}

private func playEmfTransfer(device: *Device, kind: u32, record: *RecordReader)
{
    record.skip(16)
    var corners: [3] Spot
    var size, source, part: Spot
    var mode:    Transfer
    var bitmap:  Dib
    var mask:    Dib
    if kind == 79
    {
        for ref corner in corners
        {
            deref corner = record.readPoint(true)
        }

        mode.code     = Rop.SourceCopy
        mode.backCode = Rop.Destination
    }
    else
    {
        corners[0] = record.readPoint(true)
    }

    switch kind
    {
    case 80, 81:
        source = record.readPoint(true)
        part   = record.readPoint(true)
        size   = part
        let headerAt   = record.readU32()
        let headerSize = record.readU32()
        let pixelsAt   = record.readU32()
        let pixelsSize = record.readU32()
        let usage      = record.readU32()
        let pixels     = record.slice(pixelsAt, pixelsSize)
        if pixels.count
        {
            bitmap = Dib.read(record.slice(headerAt, headerSize), pixels, usage == 1, device.palette.toSlice())
        }

        if kind == 81
        {
            mode.code = Math.byteAt(record.readU32(), 2)
            size      = record.readPoint(true)
        }
        else
        {
            record.skip(4)
            part.y = Math.min(part.y, cast(f64, record.readU32()))
            size.y = part.y
        }

        // These records count the rows of the source from the bottom of the bitmap.
        source.y = bitmap.topDown ? source.y : bitmap.height - source.y - part.y

    default:
        var operation = 0_u32
        if kind != 79
        {
            size      = record.readPoint(true)
            operation = record.readU32()
        }

        source = record.readPoint(true)
        part   = kind == 79 ? record.readPoint(true) : size
        record.skip(28)
        bitmap = readBitmap(device, record)
        switch kind
        {
        case 76, 77:
            mode.code = Math.byteAt(operation, 2)

        case 78:
            mode.code     = Math.byteAt(operation, 2)
            mode.backCode = Math.byteAt(operation, 3)

        case 114:
            mode.blended  = true
            mode.opacity  = Math.byteAt(operation, 2)
            mode.ownAlpha = (operation >> 24) & 1 != 0 and bitmap.bitsPerPixel == 32

        case 116:
            mode.keyed = true
            mode.key   = device.colorOf(operation)
        }

        if kind == 78 or kind == 79
        {
            mode.maskX = cast(s32, record.readS32())
            mode.maskY = cast(s32, record.readS32())
            mask       = readBitmap(device, record)
        }
        else if kind != 76
        {
            part = record.readPoint(true)
        }
    }

    if record.short
    {
        return
    }

    if kind != 79
    {
        corners[1] = {corners[0].x + size.x, corners[0].y}
        corners[2] = {corners[0].x, corners[0].y + size.y}
    }

    if mask.isValid() and mask.bitsPerPixel == 1
    {
        // The mask says where each of the two operations applies, one bit for each pixel of the source.
        mask.palette[0] = 0
        mask.palette[1] = 0xFFFFFF
        mode.masked     = true
        mode.maskX      -= cast(s32, Math.clamp(source.x, -1e6, 1e6))
        mode.maskY      -= cast(s32, Math.clamp(source.y, -1e6, 1e6))
        if not bitmap.isValid() and
           not Rop.readsSource(mode.code) and
           not Rop.readsSource(mode.backCode)
        {
            source     = {mode.maskX + source.x, mode.maskY + source.y}
            mode.maskX = 0
            mode.maskY = 0
            device.transfer(ref mask, ref mask, source.x, source.y, part.x, part.y, corners, ref mode)
            return
        }
    }
    else if not Rop.readsSource(mode.code) and not mode.blended and not mode.keyed
    {
        device.transferPattern({corners[0].x, corners[0].y, corners[1].x, corners[2].y}, mode.code)
        return
    }

    device.transfer(ref bitmap, ref mask, source.x, source.y, part.x, part.y, corners, ref mode)
}

private struct GradientVertex
{
    at:       Spot
    color:    u32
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
    for _ in Math.min(vertexCount, record.remaining() / 16)
    {
        var vertex: GradientVertex
        vertex.at = device.transform.apply(record.readPoint(true))
        for ref channel in vertex.channels
        {
            let value = record.readU16()
            deref channel = cast(f64, value) / 257
            vertex.color  = vertex.color << 8 | value >> 8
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
    for _ in Math.min(shapeCount, record.remaining() / (corners * 4))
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

        if mode == 2
        {
            drawTriangle(device, chosen)
            continue
        }

        let from = chosen[0].at
        let last = chosen[1].at
        var outline: Outline
        outline.addClosed(Box{from.x, from.y, last.x, last.y}.corners())
        let end    = mode == 0 ? Spot{last.x, from.y} : Spot{from.x, last.y}
        let server = device.canvas.linearGradient(from, end, [ColorStop{0, chosen[0].color, 255}, ColorStop{1, chosen[1].color, 255}], {}, .Pad)
        device.canvas.fill(ref outline, false, Paint{server: server}, ref device.state.clip)
    }
}

// Paints a triangle through a small picture of its colors, which vary evenly and so stay exact at any size.
private func drawTriangle(device: *Device, corners: [..] const GradientVertex)
{
    const Side = 64_s32

    var outline: Outline
    outline.addClosed([corners[0].at, corners[1].at, corners[2].at])
    let box    = outline.bounds()
    let across = Spot{corners[1].at.x - corners[0].at.x, corners[1].at.y - corners[0].at.y}
    let down   = Spot{corners[2].at.x - corners[0].at.x, corners[2].at.y - corners[0].at.y}
    let area   = across.x * down.y - across.y * down.x
    if Math.abs(area) < 0.001 or not device.canvas.takePixels(Side, Side)
    {
        return
    }

    let width  = Math.min(Side, 2 + cast(s32, box.width() / device.canvas.unit))
    let height = Math.min(Side, 2 + cast(s32, box.height() / device.canvas.unit))
    let stepX  = box.width() / width
    let stepY  = box.height() / height
    var image  = PixelGrid.create(width, height)
    for y in height
    {
        for x in width
        {
            let offX   = box.left + (x + 0.5) * stepX - corners[0].at.x
            let offY   = box.top + (y + 0.5) * stepY - corners[0].at.y
            let first  = (offX * down.y - offY * down.x) / area
            let second = (across.x * offY - across.y * offX) / area
            var color  = 255_u32
            for index in 3
            {
                let base  = corners[0].channels[index]
                let value = base + first * (corners[1].channels[index] - base) + second * (corners[2].channels[index] - base)
                color = color << 8 | cast(u32, Math.clamp(value + 0.5, 0.0, 255.0))
            }

            image.set(x, y, color)
        }
    }

    device.canvas.drawThrough(ref outline, false, ref image, Matrix{stepX, 0, 0, stepY, box.left, box.top}, ref device.state.clip)
}
