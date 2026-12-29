#global #[Swag.StrictSafety]
#global internal
#global namespace Metafile

using Core

private const PointLimit      = 1_000_000_u64
private const ObjectByteLimit = 64 * 1024 * 1024

enum PlusBrushKind
{
    Solid
    Hatch
    Texture
    PathGradient
    LinearGradient
}

// How a brush repeats beside its own area.
struct PlusWrap
{
    flipX, flipY: bool
    clamp:        bool
}

struct PlusStop
{
    offset: f64
    color:  u32     // `AARRGGBB`, as every color of these objects.
}

struct PlusBrush
{
    kind:        PlusBrushKind
    color:       u32
    paper:       u32
    hatch:       u32
    transform:   Matrix
    wrap:        PlusWrap
    box:         Box     // The area of a linear gradient, whose colors go from left to right.
    stops:       Array!{PlusStop}
    center:      Spot
    boundary:    Outline
    around:      Array!{u32}     // The colors of the points of the boundary.
    focus:       f64             // The part of the way to the boundary that keeps the center color.
    image:       PlusImage
    simplified:  bool     // Part of the brush has no counterpart here.
    server:      u32      // The gradient already written for `serverPlace`.
    serverPlace: Matrix
}

struct PlusCap
{
    kind:    u32
    outline: Outline     // The shape beyond the end of a line that goes up, in widths of the line.
    isLine:  bool        // The shape is drawn as a line in place of filled.
    inset:   f64         // How far the line stops before its end, in widths of the line.
}

struct PlusPen
{
    unit:       u32
    width:      f64
    scale:      f64      = 1
    brush:      PlusBrush
    start, end: PlusCap
    join:       LineJoin = .Miter
    miterLimit: f64      = 10
    dashes:     Array!{f64}     // In widths of the line.
    dashOffset: f64
    dashCap:    u32
    simplified: bool
}

struct PlusImage
{
    bytes:         Array!{u8}     // An encoded picture or a metafile.
    mediaType:     string = ""
    grid:          PixelGrid
    isMetafile:    bool
    width, height: s32
}

struct PlusFont
{
    size:   f64
    unit:   u32
    style:  u32
    family: String
}

struct PlusFormat
{
    flags:     u32
    align:     u32
    lineAlign: u32
    hotkey:    u32
    lead:      f64 = 1.0 / 6
    trail:     f64 = 1.0 / 6
    tracking:  f64 = 1.03
    present:   bool
}

enum PlusObjectKind: u8
{
    Empty
    Brush
    Pen
    Path
    Region
    Image
    Font
    Format
    ImageAttributes
    LineCap
}

struct PlusObject
{
    kind:   PlusObjectKind
    bytes:  Array!{u8}     // A region is read where it is used.
    brush:  PlusBrush
    pen:    PlusPen
    path:   Outline
    image:  PlusImage
    font:   PlusFont
    format: PlusFormat
}

// Records keep their coordinates as floats, as 16-bit integers or as small steps from one point to the next.
enum PlusPointForm
{
    Real
    Short
    Relative
}

impl RecordReader
{
    mtd readRealPoint()->Spot
    {
        let x = .readReal()
        return {x, .readReal()}
    }

    // A box saved as a corner and a size.
    mtd readPlusBox(compact: bool)->Box
    {
        let corner = compact ? .readPoint(false) : .readRealPoint()
        let size   = compact ? .readPoint(false) : .readRealPoint()
        return {corner.x, corner.y, corner.x + size.x, corner.y + size.y}
    }

    mtd readPlusMatrix()->Matrix
    {
        var result: #returntype
        result.m11 = .readReal()
        result.m12 = .readReal()
        result.m21 = .readReal()
        result.m22 = .readReal()
        result.dx  = .readReal()
        result.dy  = .readReal()
        return result.isBounded() ? result : Matrix{}
    }

    // A step of one or two bytes. The first bit says which.
    private mtd readStep()->f64
    {
        let first = cast(s32, .readU8())
        if not (first & 0x80)
        {
            return first & 0x40 ? first - 0x80 : first
        }

        let value = (first & 0x7F) << 8 | cast(s32, .readU8())
        return value & 0x4000 ? value - 0x8000 : value
    }

    mtd readPlusPoints(count: u64, form: PlusPointForm)->Array!{Spot}
    {
        var result: #returntype
        let size = form == .Real ? 8_u64 : form == .Short ? 4_u64 : 2_u64
        if count > PointLimit or count > .remaining() / size
        {
            .short = true
            return result
        }

        result.reserve(count)
        var last: Spot
        for _ in count
        {
            switch form
            {
            case .Real:
                last = .readRealPoint()

            case .Short:
                last = .readPoint(false)

            case .Relative:
                last.x += .readStep()
                last.y += .readStep()
            }

            result.add(last)
        }

        return result
    }

    // The bytes of a nested object, preceded by their number.
    private mtd readPart()->RecordReader
    {
        let size   = cast(u64, .readU32())
        let result = RecordReader{.slice(.at, size)}
        .skip(size)
        return result
    }
}

func readPlusPath(reader: *RecordReader)->Outline
{
    var result: #returntype
    reader.skip(4)
    let count  = cast(u64, reader.readU32())
    let flags  = reader.readU32()
    let coded  = (flags & 0x0800) != 0
    let points = reader.readPlusPoints(count, coded ? .Relative : (flags & 0x4000) != 0 ? .Short : .Real)
    var kinds: Array!{u8}
    kinds.reserve(points.count)
    while kinds.count < points.count and not reader.short
    {
        if not coded
        {
            kinds.add(reader.readU8())
            continue
        }

        // A run of points of one type.
        let run  = cast(u64, reader.readU8() & 0x3F)
        let kind = reader.readU8()
        if not run
        {
            reader.short = true
        }

        for _ in Math.min(run, points.count - kinds.count)
        {
            kinds.add(kind)
        }
    }

    if reader.short
    {
        return result
    }

    var index = 0_u64
    while index < points.count
    {
        let kind = kinds[index] & 7
        if kind == 3 and index + 2 < points.count and index
        {
            result.curve(points[index], points[index + 1], points[index + 2])
            index += 2
        }
        else if kind == 0 or not index
        {
            result.move(points[index])
        }
        else
        {
            result.line(points[index])
        }

        if kinds[index] & 0x80
        {
            result.close()
        }

        index += 1
    }

    return result
}

private func readWrap(value: u32)->PlusWrap => {value == 1 or value == 3, value == 2 or value == 3, value == 4}

func mixColors(first, last: u32, part: f64)->u32
{
    let share  = Math.clamp(part, 0.0, 1.0)
    var result = 0_u32
    for index in 4
    {
        let shift = cast(u32, 24 - index * 8)
        let begin = cast(f64, (first >> shift) & 255)
        let end   = cast(f64, (last >> shift) & 255)
        result = result << 8 | cast(u32, Math.round(begin + (end - begin) * share))
    }

    return result
}

// Reads the colors along a gradient, either as such or as shares of its two ends.
private func readBlend(reader: *RecordReader, flags, first, last: u32)->Array!{PlusStop}
{
    const PresetColors = 0x04
    const FactorsH     = 0x08
    const FactorsV     = 0x10
    const StopLimit    = 4096_u64

    var result: #returntype
    if not (flags & (PresetColors | FactorsH | FactorsV))
    {
        result.add(PlusStop{0, first})
        result.add(PlusStop{1, last})
        return result
    }

    let count = cast(u64, reader.readU32())
    if count > StopLimit or count > reader.remaining() / 8
    {
        reader.short = true
        return result
    }

    for _ in count
    {
        result.add(PlusStop{reader.readReal(), 0})
    }

    for ref stop in result
    {
        stop.color = flags & PresetColors ? reader.readU32() : mixColors(first, last, reader.readReal())
    }

    return result
}

private func readPathGradient(reader: *RecordReader)->PlusBrush
{
    var result = PlusBrush{kind: .PathGradient}
    let flags  = reader.readU32()
    result.wrap   = readWrap(reader.readU32())
    result.color  = reader.readU32()
    result.center = reader.readRealPoint()
    let count = cast(u64, reader.readU32())
    if count > reader.remaining() / 4
    {
        reader.short = true
        return result
    }

    for _ in count
    {
        result.around.add(reader.readU32())
    }

    if flags & 1
    {
        var part = reader.readPart()
        result.boundary = readPlusPath(ref part)
        reader.short    = reader.short or part.short
    }
    else
    {
        let points = reader.readPlusPoints(reader.readU32(), .Real)
        result.boundary.addClosed(points.toSlice())
    }

    if flags & 2
    {
        result.transform = reader.readPlusMatrix()
    }

    // The colors of a blend go from the boundary to the center.
    let edge = result.around.count ? result.around[0] : result.color
    result.stops      = readBlend(reader, flags, edge, result.color)
    result.simplified = (flags & 0x0C) != 0 and result.around.count > 1
    if flags & 0x40
    {
        reader.skip(4)
        let across = reader.readReal()
        let down   = reader.readReal()
        result.focus      = Math.clamp((across + down) / 2, 0.0, 0.999)
        result.simplified = result.simplified or Math.abs(across - down) > 0.05
    }

    return result
}

func readPlusBrush(reader: *RecordReader)->PlusBrush
    where result from nothing
    where waits
{
    reader.skip(4)
    switch reader.readU32()
    {
    case 0:
        return PlusBrush{color: reader.readU32()}

    case 1:
        let hatch = reader.readU32()
        let color = reader.readU32()
        return PlusBrush{kind: .Hatch, color: color, paper: reader.readU32(), hatch: hatch}

    case 2:
        var result = PlusBrush{kind: .Texture}
        let flags  = reader.readU32()
        result.wrap = readWrap(reader.readU32())
        if flags & 2
        {
            result.transform = reader.readPlusMatrix()
        }

        result.image = readPlusImage(reader)
        return result

    case 3:
        return readPathGradient(reader)

    case 4:
        var result = PlusBrush{kind: .LinearGradient}
        let flags  = reader.readU32()
        result.wrap = readWrap(reader.readU32())
        result.box  = reader.readPlusBox(false)
        let first = reader.readU32()
        let last  = reader.readU32()
        reader.skip(8)
        result.color = first
        if flags & 2
        {
            result.transform = reader.readPlusMatrix()
        }

        result.stops      = readBlend(reader, flags, first, last)
        result.simplified = (flags & 0x10) != 0
        return result
    }

    reader.short = true
    return {}
}

// The shape of a line end that has a name.
private func namedCap(kind: u32)->PlusCap
{
    var result = PlusCap{kind: kind}
    switch kind
    {
    case 3:
        result.outline.addClosed([Spot{-0.5, 0}, Spot{0, 0.5}, Spot{0.5, 0}])

    case 0x11:
        const Half = 0.70710678
        result.outline.addClosed(Box{-Half, -Half, Half, Half}.corners())

    case 0x12:
        result.outline.addArc({}, 1, 1, 0, 6.283185307179586, false)
        result.outline.close()

    case 0x13:
        result.outline.addClosed([Spot{0, 1}, Spot{1, 0}, Spot{0, -1}, Spot{-1, 0}])

    case 0x14:
        result.outline.addClosed([Spot{0, 0}, Spot{1, -1.7320508}, Spot{-1, -1.7320508}])
        result.inset = 1
    }

    return result
}

func readPlusCap(reader: *RecordReader)->PlusCap
{
    var result = PlusCap{kind: 0xFF}
    reader.skip(4)
    if reader.readU32() == 1
    {
        let width  = reader.readReal()
        let height = reader.readReal()
        let inset  = reader.readReal()
        let filled = reader.readU32() != 0
        reader.skip(16)
        let scale = reader.readReal()
        result.isLine = not filled
        if filled
        {
            result.outline.addClosed([Spot{0, 0}, Spot{width / 2 * scale, -height * scale}, Spot{0, (inset - height) * scale}, Spot{-width / 2 * scale, -height * scale}])
            result.inset = Math.max(height - inset, 0) * scale
        }
        else
        {
            result.outline.addOpen([Spot{width / 2 * scale, -height * scale}, Spot{0, 0}, Spot{-width / 2 * scale, -height * scale}])
        }

        return result
    }

    let flags = reader.readU32()
    reader.skip(4)
    let inset = reader.readReal()
    reader.skip(16)
    let scale = reader.readReal()
    reader.skip(16)
    result.inset  = Math.abs(inset) * scale
    result.isLine = not (flags & 1)
    if flags & 3
    {
        var part = reader.readPart()
        let path = readPlusPath(ref part)
        result.outline.append(ref path, Matrix{scale, 0, 0, scale, 0, 0})
        reader.short = reader.short or part.short
    }

    return result
}

func readPlusPen(reader: *RecordReader)->PlusPen
    where result from nothing
    where waits
{
    var result: #returntype
    reader.skip(8)
    let flags = reader.readU32()
    result.unit  = reader.readU32()
    result.width = Math.abs(reader.readReal())
    if flags & 0x0001
    {
        result.scale = reader.readPlusMatrix().scale()
    }

    if flags & 0x0002
    {
        result.start = namedCap(reader.readU32())
    }

    if flags & 0x0004
    {
        result.end = namedCap(reader.readU32())
    }

    if flags & 0x0008
    {
        let join = reader.readU32()
        result.join = join == 1 ? .Bevel : join == 2 ? .Round : LineJoin.Miter
    }

    if flags & 0x0010
    {
        result.miterLimit = reader.readReal()
    }

    if flags & 0x0020
    {
        switch reader.readU32()
        {
        case 1: result.dashes = [3, 1]
        case 2: result.dashes = [1, 1]
        case 3: result.dashes = [3, 1, 1, 1]
        case 4: result.dashes = [3, 1, 1, 1, 1, 1]
        }
    }

    result.dashCap    = flags & 0x0040 ? reader.readU32() : 0_u32
    result.dashOffset = flags & 0x0080 ? reader.readReal() : 0.0
    if flags & 0x0100
    {
        let count = cast(u64, reader.readU32())
        result.dashes.clear()
        for _ in Math.min(count, reader.remaining() / 4)
        {
            result.dashes.add(Math.max(reader.readReal(), 0))
        }
    }

    if flags & 0x0200
    {
        result.simplified = reader.readU32() != 0
    }

    if flags & 0x0400
    {
        reader.skip(cast(u64, reader.readU32()) * 4)
        result.simplified = true
    }

    if flags & 0x0800
    {
        var part = reader.readPart()
        result.start = readPlusCap(ref part)
        reader.short = reader.short or part.short
    }

    if flags & 0x1000
    {
        var part = reader.readPart()
        result.end   = readPlusCap(ref part)
        reader.short = reader.short or part.short
    }

    result.brush = readPlusBrush(reader)
    return result
}

func readPlusFont(reader: *RecordReader)->PlusFont
{
    var result: #returntype
    reader.skip(4)
    result.size  = reader.readReal()
    result.unit  = reader.readU32()
    result.style = reader.readU32()
    reader.skip(4)
    for _ in Math.min(cast(u64, reader.readU32()), reader.remaining() / 2)
    {
        result.family.append(cast(rune, reader.readU16()))
    }

    return result
}

func readPlusFormat(reader: *RecordReader)->PlusFormat
{
    var result = PlusFormat{present: true}
    reader.skip(4)
    result.flags = reader.readU32()
    reader.skip(4)
    result.align     = reader.readU32()
    result.lineAlign = reader.readU32()
    reader.skip(12)
    result.hotkey   = reader.readU32()
    result.lead     = reader.readReal()
    result.trail    = reader.readReal()
    result.tracking = reader.readReal()
    return result
}

// Reads the rest of an object as a picture.
func readPlusImage(reader: *RecordReader)->PlusImage
    where result from nothing
    where waits
{
    var result: #returntype
    reader.skip(4)
    switch reader.readU32()
    {
    case 1:
        result.width  = reader.readS32()
        result.height = reader.readS32()
        let stride = reader.readS32()
        let format = reader.readU32()
        let coded  = reader.readU32() == 1
        let bytes  = reader.slice(reader.at, reader.remaining())
        reader.at = reader.bytes.count
        if coded
        {
            result.setEncoded(bytes)
        }
        else
        {
            result.readPixels(bytes, stride, format)
        }

    case 2:
        reader.skip(4)
        let size = Math.min(cast(u64, reader.readU32()), reader.remaining())
        result.bytes.add(reader.slice(reader.at, size))
        result.isMetafile = true
        reader.skip(size)

    default:
        reader.short = true
    }

    return result
}

impl PlusImage
{
    private mtd setEncoded(bytes: [..] const u8)
    {
        .width  = 0
        .height = 0
        if Metafile.isMetafile(bytes)
        {
            .bytes.add(bytes)
            .isMetafile = true
            return
        }

        var options = DecodeOptions{decodeMetadata: false}
        options.maxInputBytes   = ObjectByteLimit
        options.maxPixels       = 16 * 1024 * 1024
        options.maxDecodedBytes = 64 * 1024 * 1024
        var image = catch Image.decode(bytes, options)
        {
            return
        }
        image.convertTo(.RGBA8)
        .width  = image.width
        .height = image.height
        .grid   = PixelGrid.create(.width, .height)
        let source = image.pixels.toSlice()
        for y in .height
        {
            let row = cast(u64, .height - 1 - y) * cast(u64, image.rowStride)
            for x in .width
            {
                let at = row + cast(u64, x) * 4
                .grid.set(x, y, Math.make32(source[at + 3], source[at], source[at + 1], source[at + 2]))
            }
        }

        // A page can hold these files as they are.
        if bytes.count > 8 and bytes[0] == 0xFF and bytes[1] == 0xD8
        {
            .mediaType = "image/jpeg"
        }
        else if bytes.count > 8 and bytes[0] == 0x89 and bytes[1] == 0x50
        {
            .mediaType = "image/png"
        }

        if .mediaType.count
        {
            .bytes.add(bytes)
        }
    }

    // Reads the rows of a plain bitmap, from the top one down.
    private mtd readPixels(bytes: [..] const u8, stride: s32, format: u32)
    {
        const SideLimit  = 32768
        const PixelLimit = 16 * 1024 * 1024_u64

        let width  = .width
        let height = .height
        .width  = 0
        .height = 0
        var palette: [256] u32
        var reader = RecordReader{bytes}
        let bits   = (format >> 8) & 255
        if width <= 0 or
           height <= 0 or
           width > SideLimit or
           height > SideLimit or
           cast(u64, width) * cast(u64, height) > PixelLimit
        {
            return
        }

        if format & 0x10000
        {
            reader.skip(4)
            let count = cast(u64, reader.readU32())
            for index in Math.min(count, reader.remaining() / 4)
            {
                let color = reader.readU32()
                if index < 256
                {
                    palette[index] = color
                }
            }
        }

        let rowBytes = cast(u64, stride < 0 ? -cast(s64, stride) : cast(s64, stride))
        let data     = reader.slice(reader.at, reader.remaining())
        let used     = (cast(u64, width) * bits + 7) / 8
        if not bits or rowBytes < used or data.count < rowBytes * (cast(u64, height) - 1) + used
        {
            return
        }

        var grid = PixelGrid.create(width, height)
        for y in height
        {
            let from = cast(u64, stride < 0 ? height - 1 - y : y) * rowBytes
            let row  = data[from until from + used]
            for x in width
            {
                let at    = cast(u64, x)
                var color = 0xFF000000_u32
                switch format
                {
                case 0x30101:
                    color = palette[(row[at / 8] >> cast(u32, 7 - at % 8)) & 1]

                case 0x30402:
                    color = palette[(row[at / 2] >> (at & 1 ? 0_u32 : 4)) & 15]

                case 0x30803:
                    color = palette[row[at]]

                case 0x101004:
                    let level = row[at * 2 + 1]
                    color = Math.make32(255, level, level, level)

                case 0x21005, 0x61007:
                    let value = cast(u32, Math.make16(row[at * 2 + 1], row[at * 2]))
                    color = widen(value >> 10, 5) << 16 | widen(value >> 5, 5) << 8 | widen(value, 5)
                    color |= format == 0x21005 or value & 0x8000 ? 0xFF000000_u32 : 0

                case 0x21006:
                    let value = cast(u32, Math.make16(row[at * 2 + 1], row[at * 2]))
                    color = 0xFF000000 |
                            widen(value >> 11, 5) << 16 |
                            widen(value >> 5, 6) << 8 |
                            widen(value, 5)

                case 0x21808:
                    color = Math.make32(255, row[at * 3 + 2], row[at * 3 + 1], row[at * 3])

                case 0x22009, 0x26200A, 0xE200B:
                    color = Math.make32(row[at * 4 + 3], row[at * 4 + 2], row[at * 4 + 1], row[at * 4])
                    color = format == 0x22009 ? color | 0xFF000000 : format == 0xE200B ? straightColor(color) : color

                default:

                    // The deep formats hold linear values that no writer of documents uses.
                    return
                }

                grid.set(x, y, color)
            }
        }

        .grid   = #move grid
        .width  = width
        .height = height
    }
}

// The low bits of a value, stretched to eight.
private func widen(value, bits: u32)->u32
{
    let full = (1_u32 << bits) - 1
    return (value & full) * 255 / full
}

func readPlusObject(kind: PlusObjectKind, bytes: #move Array!{u8})->PlusObject
    where result from nothing
    where waits
{
    var result = PlusObject{kind: kind}
    var reader = RecordReader{bytes.toSlice()}
    switch kind
    {
    case .Brush:  result.brush = readPlusBrush(ref reader)
    case .Pen:    result.pen = readPlusPen(ref reader)
    case .Path:   result.path = readPlusPath(ref reader)
    case .Image:  result.image = readPlusImage(ref reader)
    case .Font:   result.font = readPlusFont(ref reader)
    case .Format: result.format = readPlusFormat(ref reader)
    case .Region: result.bytes = #move bytes
    case .Empty, .ImageAttributes, .LineCap: break
    }

    if reader.short
    {
        result.kind = .Empty
    }

    return result
}

// The rows of the hatches, from the top one down. The leftmost pixel of a row is its highest bit.
const HatchBits: [?] u64 = [
    0xFF00000000000000,     // Horizontal
    0x8080808080808080,     // Vertical
    0x8040201008040201,     // ForwardDiagonal
    0x0102040810204080,     // BackwardDiagonal
    0xFF80808080808080,     // LargeGrid
    0x8142241818244281,     // DiagonalCross
    0x8000000008000000,     // 5 percent
    0x8000080080000800,     // 10 percent
    0x8800220088002200,     // 20 percent
    0x8822882288228822,     // 25 percent
    0xAA44AA11AA44AA11,     // 30 percent
    0xAA55AA51AA55AA15,     // 40 percent
    0xAA55AA55AA55AA55,     // 50 percent
    0xEE55BB55EE55BB55,     // 60 percent
    0x77DD77DD77DD77DD,     // 70 percent
    0xEEBBEEBBEEBBEEBB,     // 75 percent
    0x77FFDDFF77FFDDFF,     // 80 percent
    0xFFFFFFF7FFFFFF7F,     // 90 percent
    0x8844221188442211,     // LightDownwardDiagonal
    0x1122448811224488,     // LightUpwardDiagonal
    0xCC663399CC663399,     // DarkDownwardDiagonal
    0x3366CC993366CC99,     // DarkUpwardDiagonal
    0xC1E070381C0E0783,     // WideDownwardDiagonal
    0x83070E1C3870E0C1,     // WideUpwardDiagonal
    0x8888888888888888,     // LightVertical
    0xFF000000FF000000,     // LightHorizontal
    0xAAAAAAAAAAAAAAAA,     // NarrowVertical
    0xFF00FF00FF00FF00,     // NarrowHorizontal
    0xCCCCCCCCCCCCCCCC,     // DarkVertical
    0xFFFF0000FFFF0000,     // DarkHorizontal
    0x0000884422110000,     // DashedDownwardDiagonal
    0x0000112244880000,     // DashedUpwardDiagonal
    0xF00000000F000000,     // DashedHorizontal
    0x8080808008080808,     // DashedVertical
    0x8008400210012004,     // SmallConfetti
    0xB130031BD8C00C8D,     // LargeConfetti
    0x8142241881422418,     // ZigZag
    0x001825C0001825C0,     // Wave
    0x0102040818244281,     // DiagonalBrick
    0xFF808080FF080808,     // HorizontalBrick
    0x8854224588142251,     // Weave
    0xAA55AA55F0F0F0F0,     // Plaid
    0x0008100800800180,     // Divot
    0xAA00800080008000,     // DottedGrid
    0x8000220008002200,     // DottedDiamond
    0x038448300C020101,     // Shingle
    0xFF66FF99FF66FF99,     // Trellis
    0x77898F8F7798F8F8,     // Sphere
    0xFF888888FF888888,     // SmallGrid
    0x9966669999666699,     // SmallCheckerBoard
    0xF0F0F0F00F0F0F0F,     // LargeCheckerBoard
    0x8244281028448201,     // OutlinedDiamond
    0x0010387CFE7C3810]     // SolidDiamond
