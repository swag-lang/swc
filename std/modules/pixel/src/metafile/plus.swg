#global internal
#global namespace Metafile

using Core

const CommentMark = 0x2B464D45_u32     // "EMF+".

private const ObjectCount    = 64_u64
private const SavedLimit     = 256
private const ObjectLimit    = 64 * 1024 * 1024_u64
private const EmbeddingLimit = 3

private const ObjectKinds: [?] PlusObjectKind = [.Empty, .Brush, .Pen, .Path, .Region, .Image, .Font, .Format, .ImageAttributes, .LineCap]

// What the comments of a 32-bit metafile say of the picture that they hold.
struct PlusContent
{
    present:  bool
    dual:     bool     // The other records hold the whole picture too.
    complete: bool     // The records reach their end, and all are known.
}

// The drawing state of GDI+.
struct PlusState
{
    world:     Matrix
    page:      Matrix      // From the page to the units of its container.
    unit:      f64 = 1     // Device pixels in a unit of the page.
    container: Matrix      // From device units to the canvas.
    clip:      Clip
    whole:     Clip     // What a reset clips to.
}

private struct SavedPlusState
{
    index: u32
    state: PlusState
}

// Plays the records that the comments of a 32-bit metafile hold.
struct PlusPlayer
{
    sharesDevice: bool = true     // The other records draw too.
    started:      bool
    dpiX:         f64  = 96
    dpiY:         f64  = 96
    state:        PlusState
    saved:        Array!{SavedPlusState}
    objects:      Array!{PlusObject}
    pending:      Array!{u8}     // An object that several records define.
    pendingKind:  u32
    pendingSize:  u64
    copiesSource: bool
}

// Visits the records in the data of a comment. Each has a type, some flags and its own data.
private struct PlusRecordReader
{
    bytes: [..] const u8
    at:    u64
    kind:  u32
    flags: u32
    data:  [..] const u8 = []
}

private impl PlusRecordReader
{
    // Moves to the next record. A damaged one ends the comment.
    mtd next()->bool
    {
        var reader = RecordReader{.bytes, .at}
        .kind = 0
        if reader.remaining() < 12
        {
            return false
        }

        let kind  = reader.readU16()
        let flags = reader.readU16()
        let size  = cast(u64, reader.readU32())
        let used  = cast(u64, reader.readU32())
        if size < 12 or size > .bytes.count - .at or used > size - 12
        {
            return false
        }

        .kind  = kind
        .flags = flags
        .data  = .bytes[.at + 12 until .at + 12 + used]
        .at    += size
        return true
    }
}

// Looks through a 32-bit metafile for a picture in its comments.
func inspectPlus(bytes: [..] const u8)->PlusContent
{
    const First = 0x4001
    const Last  = 0x403A

    var result: #returntype
    var file  = RecordReader{bytes}
    var ended = false
    var known = true
    while file.remaining() >= 8
    {
        let start = file.at
        let kind  = file.readU32()
        let size  = cast(u64, file.readU32())
        if size < 8 or size > bytes.count - start
        {
            break
        }

        file.at = start + size
        if kind == 14
        {
            break
        }

        if kind != 70 or size < 16
        {
            continue
        }

        var record = RecordReader{bytes[start until start + size], 8}
        let used   = Math.min(cast(u64, record.readU32()), record.remaining())
        if used < 4 or record.readU32() != CommentMark
        {
            continue
        }

        var records = PlusRecordReader{record.slice(record.at, used - 4)}
        while records.next()
        {
            if records.kind == First
            {
                result.present = true
                result.dual    = (records.flags & 1) != 0
            }

            ended = records.kind == 0x4002
            known = known and records.kind >= First and records.kind <= Last
            switch records.kind
            {
            case 0x4005, 0x4006, 0x4007, 0x4037, 0x4039, 0x403A: known = false
            }
        }

        known = known and records.at == records.bytes.count
    }

    result.complete = ended and known
    return result
}

impl PlusPlayer
{
    func create()->PlusPlayer
    {
        var result = PlusPlayer{}
        result.objects.resize(ObjectCount)
        return result
    }

    // From the coordinates of a record to the canvas.
    mtd const transform()->Matrix => .state.world.followedBy(.state.page).followedBy(.state.container)

    // Device pixels in a unit of measure.
    private mtd const unitSize(unit: u32)->f64
    {
        switch unit
        {
        case 3:  return .dpiX / 72
        case 4:  return .dpiX
        case 5:  return .dpiX / 300
        case 6:  return .dpiX / 25.4
        default: return 1
        }
    }

    // Plays the records of a comment that holds some.
    mtd playComment(device: *Device, record: *RecordReader)
        where ends .objects
        where ends .pending
        where ends .saved
        where ends device.canvas
        where ends device.fallbacks
        where ends device.fonts
        where .objects apart from record, device
        where .pending apart from record, device
        where .saved apart from record, device
        where device.canvas apart from record, me
        where device.fallbacks apart from record, me
        where device.fonts apart from record, me
        where waits
    {
        let used = Math.min(cast(u64, record.readU32()), record.remaining())
        if used < 4 or record.readU32() != CommentMark
        {
            record.short = false
            return
        }

        var records = PlusRecordReader{record.slice(record.at, used - 4)}
        while records.next()
        {
            let canvas = ref device.canvas
            if canvas.isExhausted()
            {
                return
            }

            canvas.muted = false
            canvas.spend(8)
            if records.kind == 0x4001
            {
                .start(device, records.data)
                continue
            }

            if not .started
            {
                continue
            }

            // Drawing through GDI ends at the next record.
            .sharesDevice = records.kind == 0x4004
            var data = RecordReader{records.data}
            .playRecord(device, records.kind, records.flags, ref data)
            if data.short
            {
                device.leaveOut(.Damage)
            }
        }
    }

    private mtd start(device: *Device, data: [..] const u8)
    {
        var reader = RecordReader{data, 8}
        let across = cast(f64, reader.readU32())
        let down   = cast(f64, reader.readU32())
        .dpiX            = across >= 1 and across < 100_000 ? across : 96.0
        .dpiY            = down >= 1 and down < 100_000 ? down : 96.0
        .started         = true
        .sharesDevice    = false
        .state           = {}
        .state.container = device.toCanvas
        .state.whole     = device.whole
        .state.clip      = device.whole
    }

    // An object of the wanted kind, or nothing.
    private mtd find(index: u32, kind: PlusObjectKind)->maybe *PlusObject
    {
        let place = cast(u64, index & 0xFF)
        if place >= ObjectCount or .objects[place].kind != kind
        {
            return null
        }

        return ref .objects[place]
    }

    // The brush of a fill record, whose number is a color when the first flag says so.
    private mtd brushOf(device: *Device, flags, value: u32, solid: *PlusBrush)->maybe *PlusBrush
        where result from solid or me
        where ends solid
    {
        if flags & 0x8000
        {
            deref solid = PlusBrush{color: value}
            return solid
        }

        let object = .find(value, .Brush)
        if not object
        {
            device.leaveOut(.Damage)
            return null
        }

        return ref object.brush
    }

    private mtd defineObject(device: *Device, flags: u32, data: *RecordReader)
    {
        const Continues = 0x8000

        let index = cast(u64, flags & 0xFF)
        let kind  = (flags >> 8) & 0x7F
        if index >= ObjectCount or kind < 1 or kind > 9
        {
            data.short = true
            return
        }

        let place = kind << 8 | cast(u32, index)
        if .pending.count and .pendingKind != place
        {
            .pending.clear()
            device.leaveOut(.Damage)
        }

        if flags & Continues
        {
            .pendingSize = data.readU32()
            .pendingKind = place
        }

        if .pending.count + data.remaining() > ObjectLimit
        {
            .pending.clear()
            device.leaveOut(.Limit)
            return
        }

        .pending.add(data.slice(data.at, data.remaining()))
        if flags & Continues and .pending.count < .pendingSize
        {
            return
        }

        device.canvas.spend(.pending.count / 16)
        var object = readPlusObject(ObjectKinds[Math.min(cast(u64, kind), ObjectKinds.count - 1)], #move .pending)
        .objects[index] = #move object
        .pending        = {}
        if .objects[index].kind == .Empty
        {
            data.short = true
        }
    }

    private mtd playRecord(device: *Device, kind, flags: u32, data: *RecordReader)
    {
        let state = ref .state
        switch kind
        {
        case 0x4008:
            .defineObject(device, flags, data)

        // Fills.
        case 0x4009:
            let color = data.readU32()
            var outline: Outline
            outline.addClosed(state.clip.box.corners())
            var brush = PlusBrush{color: color}
            .fill(device, ref outline, false, ref brush)

        case 0x400A, 0x400C, 0x400E, 0x4010, 0x4013, 0x4014, 0x4016:
            .playFill(device, kind, flags, data)

        // Lines.
        case 0x400B, 0x400D, 0x400F, 0x4011, 0x4012, 0x4015, 0x4017, 0x4018, 0x4019:
            .playStroke(device, kind, flags, data)

        case 0x401A, 0x401B:
            .playImage(device, kind == 0x401B, flags, data)

        case 0x401C:
            .playString(device, flags, data)

        case 0x4036:
            .playDriverString(device, flags, data)

        // State.
        case 0x4023:
            .copiesSource = (flags & 0xFF) == 1

        case 0x4025, 0x4028:
            .save(device, data.readU32())

        case 0x4027:
            let target = data.readPlusBox(false)
            let source = data.readPlusBox(false)
            .save(device, data.readU32())
            .openContainer(target, source, flags & 0xFF)

        case 0x4026, 0x4029:
            .restore(data.readU32())

        case 0x402A:
            state.world = data.readPlusMatrix()

        case 0x402B:
            state.world = {}

        case 0x402C:
            .change(data.readPlusMatrix(), flags)

        case 0x402D:
            let move = data.readRealPoint()
            .change(Matrix{dx: move.x, dy: move.y}, flags)

        case 0x402E:
            let size = data.readRealPoint()
            .change(Matrix{m11: size.x, m22: size.y}, flags)

        case 0x402F:
            let turn = data.readReal() * 0.017453292519943295
            .change(Matrix{Math.cos(turn), Math.sin(turn), -Math.sin(turn), Math.cos(turn), 0, 0}, flags)

        case 0x4030:
            let size = data.readReal()
            state.unit = .unitSize(flags & 0xFF) * (size > 0 and Math.isFinite(size) ? size : 1.0)
            state.page = Matrix{m11: state.unit, m22: state.unit * (flags & 0xFF > 2 ? .dpiY / .dpiX : 1.0)}

        // Clipping.
        case 0x4031:
            state.clip = state.whole

        case 0x4032:
            var shape:   Outline
            var outline: Outline
            shape.addClosed(data.readPlusBox(false).corners())
            outline.append(ref shape, .transform())
            .combineClip(device, device.canvas.regionOf(ref outline, false), flags >> 8)

        case 0x4033:
            let object = .find(flags, .Path)
            if not object
            {
                device.leaveOut(.Damage)
                return
            }

            var outline: Outline
            outline.append(ref object.path, .transform())
            .combineClip(device, device.canvas.regionOf(ref outline, true), flags >> 8)

        case 0x4034:
            .combineClip(device, .regionAt(device, flags), flags >> 8)

        case 0x4035:
            let move  = data.readRealPoint()
            let place = .transform()
            let from  = place.apply({})
            let last  = place.apply(move)
            state.clip = device.canvas.movedClip(ref state.clip, last.x - from.x, last.y - from.y)

        // An effect belongs to the next picture.
        case 0x4038:
            device.leaveOut(.Effect)

        // Records that change nothing here: comments, the end, access to GDI and the quality of the rendering.
        case 0x4002, 0x4003, 0x4004, 0x401D, 0x401E, 0x401F, 0x4020, 0x4021, 0x4022, 0x4024:
            break

        default:
            device.leaveOut(.Record)
        }

        if not .transform().isBounded()
        {
            device.leaveOut(.Damage)
            state.world = {}
        }
    }
}

// The state.
impl PlusPlayer
{
    private mtd change(matrix: Matrix, flags: u32)
    {
        .state.world = flags & 0x2000 ? .state.world.followedBy(matrix) : matrix.followedBy(.state.world)
    }

    private mtd save(device: *Device, index: u32)
    {
        if .saved.count >= SavedLimit
        {
            device.leaveOut(.Limit)
            return
        }

        .saved.add(SavedPlusState{index, .state})
    }

    // Goes back to a state by its number, and forgets those after it.
    private mtd restore(index: u32)
    {
        var at = .saved.count
        while at
        {
            at -= 1
            if .saved[at].index == index
            {
                .state = .saved[at].state
                .saved.resize(at)
                return
            }
        }
    }

    // A container shows the box `source` in the box `target`, both in units of its own.
    private mtd openContainer(target, source: Box, unit: u32)
    {
        let size   = .unitSize(unit)
        let across = source.width() * size
        let down   = source.height() * size
        if across and down
        {
            let place = Matrix{target.width() / across,
                               0,
                               0,
                               target.height() / down,
                               target.left - source.left * size * target.width() / across,
                               target.top - source.top * size * target.height() / down}
            .state.container = place.followedBy(.transform())
        }

        .state.world = {}
        .state.page  = {}
        .state.unit  = 1
        .state.whole = .state.clip
    }

    private mtd combineClip(device: *Device, region: Clip, mode: u32)
    {
        let canvas = ref device.canvas
        let state  = ref .state
        switch mode & 15
        {
        case 0:  state.clip = canvas.combine(state.whole, region, .And)
        case 1:  state.clip = canvas.combine(state.clip, region, .And)
        case 2:  state.clip = canvas.combine(state.clip, region, .Or)
        case 3:  state.clip = canvas.combine(state.clip, region, .Xor)
        case 4:  state.clip = canvas.combine(state.clip, region, .Diff)
        case 5:  state.clip = canvas.combine(region, state.clip, .Diff)
        default: device.leaveOut(.Damage)
        }
    }

    // The area of a region object under the current transform.
    private mtd regionAt(device: *Device, index: u32)->Clip
    {
        let object = .find(index, .Region)
        if not object
        {
            device.leaveOut(.Damage)
            return device.canvas.wholeClip()
        }

        var reader = RecordReader{object.bytes.toSlice(), 8}
        let result = .readRegion(device, ref reader, 0)
        if reader.short
        {
            device.leaveOut(.Damage)
        }

        return result
    }

    private mtd readRegion(device: *Device, reader: *RecordReader, depth: u32)->Clip
        where ends device.canvas
        where device.canvas apart from reader
    {
        const DepthLimit = 64

        let canvas = ref device.canvas
        let kind   = reader.readU32()
        if reader.short or depth > DepthLimit or canvas.isExhausted()
        {
            reader.short = true
            return canvas.wholeClip()
        }

        canvas.spend(16)
        switch kind
        {
        case 1, 2, 3, 4, 5:
            let first = .readRegion(device, reader, depth + 1)
            let last  = .readRegion(device, reader, depth + 1)
            switch kind
            {
            case 1:  return canvas.combine(first, last, .And)
            case 2:  return canvas.combine(first, last, .Or)
            case 3:  return canvas.combine(first, last, .Xor)
            case 4:  return canvas.combine(first, last, .Diff)
            default: return canvas.combine(last, first, .Diff)
            }

        case 0x10000000:
            var shape:   Outline
            var outline: Outline
            shape.addClosed(reader.readPlusBox(false).corners())
            outline.append(ref shape, .transform())
            return canvas.regionOf(ref outline, false)

        case 0x10000001:
            let size = cast(u64, reader.readU32())
            var part = RecordReader{reader.slice(reader.at, size)}
            reader.skip(size)
            let path = readPlusPath(ref part)
            var outline: Outline
            outline.append(ref path, .transform())
            reader.short = reader.short or part.short
            return canvas.regionOf(ref outline, true)

        case 0x10000002:
            return {}

        case 0x10000003:
            return canvas.wholeClip()
        }

        reader.short = true
        return canvas.wholeClip()
    }
}

// Shapes.
private struct PlusShape
{
    outline: Outline
    evenOdd: bool = true
}

// Adds a part of the ellipse in a box, clockwise from the positive x axis for positive angles in degrees.
private func addPlusArc(outline: *Outline, box: Box, start, sweep: f64, joined: bool)
{
    const Degree   = 0.017453292519943295_f64
    const FullTurn = 6.283185307179586_f64

    // The point of the ellipse that lies in a direction.
    func turned(angle, across, down: f64)->f64
    {
        let place = Math.atan2(across * Math.sin(angle), down * Math.cos(angle))
        return place + Math.round((angle - place) / FullTurn) * FullTurn
    }

    let across = Math.abs(box.width()) / 2
    let down   = Math.abs(box.height()) / 2
    let center = Spot{(box.left + box.right) / 2, (box.top + box.bottom) / 2}
    let from   = withinTurn(start) * Degree
    let size   = Math.clamp(sweep, -360.0, 360.0) * Degree
    let begin  = turned(from, across, down)
    let end    = Math.abs(size) >= FullTurn ? begin + size : turned(from + size, across, down)
    outline.addArc(center, across, down, begin, end - begin, joined)
}

// Adds a cardinal spline through some points, or its part of `count` pieces from `first` on.
private func addSpline(outline: *Outline, points: [..] const Spot, tension: f64, closed: bool, first, count: u64)
{
    func pick(points: [..] const Spot, index: s64, closed: bool)->Spot
    {
        let last = cast(s64, points.count)
        return points[cast(u64, closed ? (index + last) % last : Math.clamp(index, 0_s64, last - 1))]
    }

    outline.move(points[first])
    for index in first until first + count
    {
        let at     = cast(s64, index)
        let before = pick(points, at - 1, closed)
        let begin  = pick(points, at, closed)
        let end    = pick(points, at + 1, closed)
        let after  = pick(points, at + 2, closed)
        let pull   = tension / 3
        outline.curve({begin.x + (end.x - before.x) * pull, begin.y + (end.y - before.y) * pull},
                      {end.x - (after.x - begin.x) * pull, end.y - (after.y - begin.y) * pull},
                      end)
    }

    if closed
    {
        outline.close()
    }
}

private func pointForm(flags: u32)->PlusPointForm => flags & 0x0800 ? .Relative : flags & 0x4000 ? .Short : .Real

impl PlusPlayer
{
    private mtd readBoxes(flags: u32, data: *RecordReader, outline: *Outline)
    {
        let compact = (flags & 0x4000) != 0
        let count   = cast(u64, data.readU32())
        if count > data.remaining() / (compact ? 8 : 16)
        {
            data.short = true
            return
        }

        for _ in count
        {
            outline.addClosed(data.readPlusBox(compact).corners())
        }
    }

    private mtd playFill(device: *Device, kind, flags: u32, data: *RecordReader)
    {
        var solid: PlusBrush
        let compact = (flags & 0x4000) != 0
        let brush   = .brushOf(device, flags, data.readU32(), ref solid)
        if not brush
        {
            return
        }

        var shape: PlusShape
        switch kind
        {
        case 0x400A:
            shape.evenOdd = false
            .readBoxes(flags, data, ref shape.outline)

        case 0x400C:
            shape.outline.addClosed(data.readPlusPoints(data.readU32(), pointForm(flags)).toSlice())

        case 0x400E:
            addPlusArc(ref shape.outline, data.readPlusBox(compact), 0, 360, false)
            shape.outline.close()

        case 0x4010:
            let start = data.readReal()
            let sweep = data.readReal()
            .addPie(ref shape.outline, data.readPlusBox(compact), start, sweep)

        case 0x4013:
            let region = .regionAt(device, flags)
            let clip   = .state.clip
            .state.clip = device.canvas.combine(clip, region, .And)
            var outline: Outline
            outline.addClosed(region.box.corners())
            .fill(device, ref outline, false, brush)
            .state.clip = clip
            return

        case 0x4014:
            let object = .find(flags, .Path)
            if not object
            {
                device.leaveOut(.Damage)
                return
            }

            shape.outline.append(ref object.path, {})

        case 0x4016:
            let tension = data.readReal()
            let points  = data.readPlusPoints(data.readU32(), pointForm(flags))
            shape.evenOdd = not (flags & 0x2000)
            if points.count > 2
            {
                addSpline(ref shape.outline, points.toSlice(), tension, true, 0, points.count)
            }
        }

        if data.short or shape.outline.isEmpty()
        {
            return
        }

        var outline: Outline
        outline.append(ref shape.outline, .transform())
        .fill(device, ref outline, shape.evenOdd, brush)
    }

    private mtd addPie(outline: *Outline, box: Box, start, sweep: f64)
    {
        outline.move({(box.left + box.right) / 2, (box.top + box.bottom) / 2})
        addPlusArc(outline, box, start, sweep, true)
        outline.close()
    }

    private mtd playStroke(device: *Device, kind, flags: u32, data: *RecordReader)
    {
        let compact  = (flags & 0x4000) != 0
        var outline: Outline
        var penIndex = flags
        switch kind
        {
        case 0x400B:
            .readBoxes(flags, data, ref outline)

        case 0x400D:
            let points = data.readPlusPoints(data.readU32(), pointForm(flags))
            outline.addOpen(points.toSlice())
            if flags & 0x2000
            {
                outline.close()
            }

        case 0x400F:
            addPlusArc(ref outline, data.readPlusBox(compact), 0, 360, false)
            outline.close()

        case 0x4011, 0x4012:
            let start = data.readReal()
            let sweep = data.readReal()
            let box   = data.readPlusBox(compact)
            if kind == 0x4011
            {
                .addPie(ref outline, box, start, sweep)
            }
            else
            {
                addPlusArc(ref outline, box, start, sweep, false)
            }

        case 0x4015:
            penIndex = data.readU32()
            let object = .find(flags, .Path)
            if not object
            {
                device.leaveOut(.Damage)
                return
            }

            outline.append(ref object.path, {})

        case 0x4017:
            let tension = data.readReal()
            let points  = data.readPlusPoints(data.readU32(), pointForm(flags))
            if points.count > 2
            {
                addSpline(ref outline, points.toSlice(), tension, true, 0, points.count)
            }

        case 0x4018:
            let tension = data.readReal()
            let first   = cast(u64, data.readU32())
            let count   = cast(u64, data.readU32())
            let points  = data.readPlusPoints(data.readU32(), pointForm(flags))
            if points.count > 1 and
               count and
               first < points.count - 1 and
               count <= points.count - 1 - first
            {
                addSpline(ref outline, points.toSlice(), tension, false, first, count)
            }

        case 0x4019:
            let points = data.readPlusPoints(data.readU32(), pointForm(flags))
            if points.count > 3
            {
                outline.move(points[0])
                for index in (points.count - 1) / 3
                {
                    outline.curve(points[index * 3 + 1], points[index * 3 + 2], points[index * 3 + 3])
                }
            }
        }

        if data.short or outline.isEmpty()
        {
            return
        }

        let object = .find(penIndex, .Pen)
        if not object
        {
            device.leaveOut(.Damage)
            return
        }

        .stroke(device, ref outline, ref object.pen)
    }
}

// Lines.
impl PlusPlayer
{
    private mtd stroke(device: *Device, outline: *const Outline, pen: *PlusPen)
    {
        let canvas = ref device.canvas
        let place  = .transform()
        let size   = pen.unit == 0 ? place.scale() : .unitSize(pen.unit) * .state.container.scale()
        let width  = Math.min(Math.max(pen.width * pen.scale * size, canvas.thinnest), 20_000.0)
        var drawn: Outline
        drawn.append(outline, place)

        var caps:  Outline
        var lines: Outline
        var style = StrokeStyle{width: width, cap: .Flat, join: pen.join, miterLimit: pen.miterLimit, dashOffset: pen.dashOffset * width}
        if pen.dashes.count
        {
            for dash in pen.dashes
            {
                style.dashes.add(dash * width)
            }

            style.cap = pen.dashCap == 2 ? .Round : .Flat
        }
        else if pen.start.kind == pen.end.kind and pen.start.kind < 3
        {
            style.cap = pen.start.kind == 1 ? .Square : pen.start.kind == 2 ? .Round : LineCap.Flat
        }

        let plain = pen.dashes.isEmpty() and style.cap != .Flat
        if not plain and (pen.start.kind or pen.end.kind)
        {
            drawn = cappedLine(ref drawn, pen, width, ref caps, ref lines)
        }

        let {paint, isExact} = .plainPaint(device, ref pen.brush)
        if not isExact or pen.simplified
        {
            device.leaveOut(.Pen)
        }

        canvas.draw(ref drawn, false, null, ref paint, ref style, ref .state.clip)
        if caps.points.count
        {
            canvas.fill(ref caps, false, paint, ref .state.clip)
        }

        if lines.points.count
        {
            let thin = StrokeStyle{width: width, cap: .Flat, join: .Miter}
            canvas.draw(ref lines, false, null, ref paint, ref thin, ref .state.clip)
        }
    }
}

// Separates the ends of the open contours from their lines.
private func cappedLine(outline: *const Outline, pen: *const PlusPen, width: f64, caps, lines: *Outline)->Outline
{
    var result = deref outline
    var at     = 0_u64
    var verb   = 0_u64
    while verb < outline.verbs.count
    {
        // One contour takes the verbs up to the next move.
        let first  = at
        var closed = false
        at   += 1
        verb += 1
        while verb < outline.verbs.count and outline.verbs[verb] != .Move
        {
            switch outline.verbs[verb]
            {
            case .Line:  at += 1
            case .Curve: at += 3
            case .Close: closed = true
            case .Move:  break
            }

            verb += 1
        }

        if closed or at - first < 2
        {
            continue
        }

        let points = result.points.toSlice()
        let source = outline.points.toSlice()
        placeCap(ref pen.start, source[first until at], false, width, caps, lines, ref points[first])
        placeCap(ref pen.end, source[first until at], true, width, caps, lines, ref points[at - 1])
    }

    return result
}

private func placeCap(cap: *const PlusCap, points: [..] const Spot, atEnd: bool, width: f64, caps, lines: *Outline, end: *Spot)
{
    if not cap.kind
    {
        return
    }

    // The direction comes from the nearest point that differs from the end.
    let tip    = atEnd ? points[points.count - 1] : points[0]
    var way: Spot
    var length = 0.0_f64
    for index in 1 until points.count
    {
        let near = atEnd ? points[points.count - 1 - index] : points[index]
        way    = {tip.x - near.x, tip.y - near.y}
        length = Math.sqrt(way.x * way.x + way.y * way.y)
        if length > 1e-6
        {
            break
        }
    }

    if length <= 1e-6
    {
        return
    }

    let x     = way.x / length * width
    let y     = way.y / length * width
    let place = Matrix{y, -x, x, y, tip.x, tip.y}
    switch cap.kind
    {
    case 1:
        var shape: Outline
        shape.addClosed(Box{-0.5, 0, 0.5, 0.5}.corners())
        caps.append(ref shape, place)

    case 2:
        var shape: Outline
        shape.addArc({}, 0.5, 0.5, 0, 6.283185307179586, false)
        shape.close()
        caps.append(ref shape, place)

    default:
        let target = cap.isLine ? lines : caps
        target.append(ref cap.outline, place)

        // The line stops short of a pointed end, so that its own width does not show around the point.
        let inset = Math.min(cap.inset, length / width * 0.95)
        deref end = {tip.x - x * inset, tip.y - y * inset}
    }
}

// Pictures.
impl PlusPlayer
{
    private mtd playImage(device: *Device, skewed: bool, flags: u32, data: *RecordReader)
    {
        data.skip(8)
        let source = data.readPlusBox(false)
        var corners: [3] Spot
        if skewed
        {
            let points = data.readPlusPoints(data.readU32(), pointForm(flags))
            if points.count != 3
            {
                data.short = true
                return
            }

            corners = [points[0], points[1], points[2]]
        }
        else
        {
            let box = data.readPlusBox((flags & 0x4000) != 0)
            corners = [{box.left, box.top}, {box.right, box.top}, {box.left, box.bottom}]
        }

        let object = .find(flags, .Image)
        if not object
        {
            device.leaveOut(.Damage)
            return
        }

        if data.short or source.width() == 0 or source.height() == 0
        {
            return
        }

        // From the unit square to the place of the picture.
        let unit = Matrix{corners[1].x - corners[0].x,
                          corners[1].y - corners[0].y,
                          corners[2].x - corners[0].x,
                          corners[2].y - corners[0].y,
                          corners[0].x,
                          corners[0].y}.followedBy(.transform())
        let image = ref object.image
        if image.isMetafile
        {
            .playEmbedded(device, image, unit)
        }
        else if image.grid.pixels.count
        {
            .drawPart(device, image, source, unit)
        }
        else
        {
            device.leaveOut(.Bitmap)
        }
    }

    private mtd drawPart(device: *Device, image: *const PlusImage, source: Box, unit: Matrix)
    {
        let canvas = ref device.canvas
        let left   = cast(s32, Math.clamp(Math.floor(Math.min(source.left, source.right)), 0.0, cast(f64, image.width)))
        let top    = cast(s32, Math.clamp(Math.floor(Math.min(source.top, source.bottom)), 0.0, cast(f64, image.height)))
        let right  = cast(s32, Math.clamp(Math.ceil(Math.max(source.left, source.right)), 0.0, cast(f64, image.width)))
        let bottom = cast(s32, Math.clamp(Math.ceil(Math.max(source.top, source.bottom)), 0.0, cast(f64, image.height)))
        if right <= left or bottom <= top
        {
            return
        }

        // From the pixels of the shown part to the canvas.
        let across = 1 / source.width()
        let down   = 1 / source.height()
        let place  = Matrix{across, 0, 0, down, (left - source.left) * across, (top - source.top) * down}.followedBy(unit)
        var clip   = .state.clip
        if left < Math.min(source.left, source.right) - 0.01 or
           top < Math.min(source.top, source.bottom) - 0.01 or
           right > Math.max(source.left, source.right) + 0.01 or
           bottom > Math.max(source.top, source.bottom) + 0.01
        {
            var square:  Outline
            var outline: Outline
            square.addClosed(Box{0, 0, 1, 1}.corners())
            outline.append(ref square, unit)
            clip = canvas.combine(clip, canvas.regionOf(ref outline, false), .And)
        }

        if left == 0 and
           top == 0 and
           right == image.width and
           bottom == image.height and
           image.bytes.count
        {
            canvas.drawEncoded(image.bytes.toSlice(), image.mediaType, image.width, image.height, place, ref clip)
            return
        }

        if not canvas.takePixels(right - left, bottom - top)
        {
            return
        }

        var part = PixelGrid.create(right - left, bottom - top)
        for y in part.height
        {
            for x in part.width
            {
                part.set(x, y, image.grid.pixels[cast(u64, top + y) * cast(u64, image.width) + cast(u64, left + x)])
            }
        }

        canvas.drawImage(ref part, place, 255, ref clip)
    }

    // Plays a metafile inside this one, over the unit square that `unit` places.
    private mtd playEmbedded(device: *Device, image: *const PlusImage, unit: Matrix)
    {
        if device.depth >= EmbeddingLimit
        {
            device.leaveOut(.Limit)
            return
        }

        var square:  Outline
        var outline: Outline
        square.addClosed(Box{0, 0, 1, 1}.corners())
        outline.append(ref square, unit)
        let canvas = ref device.canvas
        let clip   = canvas.combine(.state.clip, canvas.regionOf(ref outline, false), .And)
        var inner  = Device{typeFace: device.typeFace, decodeText: device.decodeText, placement: unit, depth: device.depth + 1}
        let kept   = canvas.tiles.count
        Core.swap(ref inner.canvas, canvas)
        inner.whole      = clip
        inner.state.clip = clip
        playMetafile(ref inner, image.bytes.toSlice())
        Core.swap(ref inner.canvas, canvas)

        // The bitmaps of the inner picture go away with it.
        canvas.patterns.clear()
        canvas.tiles.truncate(kept)
    }
}
