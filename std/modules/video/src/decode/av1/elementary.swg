//! Format: Bare AV1 streams, as units that state their size or in the length-delimited form of Annex B.
//! Supported: Recognizing both forms from their content, the picture rate the sequence declares, seeking, and a stream cut short.
//! Not supported: Presentation times that differ from one picture to the next.
//! Role: This file finds the temporal units of a stream without a container and serves their pictures.
//
#global namespace Av1
#global internal

using Core, Core.Errors, Pixel

private const MaxUnitHeaderSize = 10_u64     // Header, extension, and eight bytes of size.
private const MaxPacketSize     = 256 * 1024 * 1024_u64

private func checkPacketSize(size: u64) fail
{
    if size > MaxPacketSize
    {
        fail UnsupportedFormatError{"AV1 temporal unit exceeds the size limit"}
    }
}

// Reads the size that comes before a unit of Annex B, and moves past it.
private func readAnnexSize(bytes: [..] const u8, position: *u64)->u64 fail
{
    var bits = BitReader{bytes: bytes[deref position until bytes.count]}
    let size = try bits.size()
    deref position += bits.position / 8
    return size
}

// Takes `size` bytes that must lie inside `bytes`, and moves past them.
private func takeAnnexBytes(bytes: [..] const u8, position: *u64)->[..] const u8 fail
{
    let size  = try readAnnexSize(bytes, position)
    let start = deref position
    if size > bytes.count - start
    {
        fail InvalidFormatError{"AV1 unit exceeds the one that holds it"}
    }

    deref position = start + size
    return bytes[start until start + size]
}

// Rewrites a temporal unit of Annex B, less its own size, as units that state their size themselves.
func unpackTemporalUnit(bytes: [..] const u8, target: *Array!{u8}) fail
{
    target.clear()
    target.reserve(bytes.count + 16)
    var position = 0_u64
    while position < bytes.count
    {
        let frame = try takeAnnexBytes(bytes, ref position)
        var inner = 0_u64
        while inner < frame.count
        {
            let stored = try takeAnnexBytes(frame, ref inner)
            var end    = 0_u64
            let unit   = try readUnit(stored, ref end)

            // The low bits of the header are the size flag and a reserved one.
            target.add((stored[0] & 0xFC) | 2)
            if unit.layered
            {
                target.add(stored[1])
            }

            var size = unit.payload.count
            while size > 0x7F
            {
                target.add(cast(u8, (size & 0x7F) | 0x80))
                size >>= 7
            }

            target.add(cast(u8, size))
            target.add(unit.payload)
        }
    }
}

// Returns the kind and full size of the unit that `head` begins, which must state its size.
private func measureUnit(head: [..] const u8)->struct { kind: u32, size: u64 } fail
{
    var bits = BitReader{bytes: head}
    if try bits.flag()
    {
        fail InvalidFormatError{"AV1 unit header is invalid"}
    }

    let kind    = try bits.read(4)
    let layered = try bits.flag()
    if not try bits.flag()
    {
        fail InvalidFormatError{"AV1 unit does not state its size"}
    }

    discard try bits.read(layered ? 9 : 1)
    let size = try bits.size()
    return {kind: kind, size: size + bits.position / 8}
}

#[Swag.NoCopy, Swag.ReflectPublic]
struct ElementaryReader
{
    video: Stream
}

impl ElementaryReader
{
    // Lists the temporal units, each of which starts with a delimiter. The last one is left out when the
    // file ends inside it.
    private mtd indexUnits(source: *ByteSource, index: *PacketIndex) fail
    {
        func addPacket(index: *PacketIndex, source: *ByteSource, start, end: u64) fail
        {
            try checkPacketSize(end - start)
            try source.seek(start)
            let data = try source.peek(end - start)
            try index.add(.Av1, data[until end - start], SampleEntry{offset: start, size: end - start, presentationTime: cast(s64, index.frames.count)})
        }

        var start    = 0_u64
        var position = 0_u64
        while position < source.size()
        {
            let left = source.size() - position
            try source.seek(position)
            let head = try source.peek(Math.min(left, MaxUnitHeaderSize))
            let unit = catch measureUnit(head) orelse {TemporalDelimiterUnit, Swag.U64.Max}
            if unit.kind == TemporalDelimiterUnit and position > start
            {
                try addPacket(index, source, start, position)
                start = position
            }

            if unit.size > left
            {
                return
            }

            position += unit.size
        }

        try addPacket(index, source, start, position)
    }

    // Lists the temporal units of Annex B, each of which follows its size.
    private mtd indexAnnexB(source: *ByteSource, index: *PacketIndex) fail
    {
        var unpacked: Array!{u8}
        var position: u64
        while position < source.size()
        {
            try source.seek(position)
            let head  = try source.peek(Math.min(source.size() - position, MaxUnitHeaderSize))
            var start = 0_u64
            let size  = catch readAnnexSize(head, ref start) orelse Swag.U64.Max
            position += start
            if size > source.size() - position
            {
                return
            }

            if size
            {
                try checkPacketSize(size)

                // A damaged unit keeps its place, and reports its error when it is decoded.
                try source.seek(position)
                let stored = try source.peek(size)
                var damage: Swag.Error
                catch unpackTemporalUnit(stored[until size], ref unpacked) into damage
                let summary = damage.isEmpty() ? summarizePacket(unpacked.toSlice()) : PacketSummary{showsPicture: true}
                try index.place(summary, SampleEntry{offset: position, size: size, presentationTime: cast(s64, index.frames.count)})
                position += size
            }
        }
    }

    // Returns the units of a packet, borrowed until the next read of `source` or of the track.
    private mtd readUnits(source: *ByteSource, first: SampleEntry)->[..] const u8 fail
    {
        try source.seek(first.offset)
        let stored = (try source.peek(first.size))[until first.size]
        if not .video.isAnnexB
        {
            return stored
        }

        try unpackTemporalUnit(stored, ref .video.unpacked)
        return .video.unpacked.toSlice()
    }

    private func readSequence(bytes: [..] const u8)->SequenceHeader fail
    {
        var position: u64
        while position < bytes.count
        {
            let unit = try readUnit(bytes, ref position)
            if unit.kind == SequenceHeaderUnit
            {
                var bits = BitReader{bytes: unit.payload}
                return try readSequenceHeader(ref bits)
            }
        }

        fail InvalidFormatError{"AV1 stream does not start with a sequence header"}
    }

    // Returns the rate the sequence declares, or 25 pictures a second when it declares none.
    private func pictureRate(sequence: *const SequenceHeader)->FrameRate fail
    {
        let period = cast(u64, sequence.clockUnits) * sequence.pictureTicks
        if not period or not sequence.clockRate or period > Swag.U32.Max
        {
            return try FrameRate.create(25, 1)
        }

        return try FrameRate.create(sequence.clockRate, cast(u32, period))
    }

    // Reports whether `units` starts with a delimiter and a sequence header.
    private func startsSequence(units: [..] const u8)->bool
    {
        // The delimiter is empty, and names its layers at most.
        let second = units.count > 2 and units[0] == 0x12 and not units[1] ? 2_u64 : 3_u64
        if second == 3 and not (units.count > 3 and units[0] == 0x16 and not units[2])
        {
            return false
        }

        // The size flag of the header is set by then, and its reserved bit must be zero.
        return units.count > second and (units[second] == 0x0A or units[second] == 0x0E)
    }

    // Reports whether `head` is the beginning of an Annex B stream.
    private func startsAnnexB(head: [..] const u8)->bool
    {
        func probe(head: [..] const u8)->bool fail
        {
            var position = 0_u64
            let temporal = try readAnnexSize(head, ref position)
            let outer    = position
            let frame    = try readAnnexSize(head, ref position)
            let inner    = position
            if frame > temporal or inner - outer > temporal - frame
            {
                return false
            }

            // The first unit is an empty delimiter, and the second one a sequence header.
            let delimiter = try takeAnnexBytes(head, ref position)
            var end       = 0_u64
            let unit      = try readUnit(delimiter, ref end)
            if unit.kind != TemporalDelimiterUnit or unit.payload.count or delimiter[0] & 1
            {
                return false
            }

            let start = position
            let size  = try readAnnexSize(head, ref position)
            return size > 1 and
                   position - inner <= frame and
                   size <= frame - (position - inner) and
                   position > start and
                   position < head.count and
                   (head[position] & 0xF9) == (SequenceHeaderUnit << 3)
        }

        return catch probe(head) orelse false
    }
}

impl IDecoder for ElementaryReader
{
    mtd impl format()->StreamFormat => {"AV1 video stream", ".obu;.av1"}

    mtd impl open(source: *ByteSource)->StreamInfo fail
    {
        let head = try source.peek(Math.min(source.size(), 64))
        .video.isAnnexB = not startsSequence(head) and startsAnnexB(head)

        var index: PacketIndex
        if .video.isAnnexB
        {
            try .indexAnnexB(source, ref index)
        }
        else
        {
            try .indexUnits(source, ref index)
        }

        index.finish()
        if index.frames.isEmpty()
        {
            fail InvalidFormatError{"AV1 stream has no displayed picture"}
        }

        let first    = index.undisplayed.count and index.frames[0].undisplayedBefore ? index.undisplayed[0] : index.frames[0]
        let units    = try .readUnits(source, first)
        let sequence = try readSequence(units)
        let size     = try readPictureSize(units)
        try .video.open(index.frames.toSlice(), [], Configuration{}, size.width, size.height, index.undisplayed.toSlice())
        return {
            width: size.width,
            height: size.height,
            codecName: "AV1",
            frameRate: try pictureRate(ref sequence),
            frameCount: index.frames.count}
    }

    mtd impl seekFrame(_: *ByteSource, index: u64) fail
    {
        if index >= .video.packets.IPictureTrack.frameCount()
        {
            fail BadParameterError{"AV1 frame index exceeds the frame count"}
        }

        .video.packets.IPictureTrack.seekTo(index)
    }

    mtd impl decodeFrame(source: *ByteSource, target: *Image) fail => try .video.IPictureDecoder.decodeNext(source, target)
    mtd impl syncFrameAt(index: u64)->u64 => .video.packets.IPictureTrack.syncRankAt(index)
}

impl IVideoSignatureProbe for ElementaryReader
{
    mtd impl matchesSignature(bytes: [..] const u8)->bool => startsSequence(bytes) or startsAnnexB(bytes)
}

impl IPlanarDecoder for ElementaryReader
{
    mtd impl hasPlanarFrames()->bool => true
    mtd impl decodeFramePlanes(source: *ByteSource, target: *PlanarFrame) fail => try .video.IPictureDecoder.decodeNextPlanes(source, target)
}

impl IDeepDecoder for ElementaryReader
{
    mtd impl decodeFrameDeep(source: *ByteSource, target: *DeepFrame) fail => try .video.IPictureDecoder.decodeNextDeep(source, target)
}
