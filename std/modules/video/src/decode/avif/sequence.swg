//! Format: AVIF image sequences.
//! Supported: One AV1 picture track of any profile, its alpha track, frame durations, loops, quarter turns, and PQ and HLG colors.
//! Not supported: Movie fragments, and tracks whose pictures change size.
//! Role: Finds the tracks of a sequence and decodes their pictures by index.
#global namespace Avif
#global internal

using Swag, Core, Core.Errors, Pixel, Audio

private const PictureHandlerId   = Heif.boxType("pict")
private const AuxiliaryHandlerId = Heif.boxType("auxv")
private const TrackReferenceId   = Heif.boxType("tref")
private const AuxiliaryTypeId    = Heif.boxType("auxi")
private const AlphaTypes         = ["urn:mpeg:mpegB:cicp:systems:auxiliary:alpha", "urn:mpeg:hevc:2015:auxid:1"]

// One AV1 track, with the state that decodes its samples in order.
#[Swag.NoCopy]
private struct PictureTrack
{
    samples:       Array!{Audio.Mp4.FrameEntry}
    durations:     Array!{Audio.Mp4.TimeEntry}
    syncSamples:   Array!{u32}
    allSync:       bool
    id:            u32
    describedId:   u32     // The track whose opacity an alpha track holds, or zero.
    multipliedBy:  u32     // The alpha track already multiplied into the colors, or zero.
    isAuxiliary:   bool
    isAlpha:       bool
    turns:         u32     // Clockwise quarter turns that show the pictures upright.
    timescale:     u32
    plays:         u32     // How often the pictures play. Zero is without end.
    layout:        Heif.Layout
    configuration: Av1.Configuration
    decoder:       Heif.Av1StillDecoder
    nextSample:    u64
}

impl PictureTrack
{
    // Reads the track that `box` holds. Returns false when it carries no AV1 pictures.
    mtd open(source: *ByteSource, bytes: [..] const u8, box: Mp4.Box, options: DecodeOptions)->bool fail
    {
        let media   = try Mp4.findSignatureChild(source, box, Audio.Mp4.MediaId)
        let handler = try Mp4.findSignatureChild(source, media, Audio.Mp4.HandlerId)
        if not handler.kind
        {
            return false
        }

        var track: Mp4.Track
        try source.seek(handler.data)
        try track.parseHandler(source, handler.end)
        if track.handler != PictureHandlerId and track.handler != AuxiliaryHandlerId
        {
            return false
        }

        track.readsAuxiliary = true
        try source.seek(box.data)
        try track.parse(source, box.end)
        if not track.isAv1
        {
            return false
        }

        try track.completeTables(source.size())
        if options.maxFrames and track.sizes.count > options.maxFrames
        {
            fail UnsupportedFormatError{"AVIF sequence exceeds the frame limit"}
        }

        .plays         = try readPlayCount(source, box, track.editList)
        .samples       = try track.buildFrames(source.size())
        .durations     = #move track.times
        .syncSamples   = #move track.syncSamples
        .allSync       = not track.hasSyncSampleTable
        .id            = track.id
        .isAuxiliary   = track.handler == AuxiliaryHandlerId
        .turns         = track.displayRotationQuarterTurns
        .timescale     = track.timescale
        .layout.width  = track.width
        .layout.height = track.height
        .configuration = try Av1.readConfigurationRecord(track.videoConfig.toSlice())

        let references = try Mp4.findSignatureChild(source, box, TrackReferenceId)
        .describedId  = try readReference(source, references, Heif.AuxiliaryId)
        .multipliedBy = try readReference(source, references, Heif.PremultipliedId)
        try .readSampleEntry(source, bytes, media)
        return true
    }

    // Reads the colors and the role that the first sample entry states.
    private mtd readSampleEntry(source: *ByteSource, bytes: [..] const u8, media: Mp4.Box) fail
    {
        const VisualEntrySize       = 78_u64
        const DescriptionHeaderSize = 8_u64
        let info         = try Mp4.findSignatureChild(source, media, Audio.Mp4.MediaInfoId)
        let table        = try Mp4.findSignatureChild(source, info, Audio.Mp4.SampleTableId)
        let descriptions = try Mp4.findSignatureChild(source, table, Audio.Mp4.SampleDescriptionId)
        try source.seek(descriptions.data + DescriptionHeaderSize)
        let entry = try Mp4.readBox(source, descriptions.end)

        // An auxiliary track that names no type is taken for the opacity of the pictures it refers to.
        .isAlpha = .isAuxiliary
        try source.seek(entry.data + VisualEntrySize)
        while source.position() + Audio.Mp4.BoxHeaderSize <= entry.end
        {
            let child = try Mp4.readBox(source, entry.end)
            try source.seek(child.end)
            var stream = ByteStream.openRead(bytes[child.data until child.end])
            switch child.kind
            {
            case Heif.ColorId:
                try .layout.readColor(ref stream)

            case AuxiliaryTypeId:
                discard try Heif.readVersion(ref stream, 0)
                let name = stream.remainingString()
                .isAlpha = .isAuxiliary and (Utf8.startsWith(name, AlphaTypes[0]) or Utf8.startsWith(name, AlphaTypes[1]))
            }
        }
    }

    private mtd const isSync(sample: u64)->bool => .allSync or not sample or Slice.containsSorted(.syncSamples.toSlice(), cast(u32, sample))

    // Decodes sample `index`. A forward read continues from the picture before it.
    mtd decode(bytes: [..] const u8, index: u64, options: DecodeOptions)->*Hevc.Frame fail
    {
        var first = index
        while not .isSync(first)
        {
            first -= 1
        }

        if .nextSample > first and .nextSample <= index
        {
            first = .nextSample
        }
        else
        {
            try .decoder.restart(ref .configuration)
        }

        // A failed picture leaves nothing to continue from.
        .nextSample = 0
        var frame: maybe *Hevc.Frame
        for sample in first to index
        {
            try Heif.checkDecodeCancellation()
            let entry = .samples[sample]
            let data  = bytes[entry.offset until entry.offset + entry.size]
            frame = try .decoder.decodeNext(data, ref .configuration, ref .layout, options, .isAlpha)
        }

        .nextSample = index + 1
        return unwrap frame
    }
}

// Returns the first track that a reference of `kind` names, or zero.
private func readReference(source: *ByteSource, references: Mp4.Box, kind: u32)->u32 fail
{
    let box = try Mp4.findSignatureChild(source, references, kind)
    if box.end - box.data < #sizeof(u32)
    {
        return 0
    }

    try source.seek(box.data)
    return try source.readBigEndian!{u32}()
}

// Returns how often the edit list of a track plays its pictures, or zero without end.
//
// A repeated edit fills the duration of the track. Older writers state no edits, and their pictures loop.
private func readPlayCount(source: *ByteSource, track, edits: Mp4.Box)->u32 fail
{
    const RepeatFlag = 1_u32
    if edits.end - edits.data < 8
    {
        return 0
    }

    try source.seek(edits.data)
    let format = try source.readBigEndian!{u32}()
    if not (format & RepeatFlag)
    {
        return 1
    }

    let wide  = (format >> 24) == 1
    let count = try source.readBigEndian!{u32}()
    if not count or edits.end - source.position() < (wide ? 20 : 12)
    {
        fail InvalidFormatError{"AVIF edit list is truncated"}
    }

    let segment = wide ? try source.readBigEndian!{u64}() : cast(u64, try source.readBigEndian!{u32}())
    let header  = try Mp4.findSignatureChild(source, track, Audio.Mp4.TrackHeaderId)
    try source.seek(header.data)
    let isLong   = (try source.readBigEndian!{u32}()) >> 24 == 1
    let position = isLong ? 28_u64 : 20_u64
    if header.end - header.data < position + (isLong ? 8 : 4)
    {
        fail InvalidFormatError{"AVIF track header is truncated"}
    }

    try source.seek(header.data + position)
    let duration  = isLong ? try source.readBigEndian!{u64}() : cast(u64, try source.readBigEndian!{u32}())
    let unlimited = isLong ? U64.Max : cast(u64, U32.Max)
    if duration == unlimited or not segment
    {
        return 0
    }

    // Some writers state the longest signed duration for pictures that never end.
    let plays = duration / segment + (duration % segment ? 1_u64 : 0_u64)
    return plays > S32.Max ? 0 : Math.max(cast(u32, plays), 1_u32)
}

// The timed pictures of an AVIF file.
#[Swag.NoCopy]
struct Sequence
{
    private
    {
        color:       PictureTrack
        alpha:       PictureTrack
        hasAlpha:    bool
        alphaMode:   AlphaMode
        signal:      Heif.ColorSignal
        highRange:   bool
        conversion:  HdrColor
        colorFormat: PixelFormat     // Format of the pictures before their opacity joins them.
        pixelFormat: PixelFormat
    }
}

impl Sequence
{
    // Finds the picture track in the movie of `bytes`. Returns false when there is none to play.
    mtd open(bytes: [..] const u8, options: DecodeOptions)->bool fail
    {
        var source = ByteSource.openMemory(bytes)
        while source.position() < bytes.count
        {
            let box = try Mp4.readBox(ref source, bytes.count)
            if box.kind != Audio.Mp4.MovieId
            {
                try source.seek(box.end)
                continue
            }

            var tracks: Array!{Mp4.Box}
            while source.position() < box.end
            {
                let child = try Mp4.readBox(ref source, box.end)
                if child.kind == Audio.Mp4.TrackId
                {
                    tracks.add(child)
                }

                try source.seek(child.end)
            }

            return try .selectTracks(ref source, bytes, tracks.toSlice(), options)
        }

        return false
    }

    private mtd selectTracks(source: *ByteSource, bytes: [..] const u8, tracks: [..] const Mp4.Box, options: DecodeOptions)->bool fail
    {
        var found: bool
        for box in tracks where not found
        {
            Swag.drop(ref .color, 1)
            Swag.init(ref .color, 1)
            found = (try .color.open(source, bytes, box, options)) and not .color.isAuxiliary
        }

        if not found
        {
            return false
        }

        for box in tracks where not .hasAlpha
        {
            Swag.drop(ref .alpha, 1)
            Swag.init(ref .alpha, 1)
            .hasAlpha = (try .alpha.open(source, bytes, box, options)) and
                        .alpha.isAlpha and
                        .alpha.describedId == .color.id
        }

        if .hasAlpha and
           (.alpha.samples.count != .color.samples.count or
            .alpha.layout.width != .color.layout.width or
            .alpha.layout.height != .color.layout.height)
        {
            fail UnsupportedFormatError{"AVIF alpha and color tracks require matching pictures"}
        }

        .alphaMode = .hasAlpha and .color.multipliedBy == .alpha.id ? .Premultiplied : .Straight
        try .selectFormat()
        return true
    }

    // Chooses the format of the pictures from the configuration of the color track, as for a still.
    private mtd selectFormat() fail
    {
        let layout = ref .color.layout
        var signal = Heif.ColorSignal{layout.colorPrimaries, layout.colorTransfer}
        if not layout.hasColor
        {
            signal = try Heif.av1ColorSignal(ref .color.configuration)
            layout.colorTransfer = cast(u16, signal.transfer)
        }

        .signal = signal
        let monochrome = .color.configuration.monochrome
        .highRange = signal.isHighRange()
        if .highRange
        {
            .conversion  = try signal.conversion()
            .colorFormat = monochrome ? .GrayF16 : .RGBF16
            .pixelFormat = .hasAlpha ? .RGBAF16 : .colorFormat
            return
        }

        let deep = monochrome and .color.configuration.bitDepth > 8
        .colorFormat = deep ? .Gray16 : monochrome ? .Gray8 : .RGB8
        .pixelFormat = not .hasAlpha ? .colorFormat : deep ? .RGBA16 : .RGBA8
    }

    mtd const frameCount()->u64 => .color.samples.count

    // Describes every picture with its duration.
    mtd const describe()->ImageSetInfo
    {
        let turned = (.color.turns & 1) != 0
        var result: #returntype
        result.canvasWidth  = turned ? .color.layout.height : .color.layout.width
        result.canvasHeight = turned ? .color.layout.width : .color.layout.height
        result.loopCount    = .color.plays
        result.frames.reserve(.color.samples.count)
        for run in .color.durations
        {
            for _ in Math.min(cast(u64, run.sampleCount), .color.samples.count - result.frames.count)
            {
                result.frames.add({
                    kind: .Animation,
                    width: result.canvasWidth,
                    height: result.canvasHeight,
                    pixelFormat: .pixelFormat,
                    durationSeconds: cast(f64, run.sampleDelta) / .color.timescale})
            }
        }

        while result.frames.count < .color.samples.count
        {
            result.frames.add({kind: .Animation, width: result.canvasWidth, height: result.canvasHeight, pixelFormat: .pixelFormat})
        }

        return #move result
    }

    // Decodes picture `index`. `bytes` is the file given to [[Sequence.open]].
    mtd decode(bytes: [..] const u8, index: u64, options: DecodeOptions)->Image fail
    {
        const Upright: [4] u32 = [1, 6, 3, 8]
        if index >= .color.samples.count
        {
            fail InvalidFormatError{"AVIF image index is out of range"}
        }

        let turned = (.color.turns & 1) != 0
        let width  = .color.layout.width
        let height = .color.layout.height
        try Heif.checkGeometry(width, height, options, .pixelFormat)
        if not options.decodePixels
        {
            var described = Image.describe(turned ? height : width, turned ? width : height, .pixelFormat, alphaMode: .alphaMode)
            described.setColorEncoding(.highRange ? .Linear : .Unspecified)
            return #move described
        }

        let frame  = try .color.decode(bytes, index, options)
        let color  = .color.layout.codedColor(frame, .color.decoder.matrixCoefficients)
        var result = #move try Heif.codedImage(frame, ref color, .colorFormat, .highRange ? ref .conversion : null)
        if .hasAlpha
        {
            let opacity = try .alpha.decode(bytes, index, options)
            var mask    = Image.create(width, height, .Gray8)
            opacity.writeAlphaRegion(ref mask, 0, 0, 0, 0, width, height)
            Heif.joinAlpha(ref result, ref mask, .alphaMode, .pixelFormat)
        }

        if .color.turns
        {
            result.orient(Upright[.color.turns & 3], keepWorkingBuffer: false)
        }

        if options.decodeMetadata and not .highRange
        {
            .color.layout.writeColors(.signal, ref result)
        }

        return #move result
    }
}
