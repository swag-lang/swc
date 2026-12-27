#global #[Swag.StrictSafety]

//! Format: Multiple-image Network Graphics.
//! Supported: Full-canvas PNG and JNG frames with simple MNG-LC framing, delays, looping and PNG palette inheritance.
//! Role: Indexes the animation envelope and passes embedded datastreams to the native decoders.
//

#global namespace Mng
#global private

using Swag, Core, Core.Errors

const Magic: [8] u8 = [0x8A, 'M', 'N', 'G', 13, 10, 26, 10]
const MainHeader    = 0x4D48_4452_u32
const MainEnd       = 0x4D45_4E44_u32
const ImageHeader   = 0x4948_4452_u32
const JngHeader     = 0x4A48_4452_u32
const ImageEnd      = 0x4945_4E44_u32
const Palette       = 0x504C_5445_u32
const Transparency  = 0x7452_4E53_u32
const Framing       = 0x4652_414D_u32
const Termination   = 0x5445_524D_u32
const Background    = 0x4241_434B_u32
const Definition    = 0x4445_4649_u32
const AnimationCtl  = 0x6163_544C_u32
const FrameCtl      = 0x6663_544C_u32
const FrameData     = 0x6664_4154_u32
const MaximumTick   = 0x7FFF_FFFF_u32

struct Frame
{
    stream:             [..] const u8
    jng:                bool
    palette:            maybe [..] const u8
    transparency:       maybe [..] const u8
    emptyPaletteOffset: u64
    delay:              u32
    resetBackground:    bool
}

struct Header
{
    width, height: s32
    ticks:         u32
    loopCount:     u32 = 1
    loopDelay:     u32
}

struct Index
{
    header: Header
    frames: Array!{Frame}
}

struct Controls
{
    mode:         u8  = 1
    defaultDelay: u32 = 1
    delay:        u32 = 1
    hasLayer:     bool
}

struct GlobalPalette
{
    palette:      maybe [..] const u8
    transparency: maybe [..] const u8
}

internal struct Decoder
{
    index: Index
}

struct Chunk
{
    kind: u32
    body: [..] const u8
    end:  u64
}

func readChunk(input: [..] const u8, offset: u64)->Chunk fail
{
    if input.count - offset < 12
    {
        fail InvalidFormatError{"MNG chunk header is truncated"}
    }

    let start  = input.buffer + offset
    let length = cast(u64, Math.readBigEndian!{u32}(start))
    if length > input.count - offset - 12
    {
        fail InvalidFormatError{"MNG chunk data is truncated"}
    }

    return {Math.readBigEndian!{u32}(start + 4), input[offset + 8 until offset + 8 + length], offset + length + 12}
}

func checkEnvelopeCrc(input: [..] const u8, offset: u64, chunk: *const Chunk) fail
{
    let checksumAt = chunk.end - 4
    if Hash.Crc32.compute(input[offset + 4 until checksumAt]) != Math.readBigEndian!{u32}(input.buffer + checksumAt)
    {
        fail InvalidFormatError{"MNG envelope checksum is invalid"}
    }
}

func readHeader(bytes: [..] const u8, body: *const Chunk)->Header fail
{
    if body.kind != MainHeader or body.body.count != 28
    {
        fail InvalidFormatError{"MNG needs a 28-byte main header"}
    }

    try checkEnvelopeCrc(bytes, 8, body)
    let width  = Math.readBigEndian!{u32}(body.body.buffer)
    let height = Math.readBigEndian!{u32}(body.body.buffer + 4)
    let ticks  = Math.readBigEndian!{u32}(body.body.buffer + 8)
    if not width or not height or width > Swag.S32.Max or height > Swag.S32.Max or ticks > MaximumTick
    {
        fail InvalidFormatError{"MNG canvas geometry or tick rate is invalid"}
    }

    return {width: cast(s32, width), height: cast(s32, height), ticks: ticks}
}

impl Controls
{
    mtd read(bytes: [..] const u8) fail
    {
        .hasLayer = false
        .delay    = .defaultDelay
        if not bytes.count
        {
            return
        }

        let mode = bytes[0]
        if mode > 4
        {
            fail InvalidFormatError{"MNG framing mode is invalid"}
        }

        if mode
        {
            .mode = mode
        }

        const Separator: [1] u8 = [0]
        let fields = Utf8.indexOfAny(bytes, Separator, 1)
        if fields == Swag.U64.Max
        {
            if bytes.count > 80
            {
                fail InvalidFormatError{"MNG subframe name is too long"}
            }

            return
        }

        if fields > 80 or bytes.count - fields < 5
        {
            fail InvalidFormatError{"MNG framing parameter flags are truncated"}
        }

        let change = bytes[fields + 1]
        if change > 2
        {
            fail InvalidFormatError{"MNG delay change flag is invalid"}
        }

        if bytes[fields + 2] or bytes[fields + 3] or bytes[fields + 4]
        {
            fail UnsupportedFormatError{"MNG frame timeout, clipping or synchronization is unsupported"}
        }

        let extra = change ? 4_u64 : 0_u64
        if bytes.count - fields != 5 + extra
        {
            fail InvalidFormatError{"MNG framing parameters have an invalid length"}
        }

        if change
        {
            let delay = Math.readBigEndian!{u32}(bytes.buffer + fields + 5)
            if delay > MaximumTick
            {
                fail InvalidFormatError{"MNG interframe delay is out of range"}
            }

            .delay = delay
            if change == 2
            {
                .defaultDelay = delay
            }
        }
    }
}

func readTermination(header: *Header, data: [..] const u8) fail
{
    if not data.count or data[0] > 3 or data.count != (data[0] == 3 ? 10 : 1)
    {
        fail InvalidFormatError{"MNG termination parameters are invalid"}
    }

    if data[0] != 3
    {
        return
    }

    let delay      = Math.readBigEndian!{u32}(data.buffer + 2)
    let iterations = Math.readBigEndian!{u32}(data.buffer + 6)
    if data[1] > 2 or delay > MaximumTick or not iterations or iterations > MaximumTick
    {
        fail InvalidFormatError{"MNG repeat delay or iteration count is invalid"}
    }

    header.loopCount = iterations == MaximumTick ? 0_u32 : iterations
    header.loopDelay = delay
}

func checkDefinition(data: [..] const u8, header: *const Header) fail
{
    if data.count != 2 and
       data.count != 3 and
       data.count != 4 and
       data.count != 12 and
       data.count != 28
    {
        fail InvalidFormatError{"MNG object definition has an invalid length"}
    }

    if data[0] or
       data[1] or
       (data.count >= 3 and data[2]) or
       (data.count >= 12 and (Math.readBigEndian!{u32}(data.buffer + 4) or Math.readBigEndian!{u32}(data.buffer + 8)))
    {
        fail UnsupportedFormatError{"MNG positioned or hidden objects are unsupported"}
    }

    if data.count == 28 and
       (Math.readBigEndian!{u32}(data.buffer + 12) or
        Math.readBigEndian!{u32}(data.buffer + 16) != cast(u32, header.width) or
        Math.readBigEndian!{u32}(data.buffer + 20) or
        Math.readBigEndian!{u32}(data.buffer + 24) != cast(u32, header.height))
    {
        fail UnsupportedFormatError{"MNG clipped objects are unsupported"}
    }
}

func readFrame(bytes: [..] const u8, offset: u64, first: Chunk, header: *const Header, globalPalette: *const GlobalPalette)->Frame fail
{
    let jng = first.kind == JngHeader
    if first.body.count != (jng ? 16 : 13)
    {
        fail InvalidFormatError{"MNG embedded image header has an invalid size"}
    }

    if Math.readBigEndian!{u32}(first.body.buffer) != cast(u32, header.width) or
       Math.readBigEndian!{u32}(first.body.buffer + 4) != cast(u32, header.height)
    {
        fail UnsupportedFormatError{"MNG embedded image does not cover its canvas"}
    }

    var result = Frame{stream: bytes[offset to], jng: jng}
    var cursor = first.end
    var hasLocalTransparency: bool
    while true
    {
        let chunk = try readChunk(bytes, cursor)
        switch chunk.kind
        {
        case ImageEnd:
            if chunk.body.count
            {
                fail InvalidFormatError{"MNG embedded image end chunk has extra data"}
            }

            result.stream = bytes[offset until chunk.end]
            if result.emptyPaletteOffset and not hasLocalTransparency
            {
                result.transparency = globalPalette.transparency
            }

            return result

        case Palette:
            if not jng and not chunk.body.count
            {
                if result.emptyPaletteOffset or not globalPalette.palette
                {
                    fail InvalidFormatError{"MNG embedded PNG cannot inherit a global palette"}
                }

                try checkEnvelopeCrc(bytes, cursor, ref chunk)
                result.emptyPaletteOffset = cursor - offset
                result.palette = globalPalette.palette
            }

        case Transparency:
            hasLocalTransparency = true

        case MainEnd, ImageHeader, JngHeader:
            fail InvalidFormatError{"MNG embedded image has no end chunk"}

        case AnimationCtl, FrameCtl, FrameData:
            fail UnsupportedFormatError{"APNG controls inside an MNG frame are unsupported"}
        }

        cursor = chunk.end
    }
}

impl Frame
{
    mtd const decode(options: DecodeOptions)->Image fail
    {
        if .jng
        {
            return try Jng.decodeDatastream(.stream, options)
        }

        if not .emptyPaletteOffset
        {
            return try Png.decodeDatastream(.stream, options)
        }

        let palette = unwrap .palette
        let alpha   = .transparency
        let at      = .emptyPaletteOffset
        var stream: Array!{u8}
        stream.reserve(.stream.count - 12 + palette.count + alpha.count)
        stream.add(.stream[until at])
        stream.add(palette)
        if alpha
        {
            stream.add(alpha)
        }

        stream.add(.stream[at + 12 to])
        return try Png.decodeDatastream(stream.toSlice(), options)
    }
}

func readIndex(bytes: [..] const u8, options: DecodeOptions)->Index fail
{
    if bytes.count < 8 or not Slice.equals(bytes[until 8], Magic)
    {
        fail InvalidFormatError{"MNG signature is invalid"}
    }

    let main = try readChunk(bytes, 8)
    var result: Index
    result.header = try readHeader(bytes, ref main)
    var controls: Controls
    var palette:  GlobalPalette
    var cursor = main.end
    while true
    {
        let chunk = try readChunk(bytes, cursor)
        if chunk.kind == ImageHeader or chunk.kind == JngHeader
        {
            if (controls.mode == 2 or controls.mode == 4) and controls.hasLayer
            {
                fail UnsupportedFormatError{"MNG subframes containing several image layers are unsupported"}
            }

            if result.frames.count and not result.frames[result.frames.count - 1].delay
            {
                fail UnsupportedFormatError{"MNG zero-delay layer groups are unsupported"}
            }

            try options.checkFrameCount(result.frames.count + 1)
            var frame = try readFrame(bytes, cursor, chunk, ref result.header, ref palette)
            frame.delay = controls.delay
            frame.resetBackground = controls.mode >= 3
            cursor      += frame.stream.count
            result.frames.add(frame)
            controls.hasLayer = true
            controls.delay    = controls.defaultDelay
            continue
        }

        try checkEnvelopeCrc(bytes, cursor, ref chunk)
        switch chunk.kind
        {
        case MainEnd:
            if chunk.body.count or chunk.end != bytes.count or result.frames.isEmpty()
            {
                fail InvalidFormatError{"MNG end chunk or image count is invalid"}
            }

            if controls.mode == 4 and not controls.hasLayer
            {
                fail UnsupportedFormatError{"MNG background-only subframes are unsupported"}
            }

            if result.frames.count > 1 and not result.header.ticks
            {
                fail InvalidFormatError{"MNG animation requires a nonzero tick rate"}
            }

            return #move result

        case Framing:
            if controls.mode == 4 and not controls.hasLayer
            {
                fail UnsupportedFormatError{"MNG background-only subframes are unsupported"}
            }

            try controls.read(chunk.body)

        case Termination:
            if cursor != main.end
            {
                fail UnsupportedFormatError{"MNG termination must precede all animation frames"}
            }

            try readTermination(ref result.header, chunk.body)

        case Background:
            if chunk.body.count != 6 and
               chunk.body.count != 7 and
               chunk.body.count != 9 and
               chunk.body.count != 10
            {
                fail InvalidFormatError{"MNG background chunk has an invalid size"}
            }

            if chunk.body.count > 7 or (chunk.body.count == 7 and chunk.body[6])
            {
                fail UnsupportedFormatError{"MNG mandatory background or background objects are unsupported"}
            }

        case Definition:
            try checkDefinition(chunk.body, ref result.header)

        case Palette:
            if not chunk.body.count or chunk.body.count > 768 or chunk.body.count % 3
            {
                fail InvalidFormatError{"MNG global palette has an invalid size"}
            }

            palette.palette = bytes[cursor until chunk.end]

        case Transparency:
            if chunk.body.count > 256 or not palette.palette
            {
                fail InvalidFormatError{"MNG global transparency has no valid palette"}
            }

            palette.transparency = chunk.body.count ? bytes[cursor until chunk.end] : null

        default:
            if not (chunk.kind & 0x2000_0000)
            {
                fail UnsupportedFormatError{"MNG contains an unsupported control or image type"}
            }
        }

        cursor = chunk.end
    }
}

impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"MNG - Multiple-image Network Graphics", ".mng"}

    mtd impl decode(bytes: [..] const u8, options: DecodeOptions)->Image fail
    {
        let index = try readIndex(bytes, options)
        return try index.frames[0].decode(options)
    }
}

impl IImageSetDecoder for Decoder
{
    mtd impl open(buffer: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
        where .index keeps buffer
        where ends .index
    {
        var index    = try readIndex(buffer, options)
        let count    = index.frames.count
        let animated = count > 1
        let header   = index.header
        var result: ImageSetInfo
        result.loopCount = header.loopCount
        if animated
        {
            result.canvasWidth  = header.width
            result.canvasHeight = header.height
        }

        var probeOptions = options
        probeOptions.decodePixels   = false
        probeOptions.decodeMetadata = false
        result.frames.reserve(count)
        for i in count
        {
            let frame       = ref index.frames[i]
            let description = try frame.decode(probeOptions)
            let final       = i + 1 == count
            var ticks       = frame.delay
            if final and header.loopCount != 1 and header.loopDelay
            {
                ticks = header.loopDelay
            }

            let seconds = animated ? cast(f64, ticks) / cast(f64, header.ticks) : 0.0
            let dispose = not final and index.frames[i + 1].resetBackground
            result.frames.add(ImageFrameInfo{
                kind: animated ? .Animation : .Still,
                width: header.width,
                height: header.height,
                pixelFormat: description.pixelFormat,
                durationSeconds: seconds,
                disposal: dispose ? .Background : .Keep,
                blend: .Over})
        }

        .index = #move index
        return #move result
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail
    {
        if index >= .index.frames.count
        {
            fail InvalidFormatError{"MNG frame index is out of range"}
        }

        return try .index.frames[index].decode(options)
    }
}
