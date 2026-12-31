//! Format: Format-neutral sound stream that a container describes with a WAVE header and stores in objects.
//! Supported: Uncompressed and G.711 samples, Microsoft and IMA ADPCM, AAC access units, and MPEG Layer II and III, AC-3 and DTS frames that need not follow the objects.
//! Not supported: This file does not parse a container nor decode a sound format.
//! Role: This file turns the stored objects of such a stream into the packets of its codec.
//
#global #[Swag.StrictSafety]
#global internal

using Core, Core.Errors, Audio

// Bytes that a container stores together.
struct SoundMark
{
    offset:  u64     // In the stream that holds the objects alone, one after the other.
    size:    u64
    seconds: f64      // Time of the first frame that starts in them.
    isTimed: bool     // The container states that time. Otherwise the sound goes on.
}

// The objects of one stream, in file order.
#[Swag.NoCopy]
struct SoundMarks
{
    marks:      Array!{SoundMark}
    blockBytes: u32     // Size of an ADPCM block.
}

// Returns the encoding that a WAVE header states, among those that this file reads.
func storedSoundEncoding(formatTag, sampleBits: u32)->SoundFileEncoding
{
    switch formatTag
    {
    case Video.WaveTagAac: return .AacLc
    case Video.WaveTagAc3: return .Ac3
    case Video.WaveTagDts: return .Dts
    default: return Wav.formatEncoding(formatTag, sampleBits)
    }
}

// Reads the extension of a WAVE header whose format tag says that it has one, and returns its speaker mask.
//
// `formatTag` becomes the tag that its subformat stands for, or zero, and `config` keeps what follows. A header
// without an extension is left as it is, and the result is zero.
func readExtensibleFormat(formatTag: *u32, config: *Array!{u8})->u32
    where ends config
{
    const ExtensibleTag   = 0xFFFE_u32
    const ExtensibleBytes = 22_u64     // The width of a sample, the speakers and the subformat.
    if deref formatTag != ExtensibleTag or config.count < ExtensibleBytes
    {
        return 0
    }

    let speakers = Math.readLittleEndian!{u32}(config.toSlice(), 2)
    deref formatTag = Wav.extensibleFormatTag(config.toSlice()[6 until ExtensibleBytes])
    config.removeAtOrdered(0, ExtensibleBytes)
    return speakers
}

// Returns whether a stream with this WAVE header can be played.
//
// `blockBytes` is the size of a block that the header states, and `config` what follows its fixed fields.
func canPlayStoredSound(encoding: SoundFileEncoding, sampleRate, channels, blockBytes: u32, config: [..] const u8)->bool
{
    if not sampleRate or not channels
    {
        return false
    }

    if Audio.pcmSampleBits(encoding)
    {
        return true
    }

    switch encoding
    {
    case .Mp2, .Mp3, .Ac3, .Dts: return true
    case .AacLc:                 return config.count != 0
    case .AdpcmMs, .AdpcmIma:    return channels <= 2 and Audio.adpcmBlockFrameCount(encoding, channels, blockBytes) != 0
    default:                     return false
    }
}

// Returns whether the decoder of `encoding` reads what follows the fixed fields of the header.
func storedSoundNeedsConfig(encoding: SoundFileEncoding)->bool => encoding == .AacLc or encoding == .AdpcmMs

impl SoundMarks
{
    // Finds the packets of the codec in the objects, which need not hold a whole number of them.
    //
    // `layout` presents the objects of `source` as one stream.
    private mtd const findPackets(source: *const ByteSource, layout: IByteLayout, sound: *TimedSound) fail
        where ends sound.anchors
        where sound.anchors apart from me, layout, source
        where ends sound.packets
        where sound.packets apart from me, layout, source
    {
        let encoding = sound.encoding
        let bits     = Audio.pcmSampleBits(encoding)
        if bits
        {
            let frameSize = sound.channels * bits / 8
            for mark in .marks where mark.size >= frameSize
            {
                let frames = cast(u32, mark.size / frameSize)
                sound.add({mark.offset, frames * frameSize, frames}, mark.isTimed ? mark.seconds : sound.expected)
            }

            return
        }

        if encoding == .AdpcmMs or encoding == .AdpcmIma
        {
            for mark in .marks
            {
                var seconds = mark.isTimed ? mark.seconds : sound.expected
                var done    = 0_u64
                while done < mark.size
                {
                    let size   = cast(u32, Math.min(cast(u64, .blockBytes), mark.size - done))
                    let frames = Audio.adpcmBlockFrameCount(encoding, sound.channels, size)
                    if frames
                    {
                        sound.add({mark.offset + done, size, frames}, seconds)
                        seconds += cast(f64, frames) / cast(f64, sound.sampleRate)
                    }

                    done += size
                }
            }

            return
        }

        var stream = try source.openLayout(layout, .ReadWrite | .Delete)
        if encoding == .AacLc
        {
            let format = try Audio.aacFormat(sound.config.toSlice(), ref stream, [])
            sound.sampleRate = format.coreSampleRate
            sound.channels   = format.coreChannels
            for mark in .marks
            {
                sound.add({mark.offset, cast(u32, mark.size), format.coreFrames}, mark.isTimed ? mark.seconds : sound.expected)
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
            if isFirst and (encoding == .Mp2 or encoding == .Mp3)
            {
                // One format tag stands for both layers in many files.
                sound.encoding = Audio.mpegAudioEncoding(bytes)
            }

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
                isFirst           = false
            }

            // The time of an object is that of the first frame that starts in it.
            while mark < .marks.count and .marks[mark].offset <= position
            {
                if .marks[mark].isTimed and (mark + 1 == .marks.count or .marks[mark + 1].offset > position)
                {
                    seconds = .marks[mark].seconds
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

    // Opens the stream that `sound` describes. The result borrows `layout`, as in `findPackets`.
    mtd open(source: *const ByteSource, layout: IByteLayout, sound: *TimedSound, origin: f64)->SoundFile fail
        where ends sound.anchors
        where sound.anchors apart from me, layout, source
        where ends sound.packets
        where sound.packets apart from me, layout, source
        where result from layout
    {
        try .findPackets(source, layout, sound)
        if sound.isEmpty()
        {
            fail InvalidFormatError{"stored sound stream has no packet"}
        }

        return try sound.open(source.path(), origin, layout)
    }
}
