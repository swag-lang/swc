//! Format: Coded pictures inside the essence of a Material Exchange Format (MXF) file.
//! Supported: MPEG-1, MPEG-2 (SMPTE ST 381-1), H.264 byte streams (SMPTE ST 381-3), VC-3 (SMPTE ST 2019-4), ProRes (SMPTE RDD 44) and VC-1 (SMPTE ST 2037) pictures, wrapped by frame, by field or by clip, and MPEG-4 Part 2 pictures wrapped in any way.
//! Not supported: DV, HDCAM, uncompressed, JPEG 2000 and other pictures, simple and main profile VC-1 pictures of a clip without an index table, and H.264 that keeps its parameter sets out of the stream.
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
    isBare: bool           // The pictures have no start codes: every element holds one, as with VC-1 below the advanced profile.
    layout: MpegPs.StreamLayout     // Where the bytes of a stream with start codes lie in the file.
    coded:  ByteSource     // That stream, on its own.
}

// Tells which codec the pictures of `track` use, or gives its name when it has no decoder here. `isBare` is that of
// [[TrackPictures]].
func identifyPictures(source: *ByteSource, track: *const EssenceTrack)->struct { kind: PictureKind, unsupported: String, isBare: bool } fail
{
    const HeadSize = 64_u64
    let first = track.elements[0]
    try source.seek(first.offset)
    let count = Math.min(first.size, HeadSize)
    let bytes = (try source.peek(count))[until count]
    if Dnxhd.startsUnit(bytes)
    {
        return {.Dnxhd, {}, false}
    }

    if bytes.count >= 8 and Utf8.startsWith(bytes[4 to], "icpf")
    {
        return {.ProRes, {}, false}
    }

    // A sequence header comes before the first picture, and the other profiles have no start codes.
    if track.containerByte(13) == Vc1Mapping and bytes.count >= 4
    {
        let isAdvanced = bytes[0] == 0 and bytes[1] == 0 and bytes[2] == 1 and bytes[3] == Vc1.CodeSequence
        if isAdvanced
        {
            return {.Vc1, {}, false}
        }

        // The metadata of SMPTE ST 421 annex J starts with the profile, table 263.
        const ProfileSimple = 0_u8
        const ProfileMain   = 4_u8
        let description = track.description
        if description and not description.vc1Setup.isEmpty()
        {
            let profile = description.vc1Setup[Vc1DecoderSetupAt] >> 4
            if profile == ProfileSimple or profile == ProfileMain
            {
                return {.Vc1, {}, true}
            }
        }

        return {.Vc1, String.from("VC-1"), false}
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
    if not isMpeg4 and mapping != AvcUnitMapping
    {
        for at in bytes.count - Math.min(bytes.count, 3) where bytes[at] == 0 and bytes[at + 1] == 0 and bytes[at + 2] == 1
        {
            const Sequence = 0xB3_u8
            let code = bytes[at + 3]
            if code == Sequence
            {
                return {.Mpeg2, {}, false}
            }

            // A sequence parameter set or a delimiter.
            if mapping == AvcMapping or (not (code & 0x80) and ((code & 0x1F) == 7 or (code & 0x1F) == 9))
            {
                return {.Avc, {}, false}
            }
        }
    }

    if isMpeg4
    {
        return {.Mpeg4, {}, false}
    }

    // Some writers name the coding alone.
    if coding[8] == 4 and coding[9] == 1 and coding[10] == 2 and coding[11] == 1
    {
        return {.Avc, String.from("uncompressed"), false}
    }

    switch mapping
    {
    case DvMapping:           return {.Avc, String.from("DV"), false}
    case D11Mapping:          return {.Avc, String.from("HDCAM"), false}
    case MpegMapping:         return {.Avc, String.from("MPEG"), false}
    case UncompressedMapping: return {.Avc, String.from("uncompressed"), false}
    case Jpeg2000Mapping:     return {.Avc, String.from("JPEG 2000"), false}
    case AvcUnitMapping:      return {.Avc, String.from("H.264 without start codes"), false}
    default:                  return {.Avc, Format.toString("unknown (%)", mapping), false}
    }
}

// Returns the edit units that a picture of `track` takes: two when each field is wrapped on its own, ST 381-3
// clause 7.3.
func unitsPerPicture(track: *const EssenceTrack)->u64
{
    const FieldWrapping = 9_u8
    return track.containerByte(13) == AvcMapping and track.containerByte(15) == FieldWrapping ? 2 : 1
}

// Whether each element of `track` holds one edit unit. The others hold the whole clip, or pieces of any length,
// ST 381-2 clause 7 and ST 2037 clause 6.
func wrapsUnits(track: *const EssenceTrack)->bool
{
    const ClipWrappedMpeg   = 0x06_u8
    const CustomWrappedMpeg = 0x07_u8
    const ClipWrappedVc1    = 0x0B_u8
    let wrapping = track.elementType()
    if track.containerByte(13) == Vc1Mapping
    {
        return wrapping != ClipWrappedVc1
    }

    return wrapping != ClipWrappedMpeg and wrapping != CustomWrappedMpeg
}

// Tells whether a picture of `kind` can start at `position` of a clip.
func startsPicture(source: *ByteSource, kind: PictureKind, position: u64)->bool fail
{
    const HeadSize = 8_u64
    if position >= source.size() or source.size() - position < HeadSize
    {
        return false
    }

    try source.seek(position)
    let bytes = (try source.peek(HeadSize))[until HeadSize]
    switch kind
    {
    case .Dnxhd:  return Dnxhd.startsUnit(bytes)
    case .ProRes: return Utf8.startsWith(bytes[4 to], "icpf")
    default:      return bytes[0] == 0 and bytes[1] == 0 and (bytes[2] == 1 or (bytes[2] == 0 and bytes[3] == 1))
    }
}

impl TrackPictures
{
    // Finds the pictures of `track`, whose edit rate is `rate`, and opens the decoder of `stream`. A track
    // that goes on after its last element gives its whole groups of pictures alone.
    //
    // These pictures must stay where they are from then on.
    mtd open(source: *ByteSource, track: *const EssenceTrack, rate: FrameRate, stream: *TimedStream, goesOn: bool) fail
        where ends stream.places
    {
        switch .kind
        {
        case .Dnxhd, .ProRes:
            try .openFrames(source, track, rate, stream)
            try stream.pictures.describe(rate.numerator(), rate, ref stream.info)

        case .Mpeg2:
            var parser: MpegTs.Mpeg2Parser
            try .openStream(source, track, rate, ref parser, stream, goesOn)
            showArea(track, ref stream.pictures.video.mpeg2)
            try stream.pictures.describe(rate.numerator(), rate, ref stream.info)

        case .Vc1:
            if .isBare
            {
                try .openBarePictures(source, track, rate, stream, goesOn)
            }
            else
            {
                var parser: MpegTs.Vc1Parser
                try .openStream(source, track, rate, ref parser, stream, goesOn)
            }

            try stream.pictures.describe(rate.numerator(), rate, ref stream.info)

        case .Mpeg4:
            var parser: MpegTs.Mpeg4Parser
            let description = track.description
            if description and not description.setup.isEmpty()
            {
                try parser.takeSetup(description.setup.toSlice())
            }

            try .openStream(source, track, rate, ref parser, stream, goesOn)
            try stream.pictures.describe(rate.numerator(), rate, ref stream.info)

        default:
            let units  = cast(u32, unitsPerPicture(track))
            let actual = units == 1 ? rate : try FrameRate.create(rate.numerator(), rate.denominator() * units)
            var parser: MpegTs.AvcParser
            try .openStream(source, track, actual, ref parser, stream, goesOn)
            try stream.pictures.describe(actual.numerator(), actual, ref stream.info)
        }
    }

    // Returns what the pictures are read from.
    mtd activeSource(source: *ByteSource)->*ByteSource
        where result from me or source => .layout.count ? ref .coded : source

    private mtd openFrames(source: *ByteSource, track: *const EssenceTrack, rate: FrameRate, stream: *TimedStream) fail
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
                    found[index].unit = index ? found[index - 1].unit + 1 : element.unit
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

        for ref frame in frames
        {
            stream.places.add({frame.offset, frame.presentationTime})
        }

        var setup: Array!{u8}
        try Mp4.readFrameSetup(source, frames.toSlice(), .kind == .ProRes ? ProRes.MaxSetupSize : Dnxhd.MaxSetupSize, ref setup)
        try stream.pictures.video.open(.kind, setup.toSlice(), frames.toSlice(), [])
    }

    // Opens the pictures of the simple and main profiles of VC-1. A bidirectional one is stored after the later of its
    // two references, and shown before it.
    private mtd openBarePictures(source: *ByteSource, track: *const EssenceTrack, rate: FrameRate, stream: *TimedStream, goesOn: bool) fail
    {
        let description = unwrap track.description
        let setup       = description.vc1Setup.toSlice()[Vc1DecoderSetupAt to]
        let width       = cast(s32, Math.min(description.storedWidth, cast(u32, Swag.S32.Max)))
        let height      = cast(s32, Math.min(description.storedHeight, cast(u32, Swag.S32.Max)))
        var decoder: Vc1.PictureDecoder
        decoder.containerWidth  = width
        decoder.containerHeight = height
        try decoder.configure(setup)

        var samples:     Array!{SampleEntry}
        var isReference: Array!{bool}
        for element in track.elements where element.size
        {
            try source.seek(element.offset)
            let count   = Math.min(element.size, Vc1.MaxSetupSize)
            let summary = catch Vc1.summarize(ref decoder.sequence, (try source.peek(count))[until count]) orelse {isReference: true}
            if samples.isEmpty() and not summary.isSync
            {
                continue
            }

            samples.add({offset: element.offset, size: element.size, presentationTime: cast(s64, element.unit), isSync: summary.isSync})
            isReference.add(summary.isReference)
        }

        Vc1.reorderTimes(ref samples, isReference.toSlice())
        if goesOn
        {
            try keepWholeGroups(ref samples)
        }

        // Those that predict from a picture in front of the first one are left out.
        var references = 0_u32
        var kept       = 0_u64
        for sample, index in samples
        {
            references += isReference[index] ? 1 : 0
            if isReference[index] or references >= 2
            {
                if kept != index
                {
                    samples[kept] = sample
                }

                kept += 1
            }
        }

        samples.resize(kept)
        if samples.isEmpty()
        {
            fail UnsupportedFormatError{"MXF picture track has no picture that decodes on its own"}
        }

        for ref sample in samples
        {
            let unit = sample.presentationTime - cast(s64, track.origin)
            sample.presentationTime = unit < 0 ? NoDisplaySampleTime : unit * rate.denominator()
            stream.places.add({sample.offset, sample.presentationTime})
        }

        try stream.pictures.video.open(.Vc1, setup, samples.toSlice(), [], width, height)
    }

    private mtd openStream(source: *ByteSource, track: *const EssenceTrack, rate: FrameRate, parser: MpegTs.IPictureParser, stream: *TimedStream, goesOn: bool) fail
    {
        var index: MpegTs.PictureIndex
        index.parser = parser

        // Only essence wrapped by frame tells the edit unit of a picture.
        let isPlaced = track.elements.count > 1 and wrapsUnits(track)
        let units    = unitsPerPicture(track)
        for element, rank in track.elements
        {
            if isPlaced or not rank
            {
                index.addTime({0, cast(s64, element.unit / units)})
            }

            .layout.append({offset: element.offset, size: element.size})
            try index.acceptStored(source, element.offset, element.size)
        }

        try index.interrupt(track.isCut)
        if not index.finish()
        {
            fail UnsupportedFormatError{"MXF picture track has no picture that decodes on its own after its parameter sets"}
        }

        if goesOn and not index.keepWholeGroups()
        {
            fail InvalidFormatError{"MXF picture track prefix holds no whole group of pictures"}
        }

        index.placeInSlots()
        for ref frame in index.frames where frame.presentationTime != NoDisplaySampleTime
        {
            // What precedes the start of the track only helps to decode what follows.
            let unit = frame.presentationTime - cast(s64, track.origin / units)
            frame.presentationTime = unit < 0 ? NoDisplaySampleTime : unit * rate.denominator()
            stream.places.add({.layout.storedAt(frame.offset), frame.presentationTime})
        }

        .coded = try source.openLayout(ref .layout, .ReadWrite | .Delete)
        try index.openStream(ref stream.pictures.video)
    }
}

// Hides the lines around the picture that the metadata of `track` states, as those of the vertical blanking that
// D-10 pictures start with.
private func showArea(track: *const EssenceTrack, pictures: *Mpeg2.Mpeg2Stream)
{
    let description = track.description
    if not description
    {
        return
    }

    // The heights are those of a field when the two fields count as stored apart, ST 377-1 annex G.
    var area     = description.shown
    let sequence = ref pictures.decoder.sequence
    if description.storedWidth == sequence.width and
       cast(u64, description.storedHeight) * 2 == sequence.height
    {
        area.y      = cast #wrap(u32, area.y * 2_u64)
        area.height = cast #wrap(u32, area.height * 2_u64)
    }
    else if description.storedWidth != sequence.width or description.storedHeight != sequence.height
    {
        return
    }

    pictures.show(area)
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
        for _ in header.profile.isField ? 2 : 1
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
