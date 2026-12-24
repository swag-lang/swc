//! Format: Material Exchange Format (MXF) container, operational patterns 1a and Atom.
//! Supported: The pictures of the first track that has a decoder, linear PCM, AES3 and A-law sound of every track, with two tracks of one channel as one sound, frame seeking, and the sound alone of a file whose pictures have no decoder.
//! Not supported: Compressed sound, closed captions and other data tracks, and essence kept in other files.
//! Role: This file opens one MXF file and hands its pictures and its sound over.
//
#global namespace Mxf
#global internal

using Core, Core.Errors, Pixel, Audio

// Reads a Material Exchange Format file.
//
// Every packet gets located, from their keys and lengths alone, those of a long file after it opened. Until
// then its index tables say where a time is. A damaged packet costs the edit unit it belongs to.
#[Swag.NoCopy, Swag.ReflectPublic]
struct Decoder
{
    internal index: TimedIndex!{StreamIndex}
}

// The tracks of a file, or of its beginning, or of the part around a time.
#[Swag.NoCopy]
struct StreamIndex
{
    using stream: TimedStream
    packets:      Index
    coded:        TrackPictures
    tables:       IndexTables     // Read when a time past the index is asked for.
    track:        maybe *const EssenceTrack     // The pictures that play.
    rate:         FrameRate       // Edit units of this track a second.
    reachesEnd:   bool
    pairs:        Array!{*MpegPs.StreamLayout}     // Where the sounds made of two tracks are.
}

// Sets up the sound of `track`. Returns the name of a layout that has no decoder, or nothing.
private func describeSound(source: *ByteSource, track: *const EssenceTrack, sound: *TimedSound)->String fail
{
    const ALawMapping = 0x0A_u8
    let description = track.description
    if not description or not description.soundRate.isValid()
    {
        return String.from("undescribed")
    }

    sound.sampleRate = description.soundRate.numerator() / description.soundRate.denominator()
    sound.channels   = Math.max(description.channels, 1)
    if not sound.sampleRate
    {
        return String.from("undescribed")
    }

    if track.isD10Sound()
    {
        return try describeAes3(source, track, sound)
    }

    // Labels of the compression, SMPTE RP 224.
    let coding       = description.coding
    let isCompressed = coding[8] == 4 and coding[9] == 2 and coding[10] == 2 and coding[11] == 2
    let isBigEndian  = coding[8] == 4 and coding[9] == 2 and coding[10] == 2 and coding[11] == 1 and coding[12] == 0x7E
    if track.containerByte(13) == ALawMapping or (isCompressed and coding[12] == 3 and coding[13] == 1 and coding[14] == 1)
    {
        sound.encoding = .ALaw
        return {}
    }

    if isCompressed
    {
        return String.from("compressed")
    }

    // Samples take whole bytes, whatever their depth.
    var sampleBytes = (description.sampleBits + 7) / 8
    if description.blockAlign and description.blockAlign % sound.channels == 0
    {
        sampleBytes = Math.max(sampleBytes, description.blockAlign / sound.channels)
    }

    switch sampleBytes
    {
    case 1:  sound.encoding = .Pcm8
    case 2:  sound.encoding = isBigEndian ? .Pcm16Be : .Pcm16
    case 3:  sound.encoding = isBigEndian ? .Pcm24Be : .Pcm24
    case 4:  sound.encoding = isBigEndian ? .Pcm32Be : .Pcm32
    default: return Format.toString("PCM of % bytes a sample", sampleBytes)
    }

    return {}
}

// Sets up the sound of the 8-channel AES3 elements of `track`, SMPTE ST 386.
private func describeAes3(source: *ByteSource, track: *const EssenceTrack, sound: *TimedSound)->String fail
{
    const StoredChannels = 8_u32
    if track.elements.isEmpty() or sound.channels > StoredChannels
    {
        return String.from("undescribed")
    }

    // The elements tell which of the channels hold sound. Some writers leave that out.
    let first = try readAes3Element(source, track.elements[0])
    var mask  = first.channelMask
    if Math.countOnes(mask) != sound.channels
    {
        mask = cast(u8, (1_u32 << sound.channels) - 1)
    }

    sound.encoding = .PcmAes3
    sound.config.add(mask)
    return {}
}

// Reads the header of an AES3 element. One that lacks samples has none.
private func readAes3Element(source: *ByteSource, element: Element)->Audio.Aes3Element fail
{
    const HeaderSize = 4_u64
    const FrameSize  = 32_u64
    if element.size < HeaderSize
    {
        return {}
    }

    try source.seek(element.offset)
    let header = try Audio.aes3Element(try source.peek(HeaderSize))
    return header.sampleFrames <= (element.size - HeaderSize) / FrameSize ? header : Audio.Aes3Element{}
}

// Whether the elements of `track`, which hold `sound`, have a place of their own on the timeline. Those that last
// longer than an edit unit follow one another.
private func isPlacedByUnit(track: *const EssenceTrack, sound: *const TimedSound)->bool
{
    if track.elements.count <= 1 or not track.rate.isValid()
    {
        return false
    }

    if sound.encoding == .PcmAes3
    {
        return true
    }

    var size = 0_u64
    for element in track.elements
    {
        size += element.size
    }

    let frameSize = cast(u64, sound.channels) * Audio.pcmSampleBits(sound.encoding) / 8
    let seconds   = cast(f64, size / frameSize) / cast(f64, sound.sampleRate)
    return seconds * track.rate.framesPerSecond() < 1.5 * cast(f64, track.elements.count)
}

// Lists the sound that the elements of `track` hold.
private func placeSound(source: *ByteSource, track: *const EssenceTrack, sound: *TimedSound) fail
{
    const ChunkFrames = 65_536_u64
    let frameSize = cast(u64, sound.channels) * Audio.pcmSampleBits(sound.encoding) / 8
    let isPlaced  = isPlacedByUnit(track, sound)
    for element in track.elements
    {
        if isPlaced and element.unit < track.origin
        {
            continue
        }

        var seconds = isPlaced ? cast(f64, element.unit - track.origin) / track.rate.framesPerSecond() : sound.expected
        if sound.encoding == .PcmAes3
        {
            let header = try readAes3Element(source, element)
            if header.sampleFrames and element.size <= Swag.U32.Max
            {
                sound.add({element.offset, cast(u32, element.size), header.sampleFrames}, seconds)
            }

            continue
        }

        var offset = element.offset
        var left   = element.size / frameSize
        while left
        {
            let count = Math.min(left, ChunkFrames)
            sound.add({offset, cast(u32, count * frameSize), cast(u32, count)}, seconds)
            offset  += count * frameSize
            left    -= count
            seconds = sound.expected
        }
    }
}

// Whether `left` and `right` are the two sides of one recording: tracks of one channel with the same elements.
private func isPair(left: *const EssenceTrack, leftSound: *const TimedSound, right: *const EssenceTrack, rightSound: *const TimedSound)->bool
{
    let isAlike = leftSound.channels == 1 and
                  rightSound.channels == 1 and
                  leftSound.encoding == rightSound.encoding and
                  Audio.pcmSampleBits(leftSound.encoding) != 0 and
                  leftSound.sampleRate == rightSound.sampleRate and
                  left.bodySid == right.bodySid and
                  left.origin == right.origin and
                  left.elements.count == right.elements.count and
                  left.elements.count > 1
    if not isAlike
    {
        return false
    }

    for element, index in left.elements
    {
        let other = right.elements[index]
        if element.unit != other.unit or element.size != other.size
        {
            return false
        }
    }

    return true
}

// Lists the sound of two tracks as the sides of one. `layout` puts them after each other.
private func placePair(left, right: *const EssenceTrack, layout: *MpegPs.StreamLayout, sound: *TimedSound)
{
    let sampleSize = cast(u64, Audio.pcmSampleBits(sound.encoding) / 8)
    let isPlaced   = isPlacedByUnit(left, sound)
    sound.config.add(cast(u8, sound.encoding))
    sound.encoding = .PcmPlanar
    sound.channels = 2
    for element, index in left.elements
    {
        // A packet states its size in 32 bits.
        let count = Math.min(element.size, Swag.U32.Max / 2) / sampleSize
        if not count or (isPlaced and element.unit < left.origin)
        {
            continue
        }

        let start = layout.count
        layout.append({offset: element.offset, size: count * sampleSize})
        layout.append({offset: right.elements[index].offset, size: count * sampleSize})
        let seconds = isPlaced ? cast(f64, element.unit - left.origin) / left.rate.framesPerSecond() : sound.expected
        sound.add({start, cast(u32, count * sampleSize * 2), cast(u32, count)}, seconds)
    }

    sound.layout = layout
}

impl StreamIndex
{
    mtd opDrop()
    {
        // The sounds read through them.
        .sounds.clear()
        for layout in .pairs
        {
            Memory.delete(layout)
        }
    }

    mtd build(source: *ByteSource, isPrefix: bool, options: IndexOptions, cancel: maybe *u32) fail
    {
        discard cancel
        .packets.skipsSounds = options.pictureOnly
        try .packets.build(source, isPrefix)
        try .openTracks(source, isPrefix)
    }

    // The metadata describes the picture tracks, and those of this index have no decoder.
    mtd const holdsSoundAlone()->bool
    {
        var described, found = 0_u32
        for set in .packets.sets where set.isPicture()
        {
            described += 1
        }

        for track in .packets.tracks where track.isPicture()
        {
            found += 1
        }

        return not .track and described <= found and not .packets.sets.isEmpty()
    }

    mtd const estimateEnd(_: *ByteSource)->f64 fail
    {
        var end = 0.0_f64
        for track in .packets.tracks where (.track ? track == .track : track.isSound()) and
                                           track.rate.isValid() and
                                           track.duration > track.origin
        {
            end = Math.max(end, cast(f64, track.duration - track.origin) / track.rate.framesPerSecond())
        }

        return end
    }

    // Opens the first picture track that has a decoder. Returns the name of the codec of the first
    // one when there is none.
    private mtd openPictures(source: *ByteSource, goesOn: bool)->String fail
    {
        var name: String
        for track in .packets.tracks where track.isPicture()
        {
            let found      = try identifyPictures(source, track)
            let isPlayable = not .track and found.unsupported.isEmpty()
            if isPlayable
            {
                .coded.kind   = found.kind
                .coded.isBare = found.isBare
                if found.isBare and not wrapsUnits(track)
                {
                    try .packets.splitClip(source, track)
                }

                .rate = track.rate.isValid() ? track.rate : try FrameRate.create(25, 1)
                try .coded.open(source, track, .rate, ref .stream, goesOn)
                .track = track
            }
            else if name.isEmpty()
            {
                name = found.unsupported
            }

            let codec = isPlayable ? String.from(.info.codecName) : found.unsupported
            .container.tracks.add(TrackInfo{id: track.trackId, kind: .Picture, codecId: codec, isDefault: isPlayable, isPlayable: isPlayable, obstacle: isPlayable ? .None : found.unsupported.isEmpty() ? .Unselected : .Codec})
        }

        return name
    }

    // Opens the sound tracks. One that cannot be read is left out. The two tracks of one channel of a file that has no
    // other one hold the sides of one recording, and play together. Returns the name of a layout that has no decoder.
    private mtd openSounds(source: *ByteSource)->String
    {
        var name:      String
        var described: Array!{TimedSound}
        var tracks:    Array!{*const EssenceTrack}
        var monos:     u32
        for track in .packets.tracks where track.isSound()
        {
            var sound: TimedSound
            var unsupported = catch describeSound(source, track, ref sound) orelse String.from("unreadable")
            monos += sound.channels == 1 ? 1 : 0
            if name.isEmpty()
            {
                name = unsupported
            }

            if not unsupported.isEmpty()
            {
                .container.tracks.add(TrackInfo{id: track.trackId, kind: .Sound, codecId: unsupported, obstacle: .Codec})
                continue
            }

            tracks.add(track)
            described.add(#move sound)
        }

        // The second track of a pair, once the first one plays them both.
        var partner   = Swag.U64.Max
        var pairPlays = false
        for track, index in tracks
        {
            let sound  = ref described[index]
            let codec  = String.from(sound.encoding == .ALaw ? "G.711" : "PCM")
            var isOpen = pairPlays
            if index != partner
            {
                var isPaired = false
                for other in index + 1 until tracks.count where monos == 2 and isPair(track, sound, tracks[other], ref described[other])
                {
                    partner  = other
                    isPaired = true
                    break
                }

                if isPaired
                {
                    let layout = Memory.new!{MpegPs.StreamLayout}()
                    .pairs.add(layout)
                    placePair(track, tracks[partner], layout, sound)
                }
                else
                {
                    catch placeSound(source, track, sound)
                }

                isOpen = .openSound(source, sound)
                if isOpen
                {
                    .container.soundTracks.add(cast(u32, .container.tracks.count))
                }

                pairPlays = isOpen
            }

            .container.tracks.add(TrackInfo{
                id: track.trackId,
                kind: .Sound,
                codecId: codec,
                isDefault: isOpen and .sounds.count == 1,
                isPlayable: isOpen,
                obstacle: isOpen ? .None : .Data})
        }

        return name
    }

    // Opens one sound on the timeline of the pictures. Returns whether it plays.
    private mtd openSound(source: *ByteSource, sound: *TimedSound)->bool
    {
        if not source.path().count or sound.isEmpty()
        {
            return false
        }

        var failure: Swag.Error
        let opened = catch sound.open(source.path(), .pictures.originSeconds()) into failure orelse {}
        if not failure.isEmpty()
        {
            return false
        }

        .sounds.add(#move opened)
        return true
    }

    // Opens what the packets hold.
    private mtd openTracks(source: *ByteSource, goesOn: bool) fail
    {
        let pictures = try .openPictures(source, goesOn)
        let sounds   = .openSounds(source)
        if .track
        {
            return
        }

        if not .sounds.isEmpty()
        {
            .info.codecName = "MXF sound"
            .info.unavailablePictureCodec = pictures
            return
        }

        if not pictures.isEmpty()
        {
            fail UnsupportedFormatError{Errors.mkString(Format.toString("video decoder does not support the '%' pictures of this MXF file", pictures))}
        }

        if not sounds.isEmpty()
        {
            fail UnsupportedFormatError{Errors.mkString(Format.toString("sound decoder does not support the '%' sound of this MXF file", sounds))}
        }

        fail InvalidFormatError{"MXF file holds no picture and no sound itself"}
    }

    // Reads the pictures shown from `first` to `last`.
    mtd readPart(source: *ByteSource, window: *StreamIndex, first, last: f64, cancel: maybe *u32)->bool fail
    {
        let track = window.track
        if not track or (track.elements.count > 1 and not wrapsUnits(track))
        {
            return false
        }

        // The part starts with the first unit of a picture, and ends with the last one.
        let rate      = window.rate
        let units     = unitsPerPicture(track)
        let base      = cast(f64, window.pictures.origin) / cast(f64, window.pictures.clockRate) * rate.framesPerSecond() + cast(f64, track.origin)
        let firstUnit = cast(u64, Math.max(Math.floor(first * rate.framesPerSecond() + base), 0)) / units * units
        let lastUnit  = cast(u64, Math.max(Math.ceil(last * rate.framesPerSecond() + base), 0)) / units * units + units - 1
        if not window.tables.isRead
        {
            catch window.tables.read(source, window.packets.origin, track.bodySid, cancel)
            try checkCancelled(cancel)
        }

        let key = try window.tables.findKey(source, firstUnit)
        if not key.isFound
        {
            return false
        }

        let isClip = track.elements.count == 1
        let isRead = isClip ? try .takeClip(source, window, key.unit, key.position, lastUnit) : try .takePackets(source, track, key.unit, key.position, lastUnit)
        if not isRead
        {
            return false
        }

        .coded.kind   = window.coded.kind
        .coded.isBare = window.coded.isBare
        .rate         = rate
        .track        = .packets.tracks[0]
        try .coded.open(source, .packets.tracks[0], rate, ref .stream, goesOn: not .reachesEnd)
        .pictures.origin = window.pictures.origin
        return true
    }

    // Takes the edit units that are packets of their own. Returns false when `position` starts none.
    private mtd takePackets(source: *ByteSource, track: *const EssenceTrack, unit, position, last: u64)->bool fail
    {
        let packet    = try readPacket(source, position)
        let key       = packet.key
        let isEssence = key[8] == 0x0D and key[9] == 1 and key[10] == 3 and key[11] == 1
        if not packet.isFound or not isEssence or not try Index.isWhole(source, ref packet)
        {
            return false
        }

        try .packets.buildPart(source, track, position, unit, last)
        .reachesEnd = .packets.position + MinPacketSize > source.size()
        return not .packets.tracks[0].elements.isEmpty()
    }

    // Takes the edit units from inside the one element that holds them all. Returns false when none starts
    // at `position`.
    private mtd takeClip(source: *ByteSource, window: *StreamIndex, unit, position, last: u64)->bool fail
    {
        let track = unwrap window.track
        let body  = track.elements[0].offset
        let clip  = try readPacket(source, window.tables.parts[0].stored)
        if clip.body != body
        {
            return false
        }

        // Some writers count from the content of the clip and not from its key.
        let head  = body - window.tables.parts[0].stored
        let start = try startsPicture(source, window.coded.kind, position) ? position : position + head
        if start < body or not try startsPicture(source, window.coded.kind, start)
        {
            return false
        }

        let clipEnd = body + Math.min(clip.size, source.size() - body)
        let after   = try window.tables.findUnit(source, last + 1)
        var end     = after.isFound ? after.position + (start - position) : clipEnd
        if end <= start or end >= clipEnd
        {
            end = clipEnd
        }

        .reachesEnd = end == clipEnd
        .packets.takeClip(track, {start, end - start, unit})
        return true
    }

    mtd decodeNext(source: *ByteSource, target: *Image) fail             => try .pictures.video.decodeNext(.coded.activeSource(source), target)
    mtd decodeNextDeep(source: *ByteSource, target: *DeepFrame) fail     => try .pictures.video.decodeNextDeep(.coded.activeSource(source), target)
    mtd decodeNextPlanes(source: *ByteSource, target: *PlanarFrame) fail => try .pictures.video.decodeNextPlanes(.coded.activeSource(source), target)
}

impl IDecoder for Decoder
{
    mtd impl format()->StreamFormat => {"Material Exchange Format", ".mxf"}

    mtd impl open(source: *ByteSource)->StreamInfo fail => try .index.open(source)
    mtd impl seekFrame(_: *ByteSource, index: u64) fail => try .index.seekFrame(index)
    mtd impl decodeFrame(source: *ByteSource, target: *Image) fail => try .index.decoding().decodeNext(source, target)
    mtd impl syncFrameAt(index: u64)->u64 => .index.whole.syncRankAt(index)
}

impl IVideoSignatureProbe for Decoder
{
    mtd impl matchesSignature(bytes: [..] const u8)->bool => Index.startsFile(bytes)
}

impl IPlanarDecoder for Decoder
{
    mtd impl hasPlanarFrames()->bool => .index.latest().info.frameCount != 0
    mtd impl decodeFramePlanes(source: *ByteSource, target: *PlanarFrame) fail => try .index.decoding().decodeNextPlanes(source, target)
}

impl IDeferredDecoder for Decoder
{
    mtd impl frameCount()->u64        => .index.whole.frameCount()
    mtd impl frameRate()->FrameRate   => .index.whole.frameRate()
    mtd impl durationInSeconds()->f64 => .index.whole.durationInSeconds()
    mtd impl isIndexing()->bool       => .index.whole.isGrowing()
    mtd impl requestCancel() { .index.whole.requestCancel() }
}

impl IDeepDecoder for Decoder
{
    mtd impl decodeFrameDeep(source: *ByteSource, target: *DeepFrame) fail => try .index.decoding().decodeNextDeep(source, target)
}

impl ITimedDecoder for Decoder
{
    mtd impl frameTimestamp(index: u64)->f64 => .index.whole.frameTimestamp(index)
    mtd impl frameAtTime(seconds: f64)->u64  => .index.whole.frameAtTime(seconds)
}

impl ITimeSeekDecoder for Decoder
{
    mtd impl seekTime(source: *ByteSource, seconds: f64, position: *FramePosition)->bool fail => try .index.seekTime(source, seconds, position)
    mtd const impl resolvePosition(position: FramePosition)->FramePosition fail => try .index.resolvePosition(position)
}

impl IKeyPictureDecoder for Decoder
{
    mtd impl seekKeyPicture(source: *ByteSource, seconds: f64)->bool fail => try .index.seekKeyPicture(source, seconds)
}

impl IAudioDecoder for Decoder
{
    mtd impl audioTrackCount()->u32 => cast(u32, .index.latest().sounds.count)

    mtd impl audioTrack(index: u32)->maybe *const SoundFile
    {
        let stream = .index.latest()
        return index < stream.sounds.count ? ref stream.sounds[index] : null
    }
}

internal impl IPictureOnlyDecoder for Decoder
{
    mtd impl skipOtherTracks() { .index.options.pictureOnly = true }
}

impl ITrackListDecoder for Decoder
{
    mtd impl readTracks(source: *ByteSource)->Array!{TrackInfo} fail => try listTracks!{StreamIndex}(source)
}

internal impl IContainerInfoDecoder for Decoder
{
    mtd const impl containerInfo()->*const ContainerInfo => ref .index.latest().container
}
