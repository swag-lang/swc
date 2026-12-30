//! Format: MPEG-4 Part 2 video elementary stream, stored without a container.
//! Supported: Streams that start with their setup headers, timed by the clock of their planes, whatever the extension of the file.
//! Not supported: Streams that start with a plane, short video headers (H.263), and sound, which the format cannot carry.
//! Role: This file finds the planes of a bare stream and times them.
//
#global namespace Mpeg4
#global internal
#global #[Swag.StrictSafety]

using Core, Core.Errors, Pixel

private const MaxPlanes    = 1 << 22_u64
private const MaxPlaneSize = 64 * 1024 * 1024_u64

// The most a plane header takes past its start code, a time base of 64 seconds and three warping
// points included.
private const MaxPlaneHeaderSize = 64_u64

// The most setup headers and user data read in front of a plane.
private const MaxSetupSize = 1024 * 1024_u64

// One plane, with the headers stored in front of it.
private struct Unit
{
    offset:   u64
    header:   u64     // Where the plane itself starts.
    hasPlane: bool
}

// Reads a bare MPEG-4 Part 2 stream.
#[Swag.NoCopy, Swag.ReflectPublic]
struct ElementaryReader
{
    video: Mpeg4Stream
    clock: Decoder     // Follows the headers while the stream is indexed.
    setup: Array!{u8}
    rate:  FrameRate
    start: s64     // Time of the first picture, in the units of the stream clock.
    end:   s64     // When the last one leaves the screen.
}

impl ElementaryReader
{
    // Lists the planes of the stream in decoding order.
    private mtd indexPlanes(source: *ByteSource, frames: *Array!{SampleEntry}) fail
    {
        var unit: Unit
        var code     = Swag.U32.Max
        var position = 0_u64
        try source.seek(0)
        while position < source.size()
        {
            let window = try source.peek(1)
            let count  = Math.min(window.count, source.size() - position)
            try source.skip(count)

            // The window stays valid until the next read, so the units it closes are noted first.
            var closed: Array!{struct { unit: Unit, end: u64 }}
            for byte, index in window[until count]
            {
                code = (code << 8) | byte
                if code >> 8 != 1
                {
                    continue
                }

                let at     = position + index - 3
                let kind   = code & 0xFF
                let isUnit = kind <= 0x2F or (kind >= CodeVideoObjectSequence and kind <= CodeVop)
                if not isUnit
                {
                    continue
                }

                if unit.hasPlane
                {
                    closed.add({unit, at})
                    unit = {offset: at}
                }

                if kind == CodeVop
                {
                    unit.header   = at
                    unit.hasPlane = true
                }
            }

            position += count
            for entry in closed
            {
                try .addPlane(source, entry.unit, entry.end, frames)
            }

            try source.seek(position)
        }

        if unit.hasPlane
        {
            try .addPlane(source, unit, source.size(), frames)
        }
    }

    private mtd addPlane(source: *ByteSource, unit: Unit, end: u64, frames: *Array!{SampleEntry}) fail
    {
        if frames.count == MaxPlanes or
           end - unit.header > MaxPlaneSize or
           unit.header - unit.offset > MaxSetupSize
        {
            fail UnsupportedFormatError{"MPEG-4 stream index exceeds the decoder limits"}
        }

        // A few bytes left over at the end of a cut stream are no plane.
        if end - unit.header <= 4
        {
            return
        }

        var bytes: Array!{u8}
        bytes.resize(Math.min(end - unit.offset, unit.header - unit.offset + 4 + MaxPlaneHeaderSize))
        try source.seek(unit.offset)
        try source.readExact(bytes.toSlice())
        if not .setup.count
        {
            .setup.add(bytes.toSlice()[until unit.header - unit.offset])
        }

        var header: PlaneHeader
        discard try .clock.readStartCodes(bytes.toSlice(), ref header)
        let previous = .clock.anchorTime
        let time     = .clock.readClock(ref header)

        // Nothing stands for the pictures a stream cut from a longer one predicts from what it lost.
        let isAnchor = header.codingType != VopBidirectional
        if not .clock.anchors and header.codingType != VopIntra or not isAnchor and .clock.anchors < 2
        {
            return
        }

        // A packed stream pads the time a plane was stored ahead of with an empty one.
        if not header.coded and time == previous
        {
            return
        }

        .clock.anchors = isAnchor ? Math.min(.clock.anchors + 1, 2) : .clock.anchors
        frames.add(SampleEntry{
            offset: unit.offset,
            size: end - unit.offset,
            presentationTime: time,
            isSync: header.codingType == VopIntra and header.coded})
    }

    // Gives the stream the average rate of its pictures.
    private mtd readRate() fail
    {
        let count = .video.IPictureTrack.frameCount()

        // The planes then count in ticks of unknown length, and only their order is certain.
        if .clock.layer.statedResolution
        {
            .rate = try FrameRate.create(.clock.layer.statedResolution, 1)
            return
        }

        let resolution = cast(u64, .clock.layer.timeResolution)
        .start = .video.IPictureTrack.presentationTimeAtRank(0)
        let span = .video.IPictureTrack.presentationTimeAtRank(count - 1) - .start
        if count < 2 or span <= 0
        {
            .end  = .start + 1
            .rate = try FrameRate.create(cast(u32, resolution), 1)
            return
        }

        .end = .start + span + (span + cast(s64, count) / 2) / cast(s64, count - 1)

        let numerator   = resolution * (count - 1)
        let denominator = cast(u64, span)
        let divisor     = cast(u64, try Math.gcd(cast(s64, numerator), span))
        let scale       = Math.max(numerator, denominator) / divisor > Swag.U32.Max ? divisor * (1 << 20) : divisor
        .rate = try FrameRate.create(cast(u32, numerator / scale), cast(u32, Math.max(denominator / scale, 1)))
    }
}

impl IDecoder for ElementaryReader
{
    mtd impl format()->StreamFormat => {"MPEG-4 Part 2 video stream", ".m4e"}

    mtd impl open(source: *ByteSource)->StreamInfo fail
        where ends me
        where me apart from source
        where ends source.window
        where source.window apart from me
        where waits
    {
        var frames: Array!{SampleEntry}
        try .indexPlanes(source, ref frames)
        if frames.isEmpty()
        {
            fail InvalidFormatError{"MPEG-4 stream has no picture"}
        }

        try .video.open(.setup.toSlice(), #move frames)
        try .readRate()

        .video.decoder.takeResolution(ref .clock.layer)
        let layer   = ref .video.decoder.layer
        let display = pictureDisplaySize(.video.width, .video.height, layer.sampleAspectWidth, layer.sampleAspectHeight)
        return {
            width: .video.width,
            height: .video.height,
            displayWidth: display.width,
            displayHeight: display.height,
            sampleAspectWidth: layer.sampleAspectWidth,
            sampleAspectHeight: layer.sampleAspectHeight,
            codecName: "MPEG-4 Part 2",
            frameRate: .rate,
            frameCount: .video.IPictureTrack.frameCount()}
    }

    mtd impl seekFrame(_: *ByteSource, index: u64) fail
    {
        if index >= .video.IPictureTrack.frameCount()
        {
            fail BadParameterError{"MPEG-4 frame index exceeds the frame count"}
        }

        .video.IPictureTrack.seekTo(index)
    }

    mtd impl decodeFrame(source: *ByteSource, target: *Image) fail
        where lends target
        where ends me
        where me apart from source, target
        where ends source.window
        where source.window apart from me, target
        where ends target
        where target apart from me, source
        where waits
            => try .video.IPictureDecoder.decodeNext(source, target)
    mtd impl syncFrameAt(index: u64)->u64 => .video.IPictureTrack.syncRankAt(index)
}

impl IVideoSignatureProbe for ElementaryReader
{
    // A stream starts with an object sequence, an object, or its layer. The codes of the last two
    // are also those of H.264 and H.265 units, so the layer has to read well and a code that only
    // this format has must follow it.
    mtd impl matchesSignature(bytes: [..] const u8)->bool
    {
        if bytes.count < 4 or
           nextStartCode(bytes, 0) != 0 or
           (bytes[3] > 0x2F and bytes[3] != CodeVideoObjectSequence)
        {
            return false
        }

        var at = 0_u64
        while at < bytes.count
        {
            let code = cast(u32, bytes[at + 3])
            let body = at + 4
            let next = nextStartCode(bytes, body)
            if code >= 0x20 and code <= 0x2F
            {
                var layer:   Layer
                var failure: Swag.Error
                var reader = BitReader.create(bytes[body until next])
                catch layer.readVideoObjectLayer(ref reader) into failure
                let isRefused = failure.value() != null and not (failure.value() is UnsupportedFormatError)
                return not isRefused and
                       next < bytes.count and
                       bytes[next + 3] >= CodeUserData and
                       bytes[next + 3] <= CodeVop
            }

            at = next
        }

        return false
    }
}

impl IPlanarDecoder for ElementaryReader
{
    mtd impl hasPlanarFrames()->bool => true
    mtd impl decodeFramePlanes(source: *ByteSource, target: *PlanarFrame) fail
        where lends target
        where ends me
        where me apart from source, target
        where ends source.window
        where source.window apart from me, target
        where ends target
        where target apart from me, source
        where waits
            => try .video.IPictureDecoder.decodeNextPlanes(source, target)
}

impl ITimedDecoder for ElementaryReader
{
    mtd impl frameTimestamp(index: u64)->f64
    {
        if .clock.layer.statedResolution
        {
            return cast(f64, Math.min(index, .video.IPictureTrack.frameCount())) / .clock.layer.statedResolution
        }

        let ticks = index < .video.IPictureTrack.frameCount() ? .video.IPictureTrack.presentationTimeAtRank(index) : .end
        return cast(f64, ticks - .start) / cast(f64, .clock.layer.timeResolution)
    }

    mtd impl frameAtTime(seconds: f64)->u64
    {
        var low  = 0_u64
        var high = .video.IPictureTrack.frameCount()
        if seconds >= .ITimedDecoder.frameTimestamp(high)
        {
            return high
        }

        while low < high
        {
            let middle = low + (high - low) / 2
            if .ITimedDecoder.frameTimestamp(middle) <= seconds
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low ? low - 1 : 0
    }
}
