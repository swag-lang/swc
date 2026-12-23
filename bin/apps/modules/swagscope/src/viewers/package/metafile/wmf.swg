#global internal
#global namespace Viewers.Package.Metafile

using Core

const PlaceableKey = 0x9AC6CDD7_u32

// The size and the mapping that a 16-bit metafile states before it draws.
private struct Frame
{
    window:       Box     // The logical area that fills the picture.
    viewport:     Box
    perInch:      f64
    records:      u64     // Where the first record starts.
    present:      bool
    viewportSeen: bool
}

private func readFrame(bytes: [..] const u8)->Frame
{
    var result: #returntype
    var reader = RecordReader{bytes}
    if reader.readU32() == PlaceableKey
    {
        reader.skip(2)
        let from = reader.readPoint(false)
        let last = reader.readPoint(false)
        result.window  = {from.x, from.y, last.x, last.y}
        result.perInch = reader.readU16()
        result.records = 22
        result.present = from.x != last.x and from.y != last.y
    }

    reader.at = result.records + 2
    let headerWords = reader.readU16()
    if headerWords != 9 or reader.short
    {
        return {}
    }

    // The first window decides what the picture shows, whatever its other coordinates are.
    result.records += 18
    var first: [4] Spot
    var seen:  [4] bool
    reader.at = result.records
    while reader.remaining() >= 6
    {
        let start    = reader.at
        let words    = cast(u64, reader.readU32())
        let function = reader.readU16()
        if words < 3 or function == 0
        {
            break
        }

        let y = cast(f64, reader.readS16())
        let x = cast(f64, reader.readS16())
        if function >= 0x020B and function <= 0x020E and not seen[function - 0x020B]
        {
            seen[function - 0x020B]  = true
            first[function - 0x020B] = {x, y}
        }

        reader.at = start
        reader.skip(words * 2)
    }

    let from = first[0]
    let size = first[1]
    if size.x != 0 and size.y != 0
    {
        result.window  = {from.x, from.y, from.x + size.x, from.y + size.y}
        result.present = true
    }

    let corner = first[2]
    let extent = first[3]
    if extent.x != 0 and extent.y != 0
    {
        result.viewport     = {corner.x, corner.y, corner.x + extent.x, corner.y + extent.y}
        result.viewportSeen = true
    }
    else
    {
        result.viewport = {corner.x, corner.y, corner.x + Math.abs(result.window.width()), corner.y + Math.abs(result.window.height())}
    }

    return result
}

// The natural size of a 16-bit metafile, in 96 dpi pixels, or zero when the file does not hold one.
func wmfSize(bytes: [..] const u8)->Spot
{
    let frame = readFrame(bytes)
    if not frame.present
    {
        return {}
    }

    var placed = RecordReader{bytes}
    if frame.perInch > 0 and placed.readU32() == PlaceableKey
    {
        placed.skip(2)
        let from = placed.readPoint(false)
        let last = placed.readPoint(false)
        return {Math.abs(last.x - from.x) / frame.perInch * 96, Math.abs(last.y - from.y) / frame.perInch * 96}
    }

    // Without a size of its own, the picture takes the proportions of its window.
    let width  = Math.abs(frame.viewport.width())
    let height = Math.abs(frame.viewport.height())
    let scale  = 400 / Math.max(width, height)
    return {width * scale, height * scale}
}

// Plays the records of a 16-bit metafile over the whole surface of `device`.
func playWmf(device: *Device, bytes: [..] const u8)
{
    let frame = readFrame(bytes)
    if not frame.present
    {
        device.leaveOut()
        return
    }

    let left = Math.min(frame.viewport.left, frame.viewport.right)
    let top  = Math.min(frame.viewport.top, frame.viewport.bottom)
    with device
    {
        .fixedExtents = true
        .toSurface    = Matrix{m11: .surface.width / Math.abs(frame.viewport.width()), m22: .surface.height / Math.abs(frame.viewport.height())}
        .toSurface.dx = -left * .toSurface.m11
        .toSurface.dy = -top * .toSurface.m22

        .state.windowOrigin   = {frame.window.left, frame.window.top}
        .state.windowExtent   = {frame.window.width(), frame.window.height()}
        .state.viewportOrigin = {frame.viewport.left, frame.viewport.top}
        .state.viewportExtent = {frame.viewport.width(), frame.viewport.height()}
        .updateTransform()
    }

    var file    = RecordReader{bytes, frame.records}
    var records = 0_u64
    while file.remaining() >= 6
    {
        let start    = file.at
        let words    = cast(u64, file.readU32())
        let function = file.readU16()
        if function == 0
        {
            return
        }

        records += 1
        if words < 3 or
           words * 2 > bytes.count - start or
           device.surface.isExhausted() or
           ((records & 255) == 0 and Swag.isCancelled())
        {
            break
        }

        var record = RecordReader{bytes[start + 6 until start + words * 2]}
        playWmfRecord(device, function, ref record)
        if record.short
        {
            device.leaveOut()
        }

        file.at = start + words * 2
    }

    // Only the end record finishes a whole picture.
    device.leaveOut()
}

// Points and sizes are saved with the vertical part first.
private func readReversed(record: *RecordReader)->Spot
{
    let y = cast(f64, record.readS16())
    let x = cast(f64, record.readS16())
    return {x, y}
}

private func readReversedBox(record: *RecordReader)->Box
{
    let last = readReversed(record)
    let from = readReversed(record)
    return {from.x, from.y, last.x, last.y}
}

private func readPoints(record: *RecordReader, count: u64)->Array!{Spot}
{
    var result: #returntype
    for Math.min(count, record.remaining() / 4)
    {
        result.add(record.readPoint(false))
    }

    if result.count < count
    {
        record.short = true
    }

    return result
}

private func playWmfRecord(device: *Device, function: u16, record: *RecordReader)
{
    let state = ref device.state
    switch function
    {
    // State.
    case 0x001E:
        device.save()

    case 0x0127:
        device.restore(record.readS16())

    case 0x0102:
        state.opaque = record.readU16() != 1

    case 0x0104:
        state.operation = record.readU16()

    case 0x0106:
        state.evenOdd = record.readU16() != 2

    case 0x0108:
        state.extraSpacing = cast(f64, record.readS16())

    case 0x012E:
        state.textAlign = record.readU16()

    case 0x0201:
        state.paperColor = device.colorOf(record.readU32())

    case 0x0209:
        state.textColor = device.colorOf(record.readU32())

    case 0x020A:
        let count = cast(f64, record.readS16())
        let extra = cast(f64, record.readS16())
        state.breakSpacing = count > 0 ? extra / count : 0.0

    // Mapping. The map mode adds nothing: a picture is always fitted through its window.
    case 0x020B:
        state.windowOrigin = readReversed(record)
        device.updateTransform()

    case 0x020C:
        let extent = readReversed(record)
        if extent.x != 0 and extent.y != 0
        {
            state.windowExtent = extent
            device.updateTransform()
        }

    case 0x020D:
        state.viewportOrigin = readReversed(record)
        device.updateTransform()

    case 0x020E:
        let extent = readReversed(record)
        if extent.x != 0 and extent.y != 0
        {
            state.viewportExtent = extent
            device.updateTransform()
        }

    case 0x020F:
        let move = readReversed(record)
        state.windowOrigin.x += move.x
        state.windowOrigin.y += move.y
        device.updateTransform()

    case 0x0211:
        let move = readReversed(record)
        state.viewportOrigin.x += move.x
        state.viewportOrigin.y += move.y
        device.updateTransform()

    case 0x0410:
        scaleExtent(device, record, ref state.windowExtent)

    case 0x0412:
        scaleExtent(device, record, ref state.viewportExtent)

    // Objects.
    case 0x012D:
        device.select(record.readU16())

    case 0x01F0:
        device.deleteObject(record.readU16())

    case 0x02FA:
        device.addObject(readPen(device, record))

    case 0x02FB:
        device.addObject(readFont(record))

    case 0x02FC:
        let style = record.readU16()
        let color = device.colorOf(record.readU32())
        let hatch = record.readU16()
        device.addObject(MetaObject{kind: .Brush, brush: plainBrush(style, color, hatch)})

    case 0x00F7:
        record.skip(2)
        device.addObject(MetaObject{kind: .Palette, palette: readPalette(record, record.readU16())})

    case 0x0142:
        record.skip(2)
        let usage = record.readU16()
        var tile  = Dib.read(record.slice(record.at, record.remaining()), [], usage == 1, device.palette.toSlice())
        device.addObject(MetaObject{kind: .Brush, brush: device.tileBrush(#move tile)})

    case 0x01F9:
        device.leaveOut()
        device.addObject(MetaObject{kind: .Brush, brush: Brush{color: 0x808080}})

    case 0x06FF:
        device.leaveOut()
        device.addObject(MetaObject{kind: .Other})

    case 0x0234:
        device.select(record.readU16())

    // Clipping.
    case 0x0415:
        device.clipBox(readReversedBox(record), .Diff)

    case 0x0416:
        device.clipBox(readReversedBox(record), .And)

    case 0x012C:

        // Number zero, or a freed one, stands for no region.
        let index = record.readU16()
        if index < device.objects.count and device.objects[index].kind == .Other
        {
            device.leaveOut()
        }
        else
        {
            device.resetClip()
        }

    // Lines and shapes.
    case 0x0214:
        device.moveTo(readReversed(record))

    case 0x0213:
        device.lineTo([readReversed(record)])

    case 0x0324:
        device.drawPolygon(readPoints(record, record.readU16()).toSlice())

    case 0x0325:
        device.drawLine(readPoints(record, record.readU16()).toSlice())

    case 0x0538:
        playPolyPolygon(device, record)

    case 0x041B:
        device.drawBox(readReversedBox(record))

    case 0x0418:
        device.drawArc(readReversedBox(record), {}, {}, .Whole)

    case 0x061C:
        let corner = readReversed(record)
        device.drawRoundBox(readReversedBox(record), corner.x, corner.y)

    case 0x0817, 0x081A, 0x0830:
        let last = readReversed(record)
        let from = readReversed(record)
        device.drawArc(readReversedBox(record), from, last, function == 0x0817 ? .Arc : function == 0x081A ? .Pie : .Chord)

    case 0x041F:
        let color = device.colorOf(record.readU32())
        device.drawPixel(readReversed(record), color)

    // Text.
    case 0x0521:
        let count = cast(u64, record.readU16())
        let bytes = record.slice(record.at, count)
        record.skip(count + (count & 1))
        let run = TextRun.fromBytes(bytes, [], state.font.charset)
        device.drawText(ref run, readReversed(record), {}, 0)

    case 0x0A32:
        playExtendedText(device, record)

    // Bitmaps.
    case 0x061D:
        let code = Math.byteAt(record.readU32(), 2)
        let size = readReversed(record)
        let from = readReversed(record)
        device.transferPattern({from.x, from.y, from.x + size.x, from.y + size.y}, code)

    case 0x0940, 0x0B41, 0x0F43:
        playTransfer(device, function, record)

    case 0x0D33:
        let usage = record.readU16()
        let count = cast(f64, record.readU16())
        record.skip(2)
        let source = readReversed(record)
        let size   = readReversed(record)
        let from   = readReversed(record)
        let bitmap = Dib.read(record.slice(record.at, record.remaining()), [], usage == 1, device.palette.toSlice())
        let part   = Math.min(size.y, count)
        let target = Box{from.x, from.y, from.x + size.x, from.y + part}
        device.transferBox(ref bitmap, source.x, bitmap.height - source.y - part, size.x, part, target, Paint{code: Rop.SourceCopy})

    // Records that change nothing here: hints for the device, palette changes, printer escapes and the start of a region.
    case 0x0035, 0x0037, 0x0103, 0x0105, 0x0107, 0x0139, 0x0149, 0x0231, 0x0436, 0x0626:
        break

    default:
        device.leaveOut()
    }
}

private func scaleExtent(device: *Device, record: *RecordReader, extent: *Spot)
{
    let belowY = cast(f64, record.readS16())
    let aboveY = cast(f64, record.readS16())
    let belowX = cast(f64, record.readS16())
    let aboveX = cast(f64, record.readS16())
    if belowX != 0 and belowY != 0 and aboveX != 0 and aboveY != 0
    {
        extent.x *= aboveX / belowX
        extent.y *= aboveY / belowY
        device.updateTransform()
    }
}

// The marks and gaps of a pen style, in device pixels.
func dashPattern(style: u32)->Array!{f64}
{
    var result: #returntype
    switch style
    {
    case 1: result = [18, 6]
    case 2: result = [3, 3]
    case 3: result = [9, 6, 3, 6]
    case 4: result = [9, 3, 3, 3, 3, 3]
    }

    return result
}

// The brush of a style without a bitmap: solid, hidden or hatched.
func plainBrush(style, color, hatch: u32)->Brush
{
    switch style
    {
    case 1:  return Brush{hidden: true}
    case 2:  return Brush{color: color, hatch: hatch < 6 ? cast(s32, hatch) : -1}
    default: return Brush{color: color}
    }
}

// A pen of the classic kind, whose dashes need a line one pixel wide.
func plainPen(style: u32, width: f64, color: u32)->Pen
{
    var result = Pen{hidden: (style & 15) == 5, color: color, width: Math.abs(width)}
    if result.width <= 1
    {
        result.dashes = dashPattern(style & 15)
    }

    return result
}

// The colors of a palette, each followed by a byte of flags.
func readPalette(record: *RecordReader, count: u32)->Array!{u32}
{
    var result: #returntype
    for Math.min(cast(u64, count), record.remaining() / 4)
    {
        let red   = record.readU8()
        let green = record.readU8()
        let blue  = record.readU8()
        record.skip(1)
        result.add(Math.make32(0, red, green, blue))
    }

    return result
}

private func readPen(device: *Device, record: *RecordReader)->MetaObject
{
    let style = record.readU16()
    let width = cast(f64, record.readS16())
    record.skip(2)
    return MetaObject{kind: .Pen, pen: plainPen(style, width, device.colorOf(record.readU32()))}
}

private func readFont(record: *RecordReader)->MetaObject
{
    var font: TextFont
    font.height     = cast(f64, record.readS16())
    font.width      = cast(f64, record.readS16())
    font.escapement = cast(f64, record.readS16())
    record.skip(2)
    font.bold      = record.readS16() >= 600
    font.italic    = record.readU8() != 0
    font.underline = record.readU8() != 0
    font.struck    = record.readU8() != 0
    font.charset   = record.readU8()
    record.skip(3)
    font.fixedPitch = (record.readU8() & 3) == 1
    while record.remaining() and font.face.count < 128
    {
        let value = record.readU8()
        if not value
        {
            break
        }

        font.face.append(Text.windows1252Rune(value))
    }

    return MetaObject{kind: .Font, font: font}
}

private func playPolyPolygon(device: *Device, record: *RecordReader)
{
    let count = record.readU16()
    var sizes: Array!{u16}
    for Math.min(cast(u64, count), record.remaining() / 2)
    {
        sizes.add(record.readU16())
    }

    var shape: Outline
    for size in sizes
    {
        shape.addClosed(readPoints(record, size).toSlice())
        if record.short
        {
            return
        }
    }

    device.draw(ref shape)
}

private func playExtendedText(device: *Device, record: *RecordReader)
{
    let at      = readReversed(record)
    let count   = cast(u64, record.readU16())
    let options = cast(u32, record.readU16())
    var box: Box
    if options & (TextFlag.OpaqueBox | TextFlag.ClippedBox)
    {
        let from = record.readPoint(false)
        let last = record.readPoint(false)
        box = {from.x, from.y, last.x, last.y}
    }

    let bytes = record.slice(record.at, count)
    record.skip(count + (count & 1))
    var advances: Array!{f64}
    if count and record.remaining() / 2 >= count
    {
        for count
        {
            advances.add(cast(f64, record.readS16()))
        }
    }

    let run = TextRun.fromBytes(bytes, advances.toSlice(), device.state.font.charset)
    device.drawText(ref run, at, box, options)
}

// `DIBBitBlt`, `DIBStretchBlt` and `StretchDIB`, which differ by the order of their fields.
private func playTransfer(device: *Device, function: u16, record: *RecordReader)
{
    let words = record.bytes.count / 2 + 3
    let code  = Math.byteAt(record.readU32(), 2)

    // A record that is as short as its number says holds no bitmap.
    let bare  = words == cast(u64, function >> 8) + 3
    let usage = function == 0x0F43 ? record.readU16() : 0_u16
    var part:   Spot
    var source: Spot
    if function == 0x0940
    {
        source = readReversed(record)
        if bare
        {
            record.skip(2)
        }
    }
    else
    {
        part   = readReversed(record)
        source = readReversed(record)
    }

    let size = readReversed(record)
    let from = readReversed(record)
    let box  = Box{from.x, from.y, from.x + size.x, from.y + size.y}
    if bare or not Rop.readsSource(code)
    {
        device.transferPattern(box, code)
        return
    }

    if function == 0x0940
    {
        part = size
    }

    let bitmap = Dib.read(record.slice(record.at, record.remaining()), [], usage == 1, device.palette.toSlice())

    // `StretchDIB` counts the rows of the source from the bottom of the bitmap.
    let top = function == 0x0F43 and not bitmap.topDown ? bitmap.height - source.y - part.y : source.y
    device.transferBox(ref bitmap, source.x, top, part.x, part.y, box, device.brushPaint(code))
}
