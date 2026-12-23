//! Format: Coded pictures inside the essence of a Material Exchange Format (MXF) file.
//! Supported: MPEG-1, MPEG-2 (SMPTE ST 381-1), H.264 byte streams (SMPTE ST 381-3), VC-3 (SMPTE ST 2019-4) and ProRes (SMPTE RDD 44) pictures, wrapped by frame, by field or by clip.
//! Not supported: DV, HDCAM, uncompressed, JPEG 2000, MPEG-4 Part 2 and other pictures, and H.264 that keeps its parameter sets out of the stream.
//! Role: This file finds the coded pictures of a track and gives each one its edit unit.
//
#global namespace Mxf
#global internal

using Core, Core.Errors

// Mapping kinds, byte 14 of the label of an essence container, SMPTE RP 224.
private const DvMapping           = 0x02_u8
private const D11Mapping          = 0x03_u8
private const MpegMapping         = 0x04_u8
private const UncompressedMapping = 0x05_u8
private const Jpeg2000Mapping     = 0x0C_u8
private const AvcUnitMapping      = 0x0F_u8
private const AvcMapping          = 0x10_u8
private const Vc1Mapping          = 0x12_u8

// Pictures of a track in the order they are stored.
private struct FoundPicture
{
    offset: u64
    size:   u64
    unit:   u64
}

#[Swag.NoCopy]
struct TrackPictures
{
    kind:   PictureKind
    layout: MpegPs.StreamLayout     // Where the bytes of a stream with start codes lie in the file.
    stream: ByteSource     // That stream, on its own.
    video:  TimedPictures
}

// Tells which codec the pictures of `track` use, or gives its name when it has no decoder here.
func identifyPictures(source: *ByteSource, track: *const EssenceTrack)->{ kind: PictureKind, unsupported: String } fail
{
    const HeadSize = 64_u64
    let first = track.elements[0]
    try source.seek(first.offset)
    let count = Math.min(first.size, HeadSize)
    let bytes = (try source.peek(count))[until count]
    if Dnxhd.startsUnit(bytes)
    {
        return {.Dnxhd, {}}
    }

    if bytes.count >= 8 and Utf8.startsWith(bytes[4 to], "icpf")
    {
        return {.ProRes, {}}
    }

    // The label tells the codecs with start codes apart, SMPTE RP 224.
    let mapping = track.containerByte(13)
    var coding: [16] u8
    if track.description
    {
        coding = track.description.coding
    }

    let isMpeg4 = coding[8] == 4 and
                  coding[9] == 1 and
                  coding[10] == 2 and
                  coding[11] == 2 and
                  coding[12] == 1 and
                  coding[13] == 0x20
    if not isMpeg4 and mapping != Vc1Mapping and mapping != AvcUnitMapping
    {
        for at in bytes.count - Math.min(bytes.count, 3) where bytes[at] == 0 and bytes[at + 1] == 0 and bytes[at + 2] == 1
        {
            const Sequence = 0xB3_u8
            let code = bytes[at + 3]
            if code == Sequence
            {
                return {.Mpeg2, {}}
            }

            // A sequence parameter set or a delimiter.
            if mapping == AvcMapping or (not (code & 0x80) and ((code & 0x1F) == 7 or (code & 0x1F) == 9))
            {
                return {.Avc, {}}
            }
        }
    }

    if isMpeg4
    {
        return {.Avc, String.from("MPEG-4 Part 2")}
    }

    // Some writers name the coding alone.
    if coding[8] == 4 and coding[9] == 1 and coding[10] == 2 and coding[11] == 1
    {
        return {.Avc, String.from("uncompressed")}
    }

    switch mapping
    {
    case DvMapping:           return {.Avc, String.from("DV")}
    case D11Mapping:          return {.Avc, String.from("HDCAM")}
    case MpegMapping:         return {.Avc, String.from("MPEG")}
    case UncompressedMapping: return {.Avc, String.from("uncompressed")}
    case Jpeg2000Mapping:     return {.Avc, String.from("JPEG 2000")}
    case AvcUnitMapping:      return {.Avc, String.from("H.264 without start codes")}
    case Vc1Mapping:          return {.Avc, String.from("VC-1")}
    default:                  return {.Avc, Format.toString("unknown (%)", mapping)}
    }
}

impl TrackPictures
{
    // Finds the pictures of `track`, whose edit rate is `rate`, and opens the decoder.
    //
    // These pictures must stay where they are from then on.
    mtd open(source: *ByteSource, track: *const EssenceTrack, rate: FrameRate, info: *StreamInfo) fail
    {
        switch .kind
        {
        case .Dnxhd, .ProRes:
            try .openFrames(source, track, rate)
            try .video.describe(rate.numerator(), rate, info)

        case .Mpeg2:
            var parser: MpegTs.Mpeg2Parser
            try .openStream(source, track, rate, ref parser, hasUnits: true)
            try .video.describe(rate.numerator(), rate, info)

        default:

            // An edit unit is a field when each one is wrapped on its own, ST 381-3 clause 7.3.
            const WrapsFields = 9_u8
            let hasFields = track.containerByte(15) == WrapsFields
            let actual    = hasFields ? try FrameRate.create(rate.numerator(), rate.denominator() * 2) : rate
            var parser: MpegTs.AvcParser
            try .openStream(source, track, actual, ref parser, hasUnits: not hasFields)
            try .video.describe(actual.numerator(), actual, info)
        }
    }

    // Returns what the pictures are read from.
    mtd activeSource(source: *ByteSource)->*ByteSource => .layout.count ? ref .stream : source

    private mtd openFrames(source: *ByteSource, track: *const EssenceTrack, rate: FrameRate) fail
    {
        var frames: Array!{SampleEntry}
        var found:  Array!{FoundPicture}
        var unitSize = 0_u64
        for element in track.elements
        {
            let first = found.count
            if .kind == .ProRes
            {
                try findProResFrames(source, element, ref found)
            }
            else
            {
                try findDnxhdFrames(source, element, ref found, ref unitSize)
            }

            // The pictures of a clip follow one another.
            if found.count != first + 1 or track.elements.count == 1
            {
                for index in first until found.count
                {
                    found[index].unit = index ? found[index - 1].unit + 1 : 0
                }
            }
        }

        for picture in found where picture.unit >= track.origin
        {
            frames.add({
                offset: picture.offset,
                size: picture.size,
                presentationTime: cast(s64, picture.unit - track.origin) * rate.denominator(),
                isSync: true})
        }

        if frames.isEmpty()
        {
            fail InvalidFormatError{"MXF picture track has no whole picture"}
        }

        var setup: Array!{u8}
        try Mp4.readFrameSetup(source, frames.toSlice(), .kind == .ProRes ? ProRes.MaxSetupSize : Dnxhd.MaxSetupSize, ref setup)
        try .video.video.open(.kind, setup.toSlice(), frames.toSlice(), [])
    }

    private mtd openStream(source: *ByteSource, track: *const EssenceTrack, rate: FrameRate, parser: MpegTs.IPictureParser, hasUnits: bool) fail
    {
        var index: MpegTs.PictureIndex
        index.parser = parser

        // Only essence wrapped by frame tells the edit unit of a picture.
        const ClipWrapped = 6_u8
        let isPlaced = hasUnits and track.elementType() != ClipWrapped and track.elements.count > 1
        for element in track.elements
        {
            if isPlaced
            {
                index.addTime({0, cast(s64, element.unit)})
            }

            .layout.append({offset: element.offset, size: element.size})
            try index.acceptStored(source, element.offset, element.size)
        }

        try index.interrupt(track.isCut)
        if not index.finish()
        {
            fail UnsupportedFormatError{"MXF picture track has no picture that decodes on its own after its parameter sets"}
        }

        index.placeInSlots()
        for ref frame in index.frames where frame.presentationTime != NoDisplaySampleTime
        {
            // What precedes the start of the track only helps to decode what follows.
            let unit = frame.presentationTime - cast(s64, track.origin)
            frame.presentationTime = unit < 0 ? NoDisplaySampleTime : unit * rate.denominator()
        }

        .stream = try source.openLayout(ref .layout, .ReadWrite | .Delete)
        try index.openStream(ref .video.video)
    }
}

private func checkFrameCount(found: *Array!{FoundPicture}) fail
{
    const MaxFrames = 1 << 23_u64
    if found.count == MaxFrames
    {
        fail UnsupportedFormatError{"MXF picture track exceeds 8388608 pictures"}
    }
}

// Lists the frames of an element, each of which starts with its size.
private func findProResFrames(source: *ByteSource, element: Element, found: *Array!{FoundPicture}) fail
{
    const HeadSize = 8_u64
    let end = element.offset + element.size
    var at  = element.offset
    while at + HeadSize <= end
    {
        try source.seek(at)
        let bytes = try source.peek(HeadSize)
        let size  = cast(u64, Math.make32(bytes[0], bytes[1], bytes[2], bytes[3]))
        if not Utf8.startsWith(bytes[4 to], "icpf") or size <= HeadSize or size > end - at
        {
            break
        }

        try checkFrameCount(found)
        found.add({at, size, element.unit})
        at += size
    }
}

// Lists the frames of an element. `unitSize` is the size of the last coding unit.
private func findDnxhdFrames(source: *ByteSource, element: Element, found: *Array!{FoundPicture}, unitSize: *u64) fail
{
    let end = element.offset + element.size
    var at  = element.offset
    while end - at > Dnxhd.MaxSetupSize
    {
        try source.seek(at)
        var header: Dnxhd.FrameHeader
        var damage: Swag.Error
        catch header.read(try source.peek(Dnxhd.MaxSetupSize)) into damage
        if not damage.isEmpty()
        {
            break
        }

        let start = at
        for header.profile.isField ? 2 : 1
        {
            deref unitSize = try dnxhdUnitSize(source, at, end, deref unitSize)
            at += deref unitSize
            if at == end
            {
                break
            }
        }

        if at == start
        {
            break
        }

        try checkFrameCount(found)
        found.add({start, at - start, element.unit})
    }
}

// Returns the size of the coding unit at `start`, or zero when it is cut. Units normally all have the
// size `expected`; the others are found by the signature at their end, ST 2019-1 clause 9.1.
private func dnxhdUnitSize(source: *ByteSource, start, end, expected: u64)->u64 fail
{
    const Signature   = 0x600D_C0DE_u32
    const MaxUnitSize = 256 * 1024 * 1024_u64

    func endsAt(source: *ByteSource, position, end: u64)->bool fail
    {
        const NextSize = 5_u64
        try source.seek(position - 4)
        if try source.readBigEndian!{u32}() != Signature
        {
            return false
        }

        return position == end or (end - position >= NextSize and Dnxhd.startsUnit(try source.peek(NextSize)))
    }

    if expected and expected <= end - start and try endsAt(source, start + expected, end)
    {
        return expected
    }

    let limit = Math.min(end, start + MaxUnitSize)
    var at    = start + Dnxhd.MaxSetupSize
    while at + 4 <= limit
    {
        try source.seek(at)
        let bytes = try source.peek(4)
        var next  = 0_u64
        while next + 4 <= bytes.count and
              (bytes[next] != 0x60 or
               bytes[next + 1] != 0x0D or
               bytes[next + 2] != 0xC0 or
               bytes[next + 3] != 0xDE)
        {
            next += 1
        }

        let isFound = next + 4 <= bytes.count
        at += next
        if not isFound
        {
            continue
        }

        if at + 4 <= limit and try endsAt(source, at + 4, end)
        {
            return at + 4 - start
        }

        at += 1
    }

    return 0
}
