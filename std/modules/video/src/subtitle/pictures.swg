//! Format: Subtitles stored as pictures, whatever the codec and the container.
//! Supported: Timed cues of a track, decoded on demand into RGBA images placed on a canvas.
//! Not supported: Loading a standalone `.sup`, `.idx`, or `.sub` file, and drawing the images.
//! Role: This file owns the public track and turns the packets a container indexed into cues.
//
#global public
#global namespace Subtitle

using Core, Core.Errors, Pixel

// Codec that stores the subtitles of a [[Video.Subtitle.PictureTrack]].
enum PictureFormat
{
    Pgs        // Presentation graphics of Blu-ray discs.
    VobSub     // Subpictures of DVD video.
    Dvb        // Subtitles of digital television, ETSI EN 300 743.
}

// Time during which one subtitle picture is shown.
struct PictureCue
{
    public readonly
    {
        startSeconds: f64      // Inclusive presentation time in seconds.
        endSeconds:   f64      // Exclusive presentation time in seconds, or positive infinity when nothing ends it.
        isForced:     bool     // Meant to be shown even when the viewer asked for no subtitles.
    }

    internal set: u64     // Entry of `PictureTrack.sets` this cue shows.
}

// One image of a subtitle picture.
struct PicturePart
{
    public
    {
        x:     s32       // Left edge on the canvas.
        y:     s32       // Top edge on the canvas.
        image: Image     // Pixels in `RGBA8` with straight alpha. A transparent pixel is all zero.
    }
}

// What a subtitle picture shows: images placed on a canvas.
//
// The canvas covers the video picture, whose dimensions may differ. Images are listed in drawing
// order.
struct Picture
{
    public
    {
        canvasWidth:  s32     // Canvas width in pixels.
        canvasHeight: s32     // Canvas height in pixels.
        parts:        Array!{PicturePart}
    }
}

// Largest payload one subtitle packet expands to.
internal const MaxPacketBytes = 16 * 1024 * 1024_u64

// Most pixels the parts of one subtitle picture hold together.
internal const MaxPicturePixels = 4096 * 4096_u64

private struct PicturePacket
{
    offset: u64
    size:   u32
}

// Packets that change what is shown at one time.
internal struct PictureSet
{
    startSeconds: f64     // Presentation time.
    duration:     f64     // How long the set is shown at most, or zero when it does not say.
    firstPacket:  u64
    isShown:      bool     // The set shows something, instead of taking the picture away.
    isRestart:    bool     // Decoding can start here.
    isForced:     bool
}

// What one packet says of itself without being decoded.
internal struct PacketSummary
{
    beginsSet: bool     // The packet begins what is shown at its time, instead of going on with it.
    isShown:   bool
    isRestart: bool
    isForced:  bool
    delay:     f64     // Seconds from the time of the packet to its display.
    duration:  f64     // Seconds the picture stays at most, or zero when it does not say.
}

// Decodes the packets of one track in order.
internal interface IPictureDecoder
{
    // Takes the next packet.
    mtd decode(packet: [..] const u8) fail
        where ends me

    // Gives what the packets decoded so far show.
    mtd const picture()->Picture fail
}

// Owns the cues of one subtitle track stored as pictures.
//
// The compressed pictures of a track in a file stay there: [[Video.Subtitle.PictureTrack.decode]]
// opens the file again, so a track may be decoded from any thread while its reader plays.
#[Swag.Opaque]
struct PictureTrack
{
    internal
    {
        name:     String
        language: String
        format:   PictureFormat
        cues:     Array!{PictureCue}

        sets:    Array!{PictureSet}
        packets: Array!{PicturePacket}
        setup:   Array!{u8}            // Codec configuration of the container.
        path:    String                // Source file, or empty when `stored` holds the packets.
        layout:  maybe IByteLayout     // Maps the packet offsets onto the file, when they differ.
        prefix:  Array!{u8}            // Bytes the container took off the front of every packet.
        isZlib:  bool                  // The container compressed every packet.
        stored:  Array!{u8}            // Packets of a source that is not a file.
        unit:    Array!{u8}            // DVD unit of which the last packets are still to come.
        pieces:  u64                   // Number of packets it takes so far.
        begun:   f64                   // Time of the first of them, which is that of the unit.
        isApart: bool                  // The next packets do not follow those listed.
    }
}

impl PictureTrack
{
    // Borrows the display name supplied by the container, which may be empty.
    mtd const displayName()->string => .name.toString()

    // Borrows the language tag supplied by the container, or an empty string when unspecified.
    mtd const languageTag()->string => .language.toString()

    // Returns the codec that stores the pictures.
    mtd const sourceFormat()->PictureFormat => .format

    // Returns the number of cues.
    mtd const cueCount()->u64 => .cues.count

    // Returns cue `index`, or `null` past the end. Cues are ordered by start time and never overlap.
    mtd const cue(index: u64)->maybe *const PictureCue => index < .cues.count ? ref .cues[index] : null

    // Returns the cue shown at `seconds`, or [[Swag.U64.Max]] when none is.
    mtd const cueAtTime(seconds: f64)->u64
    {
        var low  = 0_u64
        var high = .cues.count
        while low < high
        {
            let middle = low + (high - low) / 2
            if .cues[middle].startSeconds <= seconds
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low and seconds < .cues[low - 1].endSeconds ? low - 1 : Swag.U64.Max
    }

    // Decodes what cue `index` shows.
    //
    // A cue may build on the ones before it, which are then decoded too, from the last cue that
    // stands alone. Fails with [[Core.Errors.BadParameterError]] past the last cue, with
    // [[Core.Errors.InvalidFormatError]] when the pictures are damaged, and with a file error when
    // the source can no longer be read.
    mtd const decode(index: u64)->Picture fail
    {
        if index >= .cues.count
        {
            fail BadParameterError{"subtitle cue index exceeds the cue count"}
        }

        switch .format
        {
        case .Pgs:
            var decoder: PgsDecoder
            return try .decodeSet(.cues[index].set, ref decoder)

        case .VobSub:
            var decoder: VobSubDecoder
            decoder.configure(.setup.toSlice())
            return try .decodeSet(.cues[index].set, ref decoder)

        case .Dvb:
            var decoder: DvbDecoder
            decoder.configure(.setup.toSlice())
            return try .decodeSet(.cues[index].set, ref decoder)
        }
    }

    private mtd const decodeSet(index: u64, decoder: IPictureDecoder)->Picture fail
    {
        var first = index
        while first and not .sets[first].isRestart
        {
            first -= 1
        }

        var source: ByteSource
        if .path.count
        {
            source = try ByteSource.openFile(.path.toString(), .ReadWrite | .Delete, .layout)
        }
        else
        {
            source = ByteSource.openMemory(.stored.toSlice())
        }

        let end = index + 1 < .sets.count ? .sets[index + 1].firstPacket : .packets.count
        var stored: Array!{u8}
        for packet in .packets.toSlice()[.sets[first].firstPacket until end]
        {
            stored.resize(packet.size)
            try source.seek(packet.offset)
            try source.readExact(stored.toSlice())
            if .path.count
            {
                let payload = try restorePacket(stored.toSlice(), .prefix.toSlice(), .isZlib)
                try decoder.decode(payload.toSlice())
            }
            else
            {
                try decoder.decode(stored.toSlice())
            }
        }

        return try decoder.picture()
    }

    // Takes the next packet of the track, whose bytes are `payload` once restored.
    //
    // Returns whether the packet begins a set, whose time is then `seconds`. Sets before the first
    // one that stands alone cannot be decoded and are left out.
    internal mtd addPacket(payload: [..] const u8, offset, size: u64, seconds, duration: f64)->bool
        where ends .packets
        where ends .sets
    {
        if not size or size > MaxPacketBytes
        {
            return false
        }

        // Writers that copy a DVD can leave a unit in the packets it was cut into.
        var whole  = payload
        var time   = seconds
        var pieces = 0_u64
        if .format == .VobSub and .joinUnit(payload, seconds)
        {
            whole  = .unit.toSlice()
            time   = .begun
            pieces = .pieces - 1
        }

        let summary = .summarize(whole)
        if (.sets.isEmpty() or .isApart) and
           .format != .VobSub and
           not (summary.beginsSet and summary.isRestart)
        {
            return false
        }

        .isApart = false

        if summary.beginsSet
        {
            .sets.add({
                startSeconds: time + summary.delay,
                duration: summary.duration > 0 ? summary.duration : duration,
                firstPacket: .packets.count - pieces,
                isShown: summary.isShown,
                isRestart: summary.isRestart,
                isForced: summary.isForced})
        }

        if .path.count
        {
            .packets.add({offset, cast(u32, size)})
        }
        else
        {
            .packets.add({.stored.count, cast(u32, payload.count)})
            .stored.add(payload)
        }

        return summary.beginsSet
    }

    // Adds a packet to the DVD unit in progress. Returns whether `unit` then holds several packets.
    private mtd joinUnit(payload: [..] const u8, seconds: f64)->bool
    {
        let goesOn = .pieces != 0 and not isWholeUnit(.unit.toSlice())
        if not goesOn or summarizeVobSub(payload).isShown
        {
            .unit.clear()
            .pieces = 0
            .begun  = seconds
        }

        .unit.add(payload)
        .pieces += 1
        return .pieces > 1
    }

    private mtd const summarize(payload: [..] const u8)->PacketSummary
    {
        switch .format
        {
        case .Pgs:    return summarizePgs(payload)
        case .VobSub: return summarizeVobSub(payload)
        case .Dvb:    return summarizeDvb(payload, .setup.toSlice())
        }
    }

    // Makes the cues once every set has its time: a set lasts until the next one at most.
    internal mtd closeCues()
        where ends .cues
    {
        .cues.clear()
        .addCues(0, 0, Swag.F64.Inf, 0)
    }

    // Starts packets that do not follow those listed so far, and returns the number of their first set.
    internal mtd beginRun()->u64
    {
        .isApart = true
        .unit.clear()
        .pieces = 0
        return .sets.count
    }

    // Adds the cues of the sets from `firstSet` on that are shown between `from` and `last`, two times of the
    // media. The first one is at `start` on the timeline of the cues, where nothing comes later yet.
    internal mtd addCues(firstSet: u64, from, last: f64, start: f64)
        where ends .cues
    {
        for index in firstSet until .sets.count where .sets[index].isShown
        {
            let set = ref .sets[index]
            var end = set.duration > 0 ? set.startSeconds + set.duration : Swag.F64.Inf
            if index + 1 < .sets.count
            {
                end = Math.min(end, .sets[index + 1].startSeconds)
            }

            let begin = Math.max(set.startSeconds, from)
            end = Math.min(end, last)
            if end > begin
            {
                .cues.add({begin - from + start, end - from + start, set.isForced, index})
            }
        }
    }
}

// Undoes what a container did to a packet before storing it.
internal func restorePacket(stored, prefix: [..] const u8, isZlib: bool)->Array!{u8} fail
{
    if isZlib
    {
        var codec: Compress.ZLib
        return try codec.decompress(stored, maxOutputSize: MaxPacketBytes)
    }

    var result: #returntype
    result.reserve(prefix.count + stored.count)
    result.add(prefix)
    result.add(stored)
    return result
}

// Packs a color for pixels stored as red, green, blue, and alpha bytes.
internal func packColor(r, g, b, a: u32)->u32
{
    return a ? Math.nativeToLittleEndian(r | (g << 8) | (b << 16) | (a << 24)) : 0
}

// Converts a color of limited range YCbCr. High definition uses the matrix of BT.709.
internal func colorOfYCbCr(y, cb, cr, alpha: u32, isHighDefinition: bool)->u32
{
    // Coefficients in 1/1024, which stretch 224 chroma levels and 219 luma levels to 255.
    let red    = isHighDefinition ? 1836_s32 : 1634
    let greenB = isHighDefinition ? 218_s32 : 401
    let greenR = isHighDefinition ? 546_s32 : 832
    let blue   = isHighDefinition ? 2163_s32 : 2066
    let luma   = (cast(s32, y) - 16) * 1192 + 512
    let b      = cast(s32, cb) - 128
    let r      = cast(s32, cr) - 128
    return packColor(colorLevel(luma + red * r), colorLevel(luma - greenB * b - greenR * r), colorLevel(luma + blue * b), alpha)
}

private func colorLevel(value: s32)->u32 => cast(u32, Math.clamp(value >> 10, 0, 255))

// Makes an image of `width` by `height` from packed colors, listed from the top row.
internal func imageOfColors(colors: [..] const u32, width, height: u32)->Image
{
    var result   = Image.create(cast(s32, width), cast(s32, height), .RGBA8)
    let rowBytes = cast(u64, width) * #sizeof(u32)
    let source   = Slice.asBytes(colors)
    for row in height
    {
        // An image starts with its bottom row.
        let start = (height - 1 - row) * rowBytes
        Slice.copy(result.pixels.toSlice()[start until start + rowBytes], source[row * rowBytes until (row + 1) * rowBytes])
    }

    return result
}
