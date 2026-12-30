//! Format: Data packets of an Advanced Systems Format (ASF) file.
//! Supported: Single, multiple and compressed payloads, objects split over packets, and damaged packets, which cost what they hold.
//! Not supported: Payload extensions, and sound whose bytes are spread over several packets.
//! Role: This file finds the pictures and the sound of every stream of an ASF file.
//
#global #[Swag.StrictSafety]
#global namespace Asf
#global internal

using Core, Core.Errors, Audio

const ClockRate = 1000_u64

private const MaxPicture = 64 * 1024 * 1024_u32

// Codecs of WAVE descriptions that this file names or treats on their own.

// A part of an object, as a payload holds it.
private struct Payload
{
    stream: u32
    isKey:  bool
    object: u32     // Number of the object, which counts up to 255.
    offset: u32     // Of the part within the object.
    size:   u32     // Of the object.
    time:   s64
    at:     u64     // Of the part in the file.
    count:  u64
}

// Collects the objects of one stream. An object that lacks a part is left out.
private struct ObjectAssembler
{
    layout:   MpegPs.StreamLayout     // The parts in the order of the file.
    current:  Payload     // First part of the object in progress.
    start:    u64         // Where the object starts in `layout`.
    received: u32
    isOpen:   bool
    last:     u32     // Number of the last object seen.
    hasLast:  bool
}

impl ObjectAssembler
{
    // Takes a part and tells whether it completes an object. `lost` counts the objects before this one
    // that did not arrive whole.
    private mtd accept(payload: Payload, lost: *u32)->bool
    {
        if .isOpen and
           (payload.object != .current.object or
            payload.offset != .received or
            payload.size != .current.size)
        {
            deref lost += 1
            .isOpen    = false
        }

        if not .isOpen
        {
            if payload.offset or not payload.size
            {
                return false
            }

            if .hasLast
            {
                deref lost += (payload.object - #wrap .last - #wrap 1) & 0xFF
            }

            .isOpen   = true
            .hasLast  = true
            .last     = payload.object
            .current  = payload
            .start    = .layout.count
            .received = 0
        }

        if payload.count > .current.size - .received
        {
            deref lost += 1
            .isOpen    = false
            return false
        }

        .layout.append({offset: payload.at, size: payload.count})
        .received += cast(u32, payload.count)
        if .received != .current.size
        {
            return false
        }

        .isOpen = false
        return true
    }
}

#[Swag.NoCopy]
struct PictureIndex
{
    stream:   u64     // Rank in the header, counted from one, or zero when no picture stream has a decoder.
    objects:  ObjectAssembler
    samples:  Array!{SampleEntry}
    isBroken: bool     // Pictures were lost since the last key picture.
}

// Where an object of a stream of sound starts, and its time.
private struct SoundMark
{
    offset: u64
    size:   u32
    time:   s64
}

#[Swag.NoCopy]
struct SoundObjects
{
    objects: ObjectAssembler
    marks:   Array!{SoundMark}
}

#[Swag.NoCopy]
struct SoundIndex
{
    number:     u32     // Number of its stream.
    language:   u32     // Place of its language in the header.
    name:       String
    isPlayable: bool
    obstacle:   TrackObstacle     // Why it is not, as the header tells.
    using payload: SoundObjects
    sound:      TimedSound
}

#[Swag.NoCopy]
struct Index
{
    header:      Header
    pictures:    PictureIndex
    sounds:      Array!{Own!{SoundIndex}}
    skipsSounds: bool
}

// Names a picture codec.
func pictureCodecName(compression: u32)->String
{
    switch Mp4.describeId(Swag.byteSwap(Video.upperFourCc(compression))).toString()
    {
    case "WVC1":                 return String.from("VC-1")
    case "WMV3":                 return String.from("Windows Media Video 9")
    case "WMV1":                 return String.from("Windows Media Video 7")
    case "WMV2":                 return String.from("Windows Media Video 8")
    case "WMVA":                 return String.from("Windows Media Video 9 Advanced Profile (beta)")
    case "WMVP", "WVP2":         return String.from("Windows Media Video 9 Image")
    case "MPG4", "MP42", "MP43": return String.from("Microsoft MPEG-4")
    case "MSS1", "MSS2":         return String.from("Windows Media Screen")
    default:                     return Mp4.describeId(Swag.byteSwap(compression))
    }
}

impl SoundIndex
{
    // Takes what the header states about the codec.
    private mtd describe(stream: *const Stream)
    {
        .number   = stream.number
        .language = stream.language
        with .sound
        {
            .sampleRate = stream.sampleRate
            .channels   = stream.channels
            .encoding   = Wav.formatEncoding(stream.formatTag, stream.sampleBits)
        }

        .name = Video.waveCodecName(stream.formatTag, stream.sampleBits)
        switch stream.formatTag
        {
        case Video.WaveTagAac: .sound.encoding = .AacLc
        case Video.WaveTagAc3: .sound.encoding = .Ac3
        case Video.WaveTagDts: .sound.encoding = .Dts
        }

        let encoding = .sound.encoding
        let hasShape = stream.sampleRate != 0 and stream.channels != 0
        .isPlayable = hasShape and
                      stream.span == 1 and
                      not stream.isEncrypted and
                      (Audio.pcmSampleBits(encoding) != 0 or
                       encoding == .Mp2 or
                       encoding == .Mp3 or
                       encoding == .Ac3 or
                       encoding == .Dts or
                       (encoding == .AacLc and stream.config.count != 0))
        .obstacle = .isPlayable ? .None : stream.isEncrypted ? .Protection : .Codec
        if .isPlayable and encoding == .AacLc
        {
            .sound.config = stream.config
        }
    }
}

impl SoundObjects
{
    // Finds the packets of the codec in the objects, which need not hold a whole number of them.
    private mtd const findPackets(source: *const ByteSource, sound: *TimedSound) fail
        where ends sound.anchors
        where sound.anchors apart from me, source
        where ends sound.packets
        where sound.packets apart from me, source
    {
        let encoding = sound.encoding
        let bits     = Audio.pcmSampleBits(encoding)
        if bits
        {
            let frameSize = sound.channels * bits / 8
            for mark in .marks where mark.size >= frameSize
            {
                let frames  = mark.size / frameSize
                let seconds = cast(f64, mark.time) / cast(f64, ClockRate)
                sound.add({mark.offset, frames * frameSize, frames}, seconds)
            }

            return
        }

        var stream = try source.openLayout(ref .objects.layout, .ReadWrite | .Delete)
        if encoding == .AacLc
        {
            let format = try Audio.aacFormat(sound.config.toSlice(), ref stream, [])
            sound.sampleRate = format.coreSampleRate
            sound.channels   = format.coreChannels
            for mark in .marks
            {
                sound.add({mark.offset, mark.size, format.coreFrames}, cast(f64, mark.time) / cast(f64, ClockRate))
            }

            return
        }

        // Frames that describe themselves follow one another whatever the objects.
        var position = 0_u64
        var mark     = 0_u64
        var seconds  = 0_f64
        var isFirst  = true
        while position + 4 <= stream.size()
        {
            try stream.seek(position)
            let left  = stream.size() - position
            let bytes = try stream.peek(Math.min(left, Audio.ElementaryFrameHeaderBytes))
            let frame = catch Audio.elementaryFrame(sound.encoding, bytes) orelse {}
            if not frame.byteSize or not frame.sampleFrames
            {
                position += Math.max(frame.byteSize, 1)
                continue
            }

            if frame.byteSize > left
            {
                break
            }

            if isFirst
            {
                sound.sampleRate  = frame.sampleRate
                sound.channels    = frame.channels
                sound.speakerMask = frame.speakerMask
                isFirst            = false
            }

            // The time of an object is that of the first frame that starts in it.
            while mark < .marks.count and .marks[mark].offset <= position
            {
                if mark + 1 == .marks.count or .marks[mark + 1].offset > position
                {
                    seconds = cast(f64, .marks[mark].time) / cast(f64, ClockRate)
                }

                mark += 1
            }

            if frame.sampleRate == sound.sampleRate and frame.channels == sound.channels
            {
                sound.add({position, frame.byteSize, frame.sampleFrames}, seconds)
                seconds += cast(f64, frame.sampleFrames) / cast(f64, frame.sampleRate)
            }

            position += frame.byteSize
        }
    }

    // Opens the track, which borrows this index from then on.
    mtd open(source: *const ByteSource, sound: *TimedSound, origin: f64)->SoundFile fail
        where ends sound.anchors
        where sound.anchors apart from me, source
        where ends sound.packets
        where sound.packets apart from me, source
        where result from .objects.layout
    {
        try .findPackets(source, sound)
        if sound.isEmpty()
        {
            fail InvalidFormatError{"ASF sound stream has no packet"}
        }

        return try sound.open(source.path(), origin, ref .objects.layout)
    }
}

impl Index
{
    // Reads the headers, and chooses the streams to open.
    mtd readHeader(source: *ByteSource) fail
        where ends .sounds
        where ends source.window
        where ends .header
        where .header apart from source
    {
        try .header.read(source)
        if .header.isProtected
        {
            fail UnsupportedFormatError{"ASF file is protected by Windows Media DRM"}
        }

        .selectStreams()
    }

    // Returns the stream of the pictures to show, or null when none has a decoder.
    mtd const pictureStream()->maybe *const Stream
        where result from .header.streams => .pictures.stream ? ref .header.streams[.pictures.stream - 1] : null

    // Describes the streams of pictures, of which `playing` is the one that plays.
    mtd const listPictures(playing: maybe *const Stream)->Array!{TrackInfo}
    {
        var result: #returntype
        for ref stream in .header.streams where stream.kind == .Picture
        {
            let isPlaying = playing != null and stream.number == playing.number
            let obstacle  = isPlaying ? TrackObstacle.None :
                            stream.isEncrypted ? .Protection :
                            not Video.isVc1FourCc(stream.compression) ? .Codec :
                            playing ? .Unselected : .Data
            result.add(TrackInfo{
                obstacle: obstacle,
                id: stream.number,
                kind: .Picture,
                codecId: pictureCodecName(stream.compression),
                language: .header.languageOf(stream.language),
                isDefault: isPlaying,
                isPlayable: isPlaying})
        }

        return result
    }

    // Reads every packet of the file, whose header is known.
    mtd readPackets(source: *ByteSource) fail
        where ends .pictures.objects.layout.extents
        where ends source.window
        where ends .pictures.objects.layout.marks
        where ends .pictures.samples
        where ends .sounds
    {
        const MaxPacketSize = 16 * 1024 * 1024_u64
        let size = .header.packetSize
        if size > MaxPacketSize
        {
            fail UnsupportedFormatError{"ASF file has packets of more than 16777216 bytes"}
        }

        var packet: Array!{u8}
        packet.resize(size)
        var position = .header.firstPacket
        while size <= .header.dataEnd - position
        {
            // A damaged packet costs what it holds.
            try source.seek(position)
            try source.readExact(packet.toSlice())
            .readPacket(packet.toSlice(), position)
            position += size
        }

        for ref stream in .header.streams where stream.isEncrypted and stream.kind == .Picture and not .pictures.stream
        {
            fail UnsupportedFormatError{"ASF file is protected by Windows Media DRM"}
        }
    }

    // Chooses the largest pictures among the streams that offer the same ones at several bit rates.
    private mtd selectStreams()
    {
        for ref stream, index in .header.streams
        {
            if stream.kind == .Picture
            {
                let isPlayable = Video.isVc1FourCc(stream.compression) and
                                 not stream.isEncrypted and
                                 stream.width > 0 and
                                 stream.height > 0
                let area   = cast(s64, stream.width) * stream.height
                let chosen = .pictureStream()
                if isPlayable and (not chosen or area > cast(s64, chosen.width) * chosen.height)
                {
                    .pictures.stream = index + 1
                }
            }
            else if stream.kind == .Sound and not .skipsSounds
            {
                var sound: SoundIndex
                sound.describe(stream)
                .sounds.add(Own!{SoundIndex}.create(#move sound))
            }
        }
    }

    // Reads the header of a packet and its payloads, which follow it. `at` is its place in the file.
    private mtd readPacket(packet: [..] const u8, at: u64)
    {
        const FieldSizes = [0_u64, 1, 2, 4]
        var fields = FieldReader{packet}
        var flags  = fields.readInteger(1)
        if flags & 0x80
        {
            // Bytes to correct errors with.
            if flags & 0x70
            {
                return
            }

            discard fields.take(flags & 15)
            flags = fields.readInteger(1)
        }

        let properties = fields.readInteger(1)
        var length     = cast(u64, packet.count)
        if (flags >> 5) & 3
        {
            length = fields.readInteger(FieldSizes[(flags >> 5) & 3])
        }

        discard fields.take(FieldSizes[(flags >> 1) & 3])
        let padding = fields.readInteger(FieldSizes[(flags >> 3) & 3])
        discard fields.take(6)

        // A packet shorter than the others is filled up to their size.
        if fields.isShort or
           length > packet.count or
           length < fields.at or
           padding > length - fields.at
        {
            return
        }

        fields.bytes = packet[until length - padding]
        if not (flags & 1)
        {
            .readPayload(ref fields, properties, 0, at)
            return
        }

        let layout = fields.readInteger(1)
        for _ in layout & 0x3F where not fields.isShort
        {
            .readPayload(ref fields, properties, FieldSizes[layout >> 6], at)
        }
    }

    // Reads one payload. `lengthSize` is the size of the field that states its length, or zero when it
    // takes the rest of the packet.
    private mtd readPayload(fields: *FieldReader, properties, lengthSize, at: u64)
    {
        const FieldSizes = [0_u64, 1, 2, 4]
        let number  = fields.readInteger(1)
        var payload = Payload{stream: cast(u32, number & 0x7F), isKey: number & 0x80 != 0}
        payload.object = cast(u32, fields.readInteger(FieldSizes[(properties >> 4) & 3])) & 0xFF
        payload.offset = cast(u32, fields.readInteger(FieldSizes[(properties >> 2) & 3]))
        let extraSize = fields.readInteger(FieldSizes[properties & 3])
        var extra     = FieldReader{fields.take(extraSize)}
        let count     = lengthSize ? fields.readInteger(lengthSize) : fields.left()
        let start     = fields.at
        var data      = FieldReader{fields.take(count)}
        if fields.isShort
        {
            return
        }

        let preroll = cast(s64, .header.preroll & 0xFFFF_FFFF)
        if extraSize != 1
        {
            payload.size  = extra.read32()
            payload.time  = cast(s64, extra.read32()) - preroll
            payload.at    = at + start
            payload.count = count
            if not extra.isShort and count
            {
                .addPart(payload)
            }

            return
        }

        // Whole objects, each after its size, at regular times. The offset states the first one.
        payload.time = cast(s64, payload.offset) - preroll
        let step = cast(s64, extra.readInteger(1))
        payload.offset = 0
        while data.left() and not data.isShort
        {
            let size = data.readInteger(1)
            payload.at    = at + start + data.at
            payload.size  = cast(u32, size)
            payload.count = size
            discard data.take(size)
            if size and not data.isShort
            {
                .addPart(payload)
            }

            payload.object = (payload.object + 1) & 0xFF
            payload.time   += step
        }
    }

    private mtd addPart(payload: Payload)
    {
        var lost    = 0_u32
        let picture = .pictureStream()
        if picture and picture.number == payload.stream
        {
            let pictures = ref .pictures
            let isWhole  = payload.size <= MaxPicture and pictures.objects.accept(payload, ref lost)
            pictures.isBroken = pictures.isBroken or lost != 0
            if not isWhole
            {
                return
            }

            let first = pictures.objects.current
            if first.isKey
            {
                pictures.isBroken = false
            }

            // What follows a lost picture refers to it.
            if not pictures.isBroken
            {
                pictures.samples.add({offset: pictures.objects.start, size: first.size, presentationTime: first.time, isSync: first.isKey})
            }

            return
        }

        for ref track in .sounds where track.get().number == payload.stream and track.get().isPlayable
        {
            let sound = track.getMutable()
            if sound.objects.accept(payload, ref lost)
            {
                let first = sound.objects.current
                sound.marks.add({sound.objects.start, first.size, first.time})
            }
        }
    }
}
