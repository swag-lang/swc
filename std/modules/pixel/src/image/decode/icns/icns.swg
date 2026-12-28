//! Format: Apple icon image (ICNS) decoder component.
//! Supported: PNG and JPEG 2000 entries, ARGB and 24-bit entries, and 1-, 4- and 8-bit entries in the standard colors.
//! Supported: The 8-bit and 1-bit masks that give entries without their own opacity a transparent background.
//! Not supported: Tables of contents, names and nested icon families, which are skipped.
//! Role: Finds the icons of a container and decodes them as sizes of one image.
//
#global #[Swag.StrictSafety]
#global namespace Icns

using Core, Core.Errors

private const HeaderSize = 8_u64

// How the samples of an icon element are stored.
enum Storage: u8
{
    Mono         // One bit per pixel. A set bit is black.
    MonoMask     // The same, followed by a mask of one bit per pixel.
    Palette4     // Two pixels per byte in the 16 standard colors.
    Palette8     // One pixel per byte in the 256 standard colors.
    Runs         // Red, green and blue planes in runs.
    Coded        // A PNG or JPEG 2000 file, or alpha, red, green and blue planes in runs.
    Mask         // One byte of opacity per pixel. This is not an icon of its own.
}

// Describes one type of icon element.
struct Kind
{
    name:          string
    width, height: s32
    storage:       Storage
}

private const Kinds: [..] const Kind = [
    Kind{"ICON", 32, 32, .Mono},
    Kind{"ICN#", 32, 32, .MonoMask},
    Kind{"icm#", 16, 12, .MonoMask},
    Kind{"icm4", 16, 12, .Palette4},
    Kind{"icm8", 16, 12, .Palette8},
    Kind{"ics#", 16, 16, .MonoMask},
    Kind{"ics4", 16, 16, .Palette4},
    Kind{"ics8", 16, 16, .Palette8},
    Kind{"is32", 16, 16, .Runs},
    Kind{"s8mk", 16, 16, .Mask},
    Kind{"icl4", 32, 32, .Palette4},
    Kind{"icl8", 32, 32, .Palette8},
    Kind{"il32", 32, 32, .Runs},
    Kind{"l8mk", 32, 32, .Mask},
    Kind{"ich#", 48, 48, .MonoMask},
    Kind{"ich4", 48, 48, .Palette4},
    Kind{"ich8", 48, 48, .Palette8},
    Kind{"ih32", 48, 48, .Runs},
    Kind{"h8mk", 48, 48, .Mask},
    Kind{"it32", 128, 128, .Runs},
    Kind{"t8mk", 128, 128, .Mask},
    Kind{"icp4", 16, 16, .Coded},
    Kind{"icp5", 32, 32, .Coded},
    Kind{"icp6", 64, 64, .Coded},
    Kind{"ic04", 16, 16, .Coded},
    Kind{"ic05", 32, 32, .Coded},
    Kind{"ic07", 128, 128, .Coded},
    Kind{"ic08", 256, 256, .Coded},
    Kind{"ic09", 512, 512, .Coded},
    Kind{"ic10", 1024, 1024, .Coded},
    Kind{"ic11", 32, 32, .Coded},
    Kind{"ic12", 64, 64, .Coded},
    Kind{"ic13", 256, 256, .Coded},
    Kind{"ic14", 512, 512, .Coded},
    Kind{"icsb", 18, 18, .Coded},
    Kind{"icsB", 36, 36, .Coded},
    Kind{"sb24", 24, 24, .Coded},
    Kind{"SB24", 48, 48, .Coded}]

// The 16 standard colors of the system palette, as red, green and blue bytes.
private const StandardColors: [16] u32 = [
    0xFFFFFF, 0xFCF305, 0xFF6402, 0xDD0806, 0xF20884, 0x4600A5, 0x0000D4, 0x02ABEA,
    0x1FB714, 0x006411, 0x562C05, 0x90713A, 0xC0C0C0, 0x808080, 0x404040, 0x000000]

// One element of the container. The bytes borrow the source buffer.
struct Element
{
    bytes: [..] const u8 = ""
    kind:  u32     // Index in the table of kinds.
}

// Decodes Apple icon containers. Each icon is one image of the set.
internal struct Decoder
{
    icons:     Array!{Element}
    masks:     Array!{Element}     // The last mask of each kind.
    monoMasks: Array!{Element}     // The last element of each kind that ends with a one-bit mask.
}

private func findKind(name: [..] const u8)->u32
{
    for kind, index in Kinds
    {
        if Slice.equals(kind.name, name)
        {
            return cast(u32, index)
        }
    }

    return Swag.U32.Max
}

private func setElement(target: *Array!{Element}, element: Element)
{
    for ref other in target
    {
        if other.kind == element.kind
        {
            deref other = element
            return
        }
    }

    target.add(element)
}

private func findMask(source: *const Array!{Element}, kind: Kind)->maybe *const Element
{
    for ref element in source
    {
        if Kinds[element.kind].width == kind.width and Kinds[element.kind].height == kind.height
        {
            return element
        }
    }

    return null
}

private func checkSize(bytes: [..] const u8, count: u64) fail
{
    if bytes.count < count
    {
        fail InvalidFormatError{"ICNS element is truncated"}
    }
}

private func isJpeg2000(bytes: [..] const u8)->bool
{
    // A file starts with its signature box and a bare codestream with its first two markers.
    return (bytes.count >= 12 and Math.readBigEndian!{u64}(bytes, 0) == 0x0000000C6A502020) or
           (bytes.count >= 4 and Math.readBigEndian!{u32}(bytes, 0) == 0xFF4FFF51)
}

// Returns whether 'bytes' starts with samples in runs, after which 'planes' holds them.
//
// Every plane of 'size' samples starts a new run. A leading byte below 128 copies up to 128
// samples, and others repeat one sample from 3 to 130 times.
private func readRuns(bytes: [..] const u8, planes: *Array!{u8}, planeCount, size: u64)->struct { valid: bool, consumed: u64 }
{
    planes.resize(planeCount * size)
    let target   = planes.toSlice()
    var position = 0_u64
    for plane in planeCount
    {
        var filled = 0_u64
        while filled < size
        {
            if position >= bytes.count
            {
                return {false, position}
            }

            let code    = cast(u64, bytes[position])
            let repeats = code >= 128
            let count   = repeats ? code - 125 : code + 1
            position += 1
            if count > size - filled or (repeats ? 1_u64 : count) > bytes.count - position
            {
                return {false, position}
            }

            let output = target[plane * size + filled until plane * size + filled + count]
            if repeats
            {
                Slice.fill(output, bytes[position])
                position += 1
            }
            else
            {
                Slice.copy(output, bytes[position until position + count])
                position += count
            }

            filled += count
        }
    }

    return {true, position}
}

impl Decoder
{
    // Reads the elements in file order. Unknown types carry no icon and are skipped.
    private mtd readElements(buffer: [..] const u8) fail
        where ends .icons
        where ends .masks
        where ends .monoMasks
        where .icons keeps buffer
        where .masks keeps buffer
        where .monoMasks keeps buffer
    {
        if buffer.count < HeaderSize or not Slice.equals(buffer[0 until 4], "icns")
        {
            fail InvalidFormatError{"not an ICNS file"}
        }

        let length = cast(u64, Math.readBigEndian!{u32}(buffer, 4))
        if length < HeaderSize or length > buffer.count
        {
            fail InvalidFormatError{"ICNS file is truncated"}
        }

        .icons.clear()
        .masks.clear()
        .monoMasks.clear()
        var position = HeaderSize
        while position < length
        {
            if length - position < HeaderSize
            {
                fail InvalidFormatError{"ICNS element is truncated"}
            }

            let header = buffer[position until position + HeaderSize]
            let size   = cast(u64, Math.readBigEndian!{u32}(header, 4))
            if size < HeaderSize or size > length - position
            {
                fail InvalidFormatError{"ICNS element exceeds the file"}
            }

            let kind = findKind(header[0 until 4])
            if kind != Swag.U32.Max
            {
                let element = Element{buffer[position + HeaderSize until position + size], kind}
                let storage = Kinds[kind].storage
                if storage == .MonoMask
                {
                    setElement(ref .monoMasks, element)
                }

                if storage == .Mask
                {
                    setElement(ref .masks, element)
                }
                else
                {
                    .icons.add(element)
                }
            }

            position += size
        }

        if not .icons.count
        {
            fail UnsupportedFormatError{"ICNS file holds no supported icon"}
        }
    }

    // The largest area wins, with the sample precision breaking ties.
    private mtd const representative()->u32
    {
        var result: u32
        var best:   u64
        for ref icon, index in .icons
        {
            let kind  = Kinds[icon.kind]
            let score = ((cast(u64, kind.width) * cast(u64, kind.height)) << 8) + cast(u64, kind.storage) + 1
            if score > best
            {
                best   = score
                result = cast(u32, index)
            }
        }

        return result
    }

    private mtd const decodeIcon(icon: *const Element, options: DecodeOptions)->Image fail
    {
        let kind  = Kinds[icon.kind]
        let bytes = icon.bytes
        if kind.storage == .Coded
        {
            if Ico.isPngSignature(bytes)
            {
                var decoder: Png.Decoder
                return try Swag.makeInterface(ref decoder, #typeof(Png.Decoder), IImageDecoder).decode(bytes, options)
            }

            if isJpeg2000(bytes)
            {
                var decoder: Jp2.Decoder
                return try Swag.makeInterface(ref decoder, #typeof(Jp2.Decoder), IImageDecoder).decode(bytes, options)
            }
        }

        var result: #returntype
        result.init(kind.width, kind.height, .RGBA8)
        try options.checkImage(kind.width, kind.height, .RGBA8)
        if kind.storage == .Coded
        {
            if bytes.count >= 4 and Slice.equals(bytes[0 until 4], "ARGB")
            {
                if options.decodePixels
                {
                    result.allocPixels()
                    try .decodePlanes(ref result, bytes[4 to], kind, 4)
                }

                return result
            }

            // Early writers stored the small coded entries as three planes.
            if kind.name != "icp4" and kind.name != "icp5"
            {
                fail UnsupportedFormatError{"ICNS icon entry must hold a PNG, JPEG 2000 or ARGB picture"}
            }
        }

        if not options.decodePixels
        {
            return result
        }

        result.allocPixels()
        switch kind.storage
        {
        case .Mono, .MonoMask, .Palette4, .Palette8:
            try .decodeIndexed(ref result, bytes, kind)

        default:
            var planes = bytes
            if kind.name == "it32"
            {
                try checkSize(bytes, 4)
                if Slice.loadAt!{u32}(bytes, 0) != 0
                {
                    fail InvalidFormatError{"ICNS 128-pixel icon has an unknown header"}
                }

                planes = bytes[4 to]
            }

            try .decodePlanes(ref result, planes, kind, 3)
        }

        return result
    }

    private mtd const decodeIndexed(result: *Image, bytes: [..] const u8, kind: Kind) fail
    {
        let bits = kind.storage == .Palette8 ? 8_u16 : kind.storage == .Palette4 ? 4_u16 : 1_u16
        let row  = cast(u64, kind.width) * bits / 8
        let size = row * cast(u64, kind.height)
        try checkSize(bytes, kind.storage == .MonoMask ? 2 * size : size)
        for y in kind.height
        {
            let source = bytes[cast(u64, y) * row to]
            let target = result.pixels[cast(u64, kind.height - 1 - y) * cast(u64, result.rowStride) until cast(u64, kind.height - y) * cast(u64, result.rowStride)]
            for x in kind.width
            {
                let index = PackedPixel.indexAt(source, bits, x)
                let color = bits == 8 ? systemColor(index) : bits == 4 ? StandardColors[index] : index ? 0_u32 : 0xFFFFFF_u32
                let pixel = target[4 * cast(u64, x) until 4 * cast(u64, x) + 4]
                pixel[0] = cast(u8, color >> 16)
                pixel[1] = cast(u8, (color >> 8) & 255)
                pixel[2] = cast(u8, color & 255)
                pixel[3] = 255
            }
        }

        // Entries of few colors came with the one-bit mask of their size.
        if kind.storage != .Mono and not (try .applyMonoMask(result, kind))
        {
            discard try .applyMask(result, kind)
        }
    }

    // Writes the colors of 'source', one plane after the other or, for three planes, interleaved.
    private func writePlanes(result: *Image, source: [..] const u8, kind: Kind, planeCount: u64, interleaved: bool)
    {
        let size  = cast(u64, kind.width) * cast(u64, kind.height)
        let step  = interleaved ? 3_u64 : 1_u64
        let plane = interleaved ? 1_u64 : size
        let first = planeCount == 4 ? size : 0_u64
        for y in cast(u64, kind.height)
        {
            let target = result.pixels[(cast(u64, kind.height) - 1 - y) * cast(u64, result.rowStride) until (cast(u64, kind.height) - y) * cast(u64, result.rowStride)]
            for x in cast(u64, kind.width)
            {
                let at    = y * cast(u64, kind.width) + x
                let color = first + at * step
                let pixel = target[4 * x until 4 * x + 4]
                pixel[0] = source[color]
                pixel[1] = source[color + plane]
                pixel[2] = source[color + 2 * plane]
                pixel[3] = planeCount == 4 ? source[at] : 255_u8
            }
        }
    }

    private mtd const decodePlanes(result: *Image, bytes: [..] const u8, kind: Kind, planeCount: u64) fail
    {
        let size = cast(u64, kind.width) * cast(u64, kind.height)
        var planes: Array!{u8}
        let runs = readRuns(bytes, ref planes, planeCount, size)

        // Three bytes per pixel without runs are interleaved.
        let raw = planeCount == 3 and
                  bytes.count == 3 * size and
                  (not runs.valid or runs.consumed != bytes.count)
        if not raw and not runs.valid
        {
            fail InvalidFormatError{"ICNS icon has damaged runs"}
        }

        if raw
        {
            Decoder.writePlanes(result, bytes, kind, planeCount, true)
        }
        else
        {
            Decoder.writePlanes(result, planes.toSlice(), kind, planeCount, false)
        }

        if planeCount == 3 and not (try .applyMask(result, kind))
        {
            discard try .applyMonoMask(result, kind)
        }
    }

    // Takes the opacity from the 8-bit mask of the same size. Returns false without one.
    private mtd const applyMask(result: *Image, kind: Kind)->bool fail
    {
        let mask = findMask(ref .masks, kind)
        if not mask
        {
            return false
        }

        let width = cast(u64, kind.width)
        try checkSize(mask.bytes, width * cast(u64, kind.height))
        for y in cast(u64, kind.height)
        {
            let source = mask.bytes[y * width until (y + 1) * width]
            let target = result.pixels[(cast(u64, kind.height) - 1 - y) * cast(u64, result.rowStride) until (cast(u64, kind.height) - y) * cast(u64, result.rowStride)]
            for x in width
            {
                target[4 * x + 3] = source[x]
            }
        }

        return true
    }

    // Takes the opacity from the one-bit mask of the same size. Returns false without one.
    private mtd const applyMonoMask(result: *Image, kind: Kind)->bool fail
    {
        let mask = findMask(ref .monoMasks, kind)
        if not mask
        {
            return false
        }

        let row  = cast(u64, kind.width) / 8
        let size = row * cast(u64, kind.height)
        try checkSize(mask.bytes, 2 * size)
        for y in kind.height
        {
            let source = mask.bytes[size + cast(u64, y) * row to]
            let target = result.pixels[cast(u64, kind.height - 1 - y) * cast(u64, result.rowStride) until cast(u64, kind.height - y) * cast(u64, result.rowStride)]
            for x in kind.width
            {
                target[4 * cast(u64, x) + 3] = PackedPixel.indexAt(source, 1, x) ? 255_u8 : 0_u8
            }
        }

        return true
    }
}

// Returns a color of the 256-color system palette, as red, green and blue bytes.
//
// A cube of six levels from white comes first, without its black. Ten levels each of red, green,
// blue and gray that the cube lacks follow, and black is last.
private func systemColor(index: u32)->u32
{
    const Ramp: [10] u32 = [0xEE, 0xDD, 0xBB, 0xAA, 0x88, 0x77, 0x55, 0x44, 0x22, 0x11]
    if index < 215
    {
        let red   = 255 - 51 * (index / 36)
        let green = 255 - 51 * (index / 6 % 6)
        let blue  = 255 - 51 * (index % 6)
        return (red << 16) | (green << 8) | blue
    }

    if index == 255
    {
        return 0
    }

    let level = Ramp[(index - 215) % 10]
    switch (index - 215) / 10
    {
    case 0: return level << 16
    case 1: return level << 8
    case 2: return level
    }

    return (level << 16) | (level << 8) | level
}

impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"ICNS - Apple Icon Image", ".icns"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        // The elements show the buffer, which this decoder must not keep.
        var reader: Decoder
        try reader.readElements(buffer)
        return try reader.decodeIcon(ref reader.icons[reader.representative()], options)
    }
}

impl IImageSetDecoder for Decoder
{
    mtd impl open(buffer: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
        where ends .icons
        where ends .masks
        where ends .monoMasks
        where .icons keeps buffer
        where .masks keeps buffer
        where .monoMasks keeps buffer
    {
        try .readElements(buffer)
        try options.checkFrameCount(.icons.count)
        var probeOptions = options
        probeOptions.decodePixels   = false
        probeOptions.decodeMetadata = false
        var result: #returntype
        result.representativeIndex = .representative()
        result.frames.reserve(.icons.count)
        for ref icon in .icons
        {
            let probe = try .decodeIcon(icon, probeOptions)
            result.frames.add({kind: ImageFrameKind.Variant, width: probe.width, height: probe.height, pixelFormat: probe.pixelFormat})
        }

        return result
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail
    {
        if index >= .icons.count
        {
            fail InvalidFormatError{"icon entry index is out of range"}
        }

        return try .decodeIcon(ref .icons[index], options)
    }
}
