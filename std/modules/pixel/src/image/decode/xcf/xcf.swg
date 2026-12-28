//! GIMP XCF layers and visible raster projection.
//! Supports integer and floating-point RGB and grayscale, indexed images, layer offsets and masks.
#global namespace Xcf
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors

internal struct Decoder {}

internal enum Compression: u8
{
    Raw
    Rle
    Zlib
}

internal struct Input
{
    bytes: [..] const u8
    at:    u64
}

internal enum SampleEncoding: u32
{
    Unsigned
    Half
    Float
}

internal struct Layout
{
    width, height:  s32
    compression:    Compression    = .Raw
    linearSamples:  bool
    sampleBytes:    u64            = 1
    sampleEncoding: SampleEncoding = .Unsigned
    offsetBytes:    u64
    hasEffectList:  bool
    layerTable:     u64
    colors:         u32
    palette:        [256] [3] u8
}

internal struct Layer
{
    width, height: s32
    x, y:          s32
    kind:          u32
    mode:          u32
    compSpace:     s32
    blendSpace:    s32
    compMode:      s32
    opacity:       f32  = 1
    visible:       bool = true
    applyMask:     bool = true
    showMask:      bool
    hasFloatAlpha: bool
    hasEffects:    bool
    lockPosition:  bool
    lockAlpha:     bool
    group:         bool
    #[Swag.View]
    itemPath:        maybe [..] const u8
    depth:           u64
    sibling:         u32
    subtreeEnd:      u64
    fileOffset:      u64
    floatingTarget:  u64
    floating:        u64     // One more than the index of the floating selection on this layer, or zero.
    floatingMask:    bool
    selection:       u64
    selectionLinear: bool
    linearMask:      bool
    hierarchy:       u64
    mask:            u64
}

#[Swag.Inline]
internal func read16(source: [..] const u8, offset: u64 = 0)->u32 => Math.readBigEndian!{u16}(source, offset)

#[Swag.Inline]
internal func read32(source: [..] const u8, offset: u64 = 0)->u32 => Math.readBigEndian!{u32}(source, offset)

internal impl Input
{
    #[Swag.Inline]
    mtd take(count: u64)->[..] const u8 fail
        where result from .bytes
    {
        if count > .bytes.count - .at
        {
            fail InvalidFormatError{"XCF data ends inside a record"}
        }

        let output = .bytes[.at until .at + count]
        .at += count
        return output
    }

    mtd word()->u32 fail => read32(try .take(4))

    mtd offset(width: u64)->u64 fail
    {
        let src   = try .take(width)
        let value = width == 4 ? cast(u64, read32(src)) : (cast(u64, read32(src)) << 32) | read32(src, 4)
        if value and value >= .bytes.count
        {
            fail InvalidFormatError{"XCF offset is outside the file"}
        }

        return value
    }

    mtd prop()->struct { kind: u32, data: [..] const u8 } fail
    {
        let pair  = try .take(8)
        let kind  = read32(pair)
        let count = cast(u64, read32(pair, 4))
        if not kind and count
        {
            fail InvalidFormatError{"XCF property list terminator has a payload"}
        }

        return {kind, try .take(count)}
    }

    mtd skipName() fail
    {
        let size = try .word()
        discard try .take(size)
    }
}

private func propertyWord(bytes: [..] const u8)->u32 fail
{
    if bytes.count < 4
    {
        fail InvalidFormatError{"XCF property is shorter than its value"}
    }

    return read32(bytes)
}

private func dimension(size: u32)->s32 fail
{
    if not size or size > Swag.S32.Max
    {
        fail InvalidFormatError{"XCF dimensions are invalid"}
    }

    return cast(s32, size)
}

private func readVersion(header: [..] const u8)->u32 fail
{
    if cast(string, header[until 9]) != "gimp xcf " or header[13] != 0
    {
        fail InvalidFormatError{"XCF signature is invalid"}
    }

    if cast(string, header[9 until 13]) == "file"
    {
        return 0
    }

    if header[9] != 'v'
    {
        fail InvalidFormatError{"XCF version is invalid"}
    }

    var result: u32
    for index in 10 until 13
    {
        let digit = header[index]
        if digit < '0' or digit > '9'
        {
            fail InvalidFormatError{"XCF version is invalid"}
        }

        result = result * 10 + digit - '0'
    }

    return result
}

internal impl Layout
{
    mtd const outputFormat()->PixelFormat
    {
        if .sampleBytes == 1
        {
            return .RGBA8
        }

        return .sampleBytes == 2 and .sampleEncoding == .Unsigned ? .RGBA16 : .RGBAF32
    }

    // Images are composed in linear light when their output holds it.
    mtd const outputEncoding()->ColorEncoding => .outputFormat().isFloat() ? .Linear : .Unspecified

    func read(bytes: [..] const u8)->Layout fail
    {
        var input: Input = {bytes: bytes}
        let header       = try input.take(26)
        let version      = try readVersion(header)
        if version > 23 or read32(header, 22) > 2
        {
            fail UnsupportedFormatError{"unsupported XCF version or base color model"}
        }

        var result: Layout
        result.width         = try dimension(read32(header, 14))
        result.height        = try dimension(read32(header, 18))
        result.offsetBytes   = version >= 11 ? 8 : 4
        result.hasEffectList = version >= 20
        if version >= 4
        {
            let precision = try input.word()
            if version == 4 ? precision != 0 : (precision != 100 and precision != 150 and precision != 175)
            {
                if version < 12 or read32(header, 22) == 2
                {
                    fail UnsupportedFormatError{"unsupported XCF channel precision"}
                }

                switch precision
                {
                case 200, 250, 275:
                    result.sampleBytes = 2

                case 300, 350, 375:
                    result.sampleBytes = 4

                case 500, 550, 575:
                    result.sampleBytes    = 2
                    result.sampleEncoding = .Half

                case 600, 650, 675:
                    result.sampleBytes    = 4
                    result.sampleEncoding = .Float

                default:
                    fail UnsupportedFormatError{"unsupported XCF channel precision"}
                }
            }

            result.linearSamples = precision == 100 or
                                   precision == 200 or
                                   precision == 300 or
                                   precision == 500 or
                                   precision == 600
        }

        let outputBytes = cast(u64, result.outputFormat().bitsPerPixel()) / 8
        if cast(u64, result.width) > Swag.S32.Max / outputBytes
        {
            fail UnsupportedFormatError{"XCF canvas row exceeds the packed image limit"}
        }

        while true
        {
            let property = try input.prop()
            if not property.kind
            {
                break
            }

            switch property.kind
            {
            case 1:
                let size = try propertyWord(property.data)
                if not size or size > 256 or size > (property.data.count - 4) / 3
                {
                    fail InvalidFormatError{"XCF colormap is truncated or oversized"}
                }

                result.colors = size
                Slice.copy(Slice.asMutableBytes(result.palette)[until size * 3], property.data[4 until 4 + size * 3])

            case 17:
                if property.data.count != 1 or property.data[0] > 2
                {
                    fail UnsupportedFormatError{"unsupported XCF tile compression"}
                }

                const Kinds: [3] Compression = [.Raw, .Rle, .Zlib]
                result.compression = Kinds[property.data[0]]
            }
        }

        result.layerTable = input.at
        return result
    }
}

private impl Layer
{
    func read(bytes: [..] const u8, offset: u64, layout: *const Layout)->Layer fail
    {
        var input:  Input = {bytes, offset}
        var result: Layer = {fileOffset: offset}
        result.width  = try dimension(try input.word())
        result.height = try dimension(try input.word())
        result.kind   = try input.word()
        try input.skipName()
        while true
        {
            let property = try input.prop()
            if not property.kind
            {
                break
            }

            switch property.kind
            {
            case 5:
                if property.data.count != layout.offsetBytes or result.floatingTarget
                {
                    fail InvalidFormatError{"invalid XCF floating selection property"}
                }

                let data = property.data
                result.floatingTarget = layout.offsetBytes == 4 ? cast(u64, read32(data)) : (cast(u64, read32(data)) << 32) | read32(data, 4)
                if not result.floatingTarget or result.floatingTarget >= bytes.count
                {
                    fail InvalidFormatError{"XCF floating selection has an invalid target offset"}
                }

            case 10:
                result.lockAlpha = (try propertyWord(property.data)) != 0

            case 32:
                result.lockPosition = (try propertyWord(property.data)) != 0

            case 29:
                result.group = true

            case 30:
                if property.data.count < 4 or property.data.count % 4 or property.data.count > 65 * 4
                {
                    fail InvalidFormatError{"invalid XCF layer path"}
                }

                result.itemPath = property.data

            case 6:
                if not result.hasFloatAlpha
                {
                    result.opacity = cast(f32, Math.min(try propertyWord(property.data), 255)) / 255.0
                }

            case 7:
                result.mode = try propertyWord(property.data)

            case 8:
                result.visible = (try propertyWord(property.data)) != 0

            case 11:
                result.applyMask = (try propertyWord(property.data)) != 0

            case 13:
                result.showMask = (try propertyWord(property.data)) != 0

            case 15:
                if property.data.count < 8
                {
                    fail InvalidFormatError{"XCF layer offsets are truncated"}
                }

                result.x = cast #bit(s32, read32(property.data))
                result.y = cast #bit(s32, read32(property.data, 4))

            case 33:
                result.opacity = cast #bit(f32, try propertyWord(property.data))
                if not (result.opacity >= 0 and result.opacity <= 1)
                {
                    fail InvalidFormatError{"XCF layer opacity is outside the usable range"}
                }

                result.hasFloatAlpha = true

            case 35:
                result.compMode = cast #bit(s32, try propertyWord(property.data))

            case 36:
                result.compSpace = cast #bit(s32, try propertyWord(property.data))

            case 37:
                result.blendSpace = cast #bit(s32, try propertyWord(property.data))
            }
        }

        result.hierarchy = try input.offset(layout.offsetBytes)
        result.mask      = try input.offset(layout.offsetBytes)
        if layout.hasEffectList
        {
            result.hasEffects = (try input.offset(layout.offsetBytes)) != 0
        }

        return result
    }
}

// The layer directory is depth-first; item paths record child positions in that tree.
private func linkLayerGroups(layers: *Array!{Layer}) fail
{
    var parents:    [65] u64
    var childIndex: [66] u32
    var active:     u64
    for i in layers.count
    {
        let path  = layers[i].itemPath
        let depth = path ? path.count / 4 - 1 : 0_u64
        while active > depth
        {
            layers[parents[active - 1]].subtreeEnd = i
            childIndex[active] = 0
            active -= 1
        }

        if active != depth or (depth and not layers[parents[depth - 1]].group)
        {
            fail InvalidFormatError{"XCF layer path does not follow a parent group"}
        }

        if path
        {
            for ancestor in depth
            {
                if read32(path, ancestor * 4) != layers[parents[ancestor]].sibling
                {
                    fail InvalidFormatError{"XCF layer path references a different parent"}
                }
            }

            if read32(path, depth * 4) != childIndex[depth]
            {
                fail InvalidFormatError{"XCF layer path is out of group order"}
            }
        }

        layers[i].depth   = depth
        layers[i].sibling = childIndex[depth]
        childIndex[depth] += 1
        parents[active]   = i
        active += 1
    }

    while active
    {
        layers[parents[active - 1]].subtreeEnd = layers.count
        active -= 1
    }
}

private func linkFloatingSelection(directory: Input, layers: [..] Layer, layout: *const Layout) fail
{
    var floating: u64     // One more than an index.
    for ref layer, index in layers
    {
        if layer.floatingTarget
        {
            if floating or layer.group or layer.mask
            {
                fail InvalidFormatError{"invalid XCF floating selection layer"}
            }

            floating = index + 1
        }
    }

    if not floating
    {
        return
    }

    let source   = ref layers[floating - 1]
    var channels = directory
    while true
    {
        let offset = try channels.offset(layout.offsetBytes)
        if not offset
        {
            break
        }

        var channel: Input = {directory.bytes, offset}
        discard try channel.take(8)
        try channel.skipName()
        while true
        {
            let property = try channel.prop()
            if not property.kind
            {
                break
            }

            if property.kind == 4
            {
                if source.selection
                {
                    fail InvalidFormatError{"XCF has more than one selection channel"}
                }

                source.selection       = offset
                source.selectionLinear = layout.linearSamples
            }
        }
    }

    for ref layer, index in layers
    {
        if layer.fileOffset == source.floatingTarget
        {
            if index == floating - 1 or layer.group
            {
                fail InvalidFormatError{"invalid XCF floating selection target"}
            }

            if layer.lockAlpha
            {
                fail UnsupportedFormatError{"floating XCF layers on locked alpha are unsupported"}
            }

            layer.floating = floating
            return
        }
    }

    for ref layer in layers
    {
        if layer.mask == source.floatingTarget
        {
            if source.kind != 3
            {
                fail InvalidFormatError{"a floating XCF mask requires grayscale and alpha"}
            }

            layer.floating     = floating
            layer.floatingMask = true
            return
        }
    }

    fail UnsupportedFormatError{"floating XCF layers on auxiliary channels are unsupported"}
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"XCF - GIMP Image", ".xcf"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        let layout = try Layout.read(buffer)
        try options.checkImage(layout.width, layout.height, layout.outputFormat())
        if not options.decodePixels
        {
            var described = Image.describe(layout.width, layout.height, layout.outputFormat())
            described.setColorEncoding(layout.outputEncoding())
            return described
        }

        var directory: Input = {buffer, layout.layerTable}
        var layers:    Array!{Layer}
        while true
        {
            let offset = try directory.offset(layout.offsetBytes)
            if not offset
            {
                break
            }

            try options.checkFrameCount(layers.count + 1)
            let layer = try Layer.read(buffer, offset, ref layout)
            layers.add(layer)
        }

        try linkLayerGroups(ref layers)
        try linkFloatingSelection(directory, layers.toSlice(), ref layout)
        return try render(buffer, ref layout, layers.toSlice(), options)
    }
}
