//! Format: Tags of Flash Video (FLV), Adobe Flash Video File Format Specification version 10.1 and Enhanced RTMP version 2.
//! Supported: H.264, H.265, VP8, VP9 and AV1 pictures, and AAC, MP3, PCM, G.711, AC-3, E-AC-3, Opus and FLAC sound, on several sound tracks, past damaged tags and across joined recordings.
//! Not supported: Sorenson H.263, Screen Video, VP6 and H.266 pictures, Nellymoser, Speex and Flash ADPCM sound, encrypted tags, and picture tracks past the first one.
//! Role: This file places the coded pictures and sound packets of one file on its timeline.
//
#global namespace Flv
#global internal

using Core, Core.Errors, Audio

// Times are in milliseconds.
const ClockRate = 1000_u64

private const FileHeaderSize = 9_u64
const TagHeaderSize          = 11_u64
private const TrailerSize    = 4_u64

private const SoundTag  = 8_u8
private const VideoTag  = 9_u8
private const ScriptTag = 18_u8

// A time that goes back this far on one track starts another recording joined to the first.
private const JoinedRecording = 500_s64

// How much of a damaged file is searched for the next tag.
private const MaxSearchedBytes = 64 * 1024 * 1024_u64

// The most a list of key pictures takes. An hour of them is a hundred times smaller.
private const MaxListSize = 4 * 1024 * 1024_u64

// What `PacketType` states, for the values that pictures and sound share.
private const SequenceStart = 0_u8
private const CodedFrames   = 1_u8

// Codes of Enhanced RTMP.
private const HevcCode = Heif.boxType("hvc1")
private const AvcCode  = Heif.boxType("avc1")
private const Av1Code  = Heif.boxType("av01")
private const Vp8Code  = Heif.boxType("vp08")
private const Vp9Code  = Heif.boxType("vp09")
private const AacCode  = Heif.boxType("mp4a")
private const Mp3Code  = Heif.boxType(".mp3")
private const OpusCode = Heif.boxType("Opus")
private const FlacCode = Heif.boxType("fLaC")
private const Ac3Code  = Heif.boxType("ac-3")
private const Eac3Code = Heif.boxType("ec-3")

private struct TagHeader
{
    type: u8
    size: u64
    time: s64     // In milliseconds.
}

// Bytes of one tag that are still to read.
private struct Body
{
    source: *ByteSource
    end:    u64
}

private impl Body
{
    mtd const left()->u64 => .end - .source.position()

    mtd readInteger(size: u64)->u32 fail
    {
        if size > .left()
        {
            fail InvalidFormatError{"FLV tag is truncated"}
        }

        var result = 0_u32
        for _ in size
        {
            result = (result << 8) | try .source.readByte()
        }

        return result
    }

    mtd skip(size: u64) fail
    {
        if size > .left()
        {
            fail InvalidFormatError{"FLV tag is truncated"}
        }

        try .source.skip(size)
    }
}

// What a picture or sound tag holds for one track.
private struct TrackPacket
{
    type:   u8
    codec:  u32
    track:  u32
    offset: u64
    end:    u64
}

// The pictures of the track that plays.
#[Swag.NoCopy]
struct PictureIndex
{
    isFound:     bool
    track:       u32
    kind:        PictureKind
    unsupported: String     // Name of a codec that has no decoder here, or empty.
    configs:     Array!{Array!{u8}}     // The different decoder configurations.
    current:     u32        // The one in effect, counted from one.
    needsKey:    bool       // Nothing decodes before the next key picture.
    packets:     PacketIndex
    others:      Array!{u32}     // Tracks that do not play.
    last:        s64
    hasOffsets:  bool     // A picture states another time than that of its tag.
}

#[Swag.NoCopy]
struct SoundIndex
{
    track:      u32
    codec:      u32
    name:       String     // Name of the codec.
    isPlayable: bool
    isForeign:  bool     // The last configuration is not the one the decoder is set up with.
    sound:      TimedSound
    last:       s64
}

#[Swag.NoCopy]
struct Index
{
    pictures:    PictureIndex
    sounds:      Array!{*SoundIndex}
    skipsSounds: bool
    keyframes:   Array!{Keyframe}     // Where the file says its key pictures are.
    shift:       s64     // Added to the times of a recording joined to the first.
    newest:      s64
    isSoundOnly: bool     // The header declares sound and no pictures.
    position:    u64      // Of the first tag that was not read.
}

// Reads a tag header, or gives a zero type for bytes that are not one.
private func readTagHeader(bytes: [..] const u8)->TagHeader
{
    // Two reserved bits are zero, and the third says that a filter encrypts the tag.
    let type = bytes[0] & 0x1F
    if bytes[0] & 0xC0 or
       (type != SoundTag and type != VideoTag and type != ScriptTag) or
       bytes[8] or
       bytes[9] or
       bytes[10]
    {
        return {}
    }

    let size = Math.make32(0, bytes[1], bytes[2], bytes[3])
    let time = Math.make32(bytes[7], bytes[4], bytes[5], bytes[6])
    return {bytes[0], size, cast(s64, cast #bit(s32, time))}
}

private func pictureKind(codec: u32)->struct { isKnown: bool, kind: PictureKind }
{
    switch codec
    {
    case AvcCode:  return {true, .Avc}
    case HevcCode: return {true, .Hevc}
    case Av1Code:  return {true, .Av1}
    case Vp8Code:  return {true, .Vp8}
    case Vp9Code:  return {true, .Vp9}
    default:       return {false, .Avc}
    }
}

// Names a picture codec of the original format.
private func legacyPictureName(codec: u32)->String
{
    switch codec
    {
    case 1:    return String.from("JPEG")
    case 2:    return String.from("Sorenson H.263")
    case 3, 6: return String.from("Screen Video")
    case 4, 5: return String.from("VP6")
    default:   return Format.toString("FLV codec %", codec)
    }
}

impl Index
{
    mtd opDrop()
    {
        for sound in .sounds
        {
            Memory.delete(sound)
        }
    }

    // Reads every tag of the file. The last one of a prefix is normally cut.
    mtd build(source: *ByteSource, isPrefix: bool) fail
        where ends .pictures.packets.frames
        where ends .pictures.packets.undisplayed
    {
        let header = (try source.peek(FileHeaderSize))[until FileHeaderSize]
        if not Utf8.startsWith(header, "FLV")
        {
            fail InvalidFormatError{"file has no FLV header"}
        }

        const FlagsAt    = 4_u64
        const PicturesOn = 1_u8
        const SoundsOn   = 4_u8
        .isSoundOnly = header[FlagsAt] & (PicturesOn | SoundsOn) == SoundsOn

        // The size of the tag before the first one, which is zero, follows the header.
        .position = Math.max(cast(u64, Math.make32(header[5], header[6], header[7], header[8])), FileHeaderSize) + TrailerSize
        try .readTags(source, Swag.S64.Max, isPrefix)
        if isPrefix and not .pictures.packets.frames.isEmpty()
        {
            try .pictures.packets.keepWholeGroups()
        }
    }

    // Continues the index `known` of the beginning of the file with the tag at `position`, up to the pictures
    // of the time `last`.
    mtd buildPart(source: *ByteSource, known: *const Index, position: u64, last: s64) fail
    {
        let from = ref known.pictures
        .skipsSounds       = true
        .position          = position
        .shift             = known.shift
        .newest            = Swag.S64.Min / 2
        .pictures.last     = .newest
        .pictures.isFound  = true
        .pictures.track    = from.track
        .pictures.kind     = from.kind
        .pictures.current  = from.current
        .pictures.needsKey = true
        for config in from.configs
        {
            var copy: Array!{u8}
            copy.add(config.toSlice())
            .pictures.configs.add(#move copy)
        }

        try .readTags(source, last, isPrefix: false)
        .pictures.dropLeading()
    }

    // Reads the tags from `position` on, up to the first picture stored later than the time `last`.
    private mtd readTags(source: *ByteSource, last: s64, isPrefix: bool) fail
    {
        var searched = 0_u64
        while .position + TagHeaderSize <= source.size() and .pictures.last <= last
        {
            let position = .position
            try source.seek(position)
            let tag  = readTagHeader(try source.peek(TagHeaderSize))
            let body = position + TagHeaderSize
            if isPrefix and tag.type and tag.size > source.size() - body
            {
                break
            }

            if not tag.type or not try isWhole(source, body, tag.size)
            {
                .position = try findTag(source, position + 1, ref searched)
                continue
            }

            if tag.type & 0x20
            {
                fail UnsupportedFormatError{"FLV file is encrypted"}
            }

            // A damaged tag costs what it holds.
            try source.seek(body)
            var content = Body{source, body + tag.size}
            if tag.type == VideoTag
            {
                catch .readVideoTag(ref content, tag.time)
            }
            else if tag.type == SoundTag and not .skipsSounds
            {
                catch .readSoundTag(ref content, tag.time)
            }
            else if tag.type == ScriptTag and .keyframes.isEmpty() and tag.size <= MaxListSize
            {
                .keyframes = catch readKeyframes((try source.peek(tag.size))[until tag.size]) orelse {}
            }

            .position = body + tag.size + TrailerSize
        }

        .pictures.packets.finish()
        if .pictures.hasOffsets
        {
            return
        }

        if .pictures.kind == .Avc
        {
            var pairing: H264.FieldPairing
            .pictures.orderFrames(source, ref pairing)
        }
        else if .pictures.kind == .Hevc
        {
            var reader: Hevc.OrderReader
            .pictures.orderFrames(source, ref reader)
        }
    }

    // Returns the position of a tag stored at the time `wanted` or shortly before, past what this index
    // covers, or zero when nothing tells.
    mtd const locate(source: *ByteSource, wanted: s64, cancel: maybe *u32)->u64 fail
    {
        // The list of the file, when the tag it names is there with the time it states.
        const MaxListError = 1000_s64
        let raw   = wanted - .shift
        var count = 0_u64
        while count < .keyframes.count and .keyframes[count].time <= raw
        {
            count += 1
        }

        if count
        {
            let entry = .keyframes[count - 1]
            let tag   = try tagAt(source, entry.position)
            if tag.type == VideoTag and Math.abs(tag.time - entry.time) <= MaxListError
            {
                return entry.position
            }
        }

        // Tags are stored in the order of their times. Close is where reading what is between costs
        // less than searching on.
        const CloseBytes = 256 * 1024_u64
        const CloseTime  = 500_s64
        const MaxProbe   = 4 * 1024 * 1024_u64
        var low     = .position
        var lowTime = .pictures.last - .shift
        var high    = source.size()
        while high - Math.min(low, high) > CloseBytes and raw - lowTime > CloseTime
        {
            try checkCancelled(cancel)
            let middle   = low + (high - low) / 2
            var searched = MaxSearchedBytes - MaxProbe
            var place    = try findTag(source, middle, ref searched)
            var tag      = try tagAt(source, place)
            while tag.type == ScriptTag and place < high
            {
                // It states no time.
                place += TagHeaderSize + tag.size + TrailerSize
                tag   = try tagAt(source, place)
            }

            if place >= high or tag.time > raw or not tag.type
            {
                high = middle
                continue
            }

            low     = place
            lowTime = tag.time
        }

        return low < source.size() ? low : 0
    }

    // Returns the time of the last tags of the file, or zero when none is found.
    mtd const lastTime(source: *ByteSource)->s64 fail
    {
        const TailBytes = 1024 * 1024_u64
        var searched = MaxSearchedBytes - 2 * TailBytes
        var position = try findTag(source, source.size() - Math.min(source.size(), TailBytes), ref searched)
        var last     = 0_s64
        while position < source.size()
        {
            let tag = try tagAt(source, position)
            if not tag.type
            {
                break
            }

            last     = tag.type == ScriptTag ? last : tag.time + .shift
            position += TagHeaderSize + tag.size + TrailerSize
        }

        return last
    }

    private func tagAt(source: *ByteSource, position: u64)->TagHeader fail
    {
        if position >= source.size() or source.size() - position < TagHeaderSize
        {
            return {}
        }

        try source.seek(position)
        return readTagHeader(try source.peek(TagHeaderSize))
    }

    // Tells whether the tag whose content is at `body` ends where another one or the file does.
    // Some writers get the size that follows a tag wrong.
    private func isWhole(source: *ByteSource, body, size: u64)->bool fail
    {
        if size > source.size() - body
        {
            return false
        }

        let end  = body + size
        let left = source.size() - end
        if left < TrailerSize + TagHeaderSize
        {
            return true
        }

        try source.seek(end)
        let bytes = try source.peek(TrailerSize + TagHeaderSize)
        return Math.make32(bytes[0], bytes[1], bytes[2], bytes[3]) == size + TagHeaderSize or
               readTagHeader(bytes[TrailerSize to]).type != 0
    }

    // Returns the position of the next tag that its own size confirms, or the end of the file.
    private func findTag(source: *ByteSource, start: u64, searched: *u64)->u64 fail
    {
        var position = start
        while position + TagHeaderSize <= source.size() and deref searched < MaxSearchedBytes
        {
            try source.seek(position)
            let bytes = try source.peek(TagHeaderSize)
            var at    = 0_u64
            var tag: TagHeader
            while at + TagHeaderSize <= bytes.count
            {
                tag = readTagHeader(bytes[at to])
                if tag.type
                {
                    break
                }

                at += 1
            }

            deref searched += at + 1
            position       += at
            if not tag.type
            {
                continue
            }

            // Reading elsewhere costs a whole window of the source.
            deref searched += ByteSource.WindowSize
            let end = position + TagHeaderSize + tag.size
            if end + TrailerSize <= source.size()
            {
                try source.seek(end)
                if try source.readBigEndian!{u32}() == tag.size + TagHeaderSize
                {
                    return position
                }
            }

            position += 1
        }

        return source.size()
    }

    // Returns the time of a tag on the timeline of the whole file. `last` is that of its track.
    private mtd placeTime(time: s64, last: *s64)->s64
    {
        if time + .shift < deref last - JoinedRecording
        {
            .shift = .newest - time
        }

        let placed = time + .shift
        deref last = placed
        .newest    = Math.max(.newest, placed)
        return placed
    }

    // Skips the modifiers of an extended packet and returns the packet type after them.
    private func readPacketType(body: *Body, first: u8)->u8 fail
    {
        const Modifier = 7_u8
        var type = first
        while type == Modifier
        {
            var size = try body.readInteger(1) + 1
            if size == 256
            {
                size = try body.readInteger(2) + 1
            }

            try body.skip(size)
            type = cast(u8, try body.readInteger(1) & 15)
        }

        return type
    }

    // Lists what an extended packet holds for each track. Its first four bits gave `first`.
    private func readTracks(body: *Body, first, multitrack: u8)->Array!{TrackPacket} fail
    {
        const OneTrack   = 0_u32
        const ManyCodecs = 2_u32
        const CodecSize  = 4_u64
        var result: #returntype
        let type = try readPacketType(body, first)
        if type != multitrack
        {
            let codec = try body.readInteger(CodecSize)
            result.add({type, codec, 0, body.source.position(), body.end})
            return result
        }

        let layout = try body.readInteger(1)
        let shape  = layout >> 4
        var codec  = shape == ManyCodecs ? 0_u32 : try body.readInteger(CodecSize)
        while body.left()
        {
            if shape == ManyCodecs
            {
                codec = try body.readInteger(CodecSize)
            }

            let track = try body.readInteger(1)
            let size  = shape == OneTrack ? body.left() : cast(u64, try body.readInteger(3))
            let start = body.source.position()
            try body.skip(size)
            result.add({cast(u8, layout & 15), codec, track, start, start + size})
        }

        return result
    }

    private mtd readVideoTag(body: *Body, time: s64) fail
    {
        const KeyFrame   = 1_u8
        const Generated  = 4_u8
        const Command    = 5_u8
        const Multitrack = 6_u8
        const LegacyAvc  = 7_u32
        let first     = cast(u8, try body.readInteger(1))
        let frameType = (first >> 4) & 7
        let isKey     = frameType == KeyFrame or frameType == Generated
        if frameType == Command
        {
            return
        }

        if first & 0x80
        {
            for packet in try readTracks(body, first & 15, Multitrack)
            {
                let known = pictureKind(packet.codec)
                if .selectPictures(packet.track, known.kind, known.isKnown ? String{} : Mp4.describeId(packet.codec))
                {
                    try .addPicture(body.source, packet, isKey, time)
                }
            }

            return
        }

        let codec = cast(u32, first & 15)
        if not .selectPictures(0, .Avc, codec == LegacyAvc ? String{} : legacyPictureName(codec))
        {
            return
        }

        // Every packet states an offset to its time, and only that of a picture has a meaning.
        let type = cast(u8, try body.readInteger(1))
        if type != CodedFrames
        {
            try body.skip(3)
        }

        try .addPicture(body.source, {type, AvcCode, 0, body.source.position(), body.end}, isKey, time)
    }

    // Tells whether the pictures of `track` are the ones that play. The first track does, unless it
    // has no decoder and another one has.
    private mtd selectPictures(track: u32, kind: PictureKind, unsupported: String)->bool
    {
        with .pictures
        {
            let replaces = not .unsupported.isEmpty() and unsupported.isEmpty()
            if not .isFound or replaces
            {
                if .isFound and .track != track
                {
                    .others.add(.track)
                }

                let known = Slice.findLinear(.others.toSlice(), track)
                if known != Swag.U64.Max
                {
                    .others.removeAt(known)
                }

                .isFound     = true
                .track       = track
                .kind        = kind
                .unsupported = unsupported
            }

            if .track != track
            {
                if not Slice.contains(.others.toSlice(), track)
                {
                    .others.add(track)
                }

                return false
            }

            return .unsupported.isEmpty() and unsupported.isEmpty() and .kind == kind
        }
    }

    private mtd addPicture(source: *ByteSource, packet: TrackPacket, isKey: bool, time: s64) fail
    {
        const MaxConfigs     = 1024_u64
        const PlainFrames    = 3_u8
        const MaxDecodeAhead = 0x800000_u32
        let pictures   = ref .pictures
        let reorders   = pictures.kind == .Avc or pictures.kind == .Hevc
        let placed     = .placeTime(time, ref pictures.last)
        var sampleTime = placed
        var body       = Body{source, packet.end}
        try source.seek(packet.offset)
        if packet.type == SequenceStart
        {
            let size   = body.left()
            let config = (try source.peek(size))[until size]
            for known, index in pictures.configs where Slice.equals(known.toSlice(), config)
            {
                pictures.current = cast(u32, index) + 1
                return
            }

            // Only the parameter sets of H.264 and H.265 follow the configuration along the track.
            if pictures.configs.count == (reorders ? MaxConfigs : 1)
            {
                return
            }

            if reorders
            {
                discard try Mp4.framedParameterSets(pictures.kind, config)
            }

            var kept: Array!{u8}
            kept.add(config)
            pictures.configs.add(#move kept)
            pictures.current = cast(u32, pictures.configs.count)
            return
        }

        if packet.type != CodedFrames and packet.type != PlainFrames
        {
            return
        }

        if packet.type == CodedFrames and reorders
        {
            let offset = try body.readInteger(3)
            sampleTime += cast(s64, offset) - (offset & MaxDecodeAhead ? 0x1000000 : 0)
            pictures.hasOffsets = pictures.hasOffsets or offset != 0
        }

        let size = body.left()
        if not size or (reorders and pictures.configs.isEmpty()) or (pictures.needsKey and not isKey)
        {
            return
        }

        pictures.needsKey = false

        let sample = SampleEntry{offset: source.position(), size: size, presentationTime: sampleTime, parameterSets: pictures.current}
        if reorders
        {
            try pictures.packets.place({showsPicture: true, startsWithKey: isKey}, sample)
        }
        else
        {
            try pictures.packets.add(pictures.kind, (try source.peek(size))[until size], sample)
        }
    }

    private mtd readSoundTag(body: *Body, time: s64) fail
    {
        const Extended   = 9_u32
        const Multitrack = 5_u8
        const LegacyAac  = 10_u32
        let first  = try body.readInteger(1)
        let format = first >> 4
        if format == Extended
        {
            for packet in try readTracks(body, cast(u8, first & 15), Multitrack)
            {
                try .addSound(body.source, packet, time)
            }

            return
        }

        // AAC states the rest of its format in its own configuration.
        let isAac = format == LegacyAac
        let type  = isAac ? cast(u8, try body.readInteger(1)) : CodedFrames
        try .addSound(body.source, {type, isAac ? AacCode : first, 0, body.source.position(), body.end}, time)
    }

    private mtd addSound(source: *ByteSource, packet: TrackPacket, time: s64) fail
    {
        let index   = .soundTrack(packet.track, packet.codec)
        let sound   = ref index.sound
        let seconds = cast(f64, .placeTime(time, ref index.last)) / cast(f64, ClockRate)
        let size    = packet.end - packet.offset
        if not index.isPlayable or index.codec != packet.codec or not size
        {
            return
        }

        try source.seek(packet.offset)
        let bytes = (try source.peek(size))[until size]
        if packet.type == SequenceStart
        {
            try index.configure(source, bytes)
            return
        }

        if packet.type != CodedFrames or index.isForeign
        {
            return
        }

        let sampleBits = Audio.pcmSampleBits(sound.encoding)
        if sampleBits
        {
            let frameSize = cast(u64, sound.channels * sampleBits / 8)
            let frames    = size / frameSize
            if frames
            {
                sound.add({packet.offset, cast(u32, frames * frameSize), cast(u32, frames)}, seconds)
            }

            return
        }

        if Audio.packetEncodingNeedsConfig(sound.encoding)
        {
            if sound.sampleRate
            {
                sound.add({packet.offset, cast(u32, size), try Audio.packetFrameCount(sound.encoding, bytes)}, seconds)
            }

            return
        }

        // A packet can hold several frames, which describe themselves.
        var offset = 0_u64
        var start  = seconds
        while offset < size
        {
            let frame = try Audio.elementaryFrame(sound.encoding, bytes[offset to])
            if frame.byteSize > size - offset
            {
                return
            }

            if sound.isEmpty()
            {
                sound.sampleRate  = frame.sampleRate
                sound.channels    = frame.channels
                sound.speakerMask = frame.speakerMask
            }

            if frame.sampleFrames and
               frame.sampleRate == sound.sampleRate and
               frame.channels == sound.channels
            {
                sound.add({packet.offset + offset, frame.byteSize, frame.sampleFrames}, start)
                start += cast(f64, frame.sampleFrames) / cast(f64, frame.sampleRate)
            }

            offset += frame.byteSize
        }
    }

    // Returns the sound track of that number, which `codec` describes when it is new: a code of
    // Enhanced RTMP, or the first byte of a sound tag.
    private mtd soundTrack(track, codec: u32)->*SoundIndex
    {
        for sound in .sounds where sound.track == track
        {
            return sound
        }

        let result = Memory.new!{SoundIndex}()
        result.track = track
        result.codec = codec
        result.describe()
        .sounds.add(result)
        return result
    }
}

impl PictureIndex
{
    // Leaves out the pictures shown before the first one, which decode from others that are not there.
    private mtd dropLeading()
    {
        var kept   = 0_u64
        let frames = ref .packets.frames
        for index in frames.count where not index or frames[index].presentationTime > frames[0].presentationTime
        {
            if kept != index
            {
                frames[kept] = frames[index]
            }

            kept += 1
        }

        frames.resize(kept)
    }

    // Places pictures whose tags state no offset at all: they share the times of the tags out in the order that
    // `reader` finds in their slices, group by group.
    private mtd orderFrames(source: *ByteSource, reader: ISampleOrder)
    {
        var orders: Array!{s64}
        var current = 0_u32
        var first   = 0_u64
        let frames  = ref .packets.frames
        for index in frames.count
        {
            let entry = frames[index]
            if entry.parameterSets != current
            {
                current = entry.parameterSets
                catch reader.takeConfiguration(.configs[current - 1].toSlice())
            }

            let order = reader.canReorder() ? reader.readOrder(source, entry) : SampleOrder{}
            if order.startsGroup
            {
                .shareTimes(first, orders.toSlice())
                orders.clear()
                first = index
            }

            orders.add(order.value)
        }

        .shareTimes(first, orders.toSlice())
    }

    // Shares the times of the frames from `first` on out in the order of `orders`.
    private mtd shareTimes(first: u64, orders: [..] const s64)
    {
        var ranks, times: Array!{s64}
        var isSorted = true
        for order, index in orders
        {
            isSorted = isSorted and (not index or orders[index - 1] <= order)
            ranks.add(cast(s64, index))
            times.add(.packets.frames[first + index].presentationTime)
        }

        if isSorted
        {
            return
        }

        ranks.sort(func|orders|(a, b) => orders[a] == orders[b] ? a <=> b : orders[a] <=> orders[b])
        for rank, index in ranks
        {
            .packets.frames[first + cast(u64, rank)].presentationTime = times[index]
        }
    }
}

impl SoundIndex
{
    // Takes what the codec alone tells about the sound.
    private mtd describe()
    {
        .isPlayable = true
        switch .codec
        {
        case AacCode:
            .setCodec("AAC", .AacLc)

        case Mp3Code:
            .setCodec("MP3", .Mp3)

        case OpusCode:
            .setCodec("Opus", .Opus)

        case FlacCode:
            .setCodec("FLAC", .Flac)

        case Ac3Code:
            .setCodec("AC-3", .Ac3)

        case Eac3Code:
            .setCodec("E-AC-3", .Eac3)

        default:
            if .codec > Swag.U8.Max
            {
                .isPlayable = false
                .name       = Mp4.describeId(.codec)
                return
            }

            // The format, then the rate, the size and the number of channels.
            let isDeep = (.codec & 2) != 0
            .sound.sampleRate = 44_100_u32 >> (3 - ((.codec >> 2) & 3))
            .sound.channels   = (.codec & 1) + 1
            switch .codec >> 4
            {
            case 0, 3:
                .setCodec("PCM", isDeep ? .Pcm16 : .Pcm8)

            case 2, 14:
                .setCodec("MP3", .Mp3)

            case 7, 8:
                .setCodec("G.711", (.codec >> 4) == 7 ? .ALaw : .MuLaw)
                .sound.sampleRate = 8000

            default:
                .isPlayable = false
                switch .codec >> 4
                {
                case 1:       .name = String.from("Flash ADPCM")
                case 4, 5, 6: .name = String.from("Nellymoser")
                case 11:      .name = String.from("Speex")
                default:      .name = Format.toString("FLV sound codec %", .codec >> 4)
                }
            }
        }
    }

    private mtd setCodec(name: string, encoding: SoundFileEncoding)
    {
        .name = String.from(name)
        .sound.encoding = encoding
    }

    // Takes the decoder configuration `config`. A track keeps its first one, and packets that come
    // with another one are not heard.
    private mtd configure(source: *ByteSource, config: [..] const u8) fail
    {
        const OpusHeadSize = 19_u64
        const FlacInfoSize = 42_u64
        let sound = ref .sound
        if sound.config.count
        {
            .isForeign = not Slice.equals(sound.config.toSlice(), config)
            return
        }

        // Reading the packets a source holds can move the bytes of `config`.
        sound.config.add(config)
        let stored = sound.config.toSlice()
        switch sound.encoding
        {
        case .AacLc:
            let format = catch Audio.aacFormat(stored, source, []) orelse {}
            if not format.coreSampleRate
            {
                .isPlayable = false
                return
            }

            sound.sampleRate = format.coreSampleRate
            sound.channels   = format.coreChannels

        case .Opus:
            if stored.count >= OpusHeadSize
            {
                sound.sampleRate = 48_000
                sound.channels   = stored[9]
                sound.priming    = Math.make16(stored[11], stored[10])
            }

        default:
            if sound.encoding == .Flac and stored.count >= FlacInfoSize
            {
                sound.sampleRate = Math.make32(0, stored[18], stored[19], stored[20]) >> 4
                sound.channels   = ((stored[20] >> 1) & 7) + 1
            }
        }
    }
}
