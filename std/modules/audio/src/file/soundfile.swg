//! Format: Format-neutral sound-file model.
//! Supported: Describing decoded PCM and indexed packet streams, validated metadata fields, and source ownership.
//! Not supported: This file does not parse or write a concrete sound container.
//! Role: This file owns the shared sound-file metadata and storage contracts used by container subfolders.
//
#global #[Swag.StrictSafety]
#global public

using Core, Core.Errors, Swag

private enum SoundFileLoader
{
    Wav
    Aiff
    Caf
    Flac
    Mp3
    Mp2
    Aac
    Latm
    Ac3
    Eac3
    Dts
    Ogg
    Matroska
    Mp4
    WavPack
    Ape
}

private impl SoundFileLoader
{
    mtd matchesHeader(bytes: [..] const u8)->bool
    {
        switch #complete me
        {
        case .Wav:      return Audio.Wav.matchesFileHeader(bytes)
        case .Aiff:     return Audio.Aiff.matchesFileHeader(bytes)
        case .Caf:      return Audio.Caf.matchesFileHeader(bytes)
        case .Flac:     return Audio.Flac.matchesFileHeader(bytes)
        case .Mp3:      return Audio.Mp3.matchesFileHeader(bytes)
        case .Mp2:      return Audio.Mp2.matchesFileHeader(bytes)
        case .Aac:      return Audio.Aac.matchesFileHeader(bytes)
        case .Latm:     return Audio.Aac.matchesLatmFileHeader(bytes)
        case .Ac3:      return Dolby.matchesAc3FileHeader(bytes)
        case .Eac3:     return Dolby.matchesEac3FileHeader(bytes)
        case .Dts:      return Audio.Dts.matchesFileHeader(bytes)
        case .Ogg:      return Audio.Ogg.matchesFileHeader(bytes)
        case .Matroska: return Audio.Matroska.matchesFileHeader(bytes)
        case .Mp4:      return Audio.Mp4.matchesFileHeader(bytes)
        case .WavPack:  return Audio.WavPack.matchesFileHeader(bytes)
        case .Ape:      return Audio.Ape.matchesFileHeader(bytes)
        }
    }
}

private struct SoundFileFormatSpec
{
    extensions: [..] const string
    loader:     SoundFileLoader
}

private const SoundFileFormats: [16] SoundFileFormatSpec = [
    SoundFileFormatSpec{[".wav"], .Wav},
    SoundFileFormatSpec{[".aiff", ".aif", ".aifc"], .Aiff},
    SoundFileFormatSpec{[".caf"], .Caf},
    SoundFileFormatSpec{[".flac"], .Flac},
    SoundFileFormatSpec{[".mp3"], .Mp3},
    SoundFileFormatSpec{[".mp2", ".m2a", ".mpa"], .Mp2},
    SoundFileFormatSpec{[".aac"], .Aac},
    SoundFileFormatSpec{[".latm", ".loas"], .Latm},
    SoundFileFormatSpec{[".ac3"], .Ac3},
    SoundFileFormatSpec{[".eac3", ".ec3"], .Eac3},
    SoundFileFormatSpec{[".dts", ".dtshd"], .Dts},
    SoundFileFormatSpec{[".ogg", ".oga", ".opus"], .Ogg},
    SoundFileFormatSpec{[".mka"], .Matroska},
    SoundFileFormatSpec{[".m4a", ".m4b"], .Mp4},
    SoundFileFormatSpec{[".wv"], .WavPack},
    SoundFileFormatSpec{[".ape"], .Ape}]

private const SoundFileProbeBytes = 4 * 1024_u64

// Returns how long `frames` sample frames last at `sampleRateHz`, divided in double precision
// and rounded once, as a voice computes its position. A voice that has played the last frame
// then stands exactly at the duration once its position is rounded to single precision. A
// division in single precision rounds a frame count above 2^24 first, and could put the
// duration a step past that position: a player waiting for the end would never reach it.
private func frameSeconds(frames: u64, sampleRateHz: u32)->f32 => cast(f32, cast(f64, frames) / cast(f64, sampleRateHz))

private func findSoundFileFormat(path: string)->maybe *const SoundFileFormatSpec
{
    let extension = Path.lowercaseExtension(path)
    for ref format in SoundFileFormats where Slice.contains(format.extensions, extension)
    {
        return format
    }

    return null
}

private func probeSoundFileFormat(bytes: [..] const u8)->maybe *const SoundFileFormatSpec
{
    let head = bytes[until Math.min(bytes.count, SoundFileProbeBytes)]
    for ref format in SoundFileFormats where format.loader.matchesHeader(head)
    {
        return format
    }

    return null
}

private func probeSoundFileFormat(path: string)->maybe *const SoundFileFormatSpec
{
    var file = catch File.openRead(path) { return null }
    var head: [SoundFileProbeBytes] u8
    let size = catch file.read(head) { return null }
    return probeSoundFileFormat(head[until size])
}

private func checkSpeakerMask(mask, channels: u32) fail
{
    if mask and (mask & ~0x0003_FFFF_u32 or Swag.countOnes(mask) != channels)
    {
        fail BadParameterError{"speaker mask must name one supported position per channel"}
    }
}

private func checkTimelineStart(seconds: f64) fail
{
    if not Math.isFinite(seconds) or seconds < 0
    {
        fail BadParameterError{"sound timeline start is not finite and non-negative"}
    }
}

// Returns the byte that fills the silence of a fixed-width encoding.
internal func pcmSilence(encoding: SoundFileEncoding)->u8
{
    switch encoding
    {
    case .Pcm8:  return 0x80
    case .ALaw:  return 0xD5
    case .MuLaw: return 0xFF
    default:     return 0
    }
}

private func maxPacketChannelCount(encoding: SoundFileEncoding)->u32
{
    switch encoding
    {
    case .Ac3: return 6

    case .AacLc, .AacLatm, .Dts, .Eac3, .Flac, .Alac, .Vorbis,
         .Opus, .PcmDvd, .PcmAes3, .PcmPlanar, .WavPack:
        return 8

    case .AdpcmMs, .AdpcmIma, .AdpcmImaQt, .Mp3, .Mp2, .Ape: return 2
    default: return 0
    }
}

// Identifies which sound-file properties were discovered while loading.
#[Swag.EnumFlags]
enum SoundFileFields
{
    None = 0               // No property has been validated.
    Format                 // The source encoding is known.
    SampleRate             // The sample rate is known.
    ChannelCount           // The number of interleaved channels is known.
    SpeakerMask            // The WAVE speaker-position mask is known.
    BitsPerSample          // The storage width of one channel sample is known.
    Duration               // The duration in seconds is known.
    FrameCount             // The number of sample frames is known.
    ValidBitsPerSample     // The significant bit count inside each sample is known.
    Data                   // The location and byte size of the audio payload are known.
}

// Describes how a sound stores its samples or encoded packets.
enum SoundFileEncoding
{
    Unknown        // The loader or codec has not identified the encoding.
    Pcm8           // Unsigned, uncompressed 8-bit PCM.
    Pcm16          // Signed, uncompressed 16-bit little-endian PCM.
    Pcm24          // Signed, uncompressed 24-bit little-endian PCM.
    Pcm32          // Signed, uncompressed 32-bit little-endian PCM.
    Float32        // Uncompressed 32-bit IEEE floating-point samples.
    AacLc          // MPEG-4 AAC Low Complexity access units, which HE-AAC extends.
    Ac3            // Dolby Digital AC-3 sync frames.
    Eac3           // Dolby Digital Plus E-AC-3 sync frames.
    Dts            // DTS Coherent Acoustics frames, with the extensions of DTS-HD.
    Flac           // Free Lossless Audio Codec frames, raw or inside Ogg pages.
    Mp3            // MPEG-1, MPEG-2, and MPEG-2.5 Layer III frames.
    Mp2            // MPEG-1 and MPEG-2 Layer II frames.
    AdpcmMs        // Microsoft ADPCM blocks of a WAVE file.
    AdpcmIma       // IMA ADPCM blocks of a WAVE file.
    Vorbis         // Vorbis I packets, raw or inside Ogg pages.
    Opus           // Opus packets, raw or inside Ogg pages.
    ALaw           // G.711 A-law, one companded byte per sample.
    MuLaw          // G.711 mu-law, one companded byte per sample.
    Float64        // IEEE 64-bit floating-point samples.
    Pcm16Be        // Signed, uncompressed 16-bit big-endian PCM.
    Pcm24Be        // Signed, uncompressed 24-bit big-endian PCM.
    PcmDvd         // Linear PCM of DVD video, whose deep samples come in groups of four.
    AacLatm        // AAC access units inside MPEG-4 LATM multiplex elements.
    Pcm8Signed     // Signed, uncompressed 8-bit PCM.
    Pcm32Be        // Signed, uncompressed 32-bit big-endian PCM.
    Float32Be      // IEEE 32-bit floating-point samples in big-endian order.
    Float64Be      // IEEE 64-bit floating-point samples in big-endian order.
    AdpcmImaQt     // IMA ADPCM packets of a QuickTime file: 64 samples a channel in 34 bytes.
    Alac           // Apple Lossless Audio Codec packets.
    WavPack        // WavPack blocks, one packet holding those of every channel.
    Ape            // Monkey's Audio frames, cut into pieces that follow each other.
    PcmAes3        // Linear PCM of 8-channel AES3 elements, whose configuration is the mask of the channels to decode.
    PcmPlanar      // Fixed-width samples, those of each channel together. The configuration is their encoding, in one byte.
}

// Configures an indexed compressed sound stream.
struct PacketStreamOptions
{
    public
    {
        leadingTrimFrames:    u64             // Decoded priming frames omitted before audible frame zero.
        trailingTrimFrames:   u64             // Decoded padding omitted at end; smaller than the final packet.
        speakerMask:          u32             // WAVE speaker mask; zero derives a standard mask from channel count.
        timelineStartSeconds: f64             // Position of audible frame zero on the media timeline, in seconds.
        displayName:          string = ""     // Optional human-readable track name supplied by the containing media.
        language:             string = ""     // Optional media language code, such as `eng` or `fra`.

        // Mapping of the packet offsets onto the file, for a container that cuts packets into pieces.
        //
        // Packet offsets then address the stream the layout presents. The sound borrows the layout,
        // which must outlive it and every voice playing it.
        layout: maybe IByteLayout

        // Bytes the container took off the front of every packet, given back to the decoder.
        packetPrefix: [..] const u8 = []

        // Size of each packet once inflated, zero for silence, for a container that deflated the
        // packets one by one with zlib. Empty for packets stored as they are.
        //
        // Restored packets exclude a `layout`, and a prefix excludes deflated packets.
        inflatedSizes: [..] const u32 = []

        // The stored channel for each one in WAVE order, for a container that stores them in another order.
        //
        // The sound then plays, seeks and decodes in WAVE order. Only fixed-width samples and
        // [[Audio.SoundFileEncoding.AdpcmImaQt]] take it, and it excludes `layout`, a prefix and deflated packets.
        channelOrder: [..] const u8 = []

        // The container states a channel layout that WAVE positions cannot express, and the channels
        // stay in their stored order. See [[Audio.SoundFile.hasUnmappedLayout]].
        hasUnmappedLayout: bool
    }
}

// Locates one indexed packet or chunk in a source file.
//
// Payloads need not be contiguous. `sampleFrameCount` is the number of decoded
// sample frames contributed by the packet, across all interleaved channels.
// Packet order is playback order. A packet without payload is that many frames of
// silence: a container states one where its timestamps leave a gap in the sound.
//
// A container can ask for some of the frames a packet decodes to be left out, at its beginning, at
// its end, or both. The packet then decodes to the sum of the three counts.
struct SoundPacket
{
    public
    {
        sourceOffset:     u64     // Absolute byte offset of the packet payload in the source file.
        byteSize:         u32     // Packet or chunk payload size in bytes.
        sampleFrameCount: u32     // Decoded sample frames contributed by this packet.
        omittedBefore:    u32     // Decoded sample frames left out before the contributed ones.
        omittedAfter:     u32     // Decoded sample frames left out after the contributed ones.
    }
}

// The longest silence that a container puts in one packet, so that a long gap never needs one large buffer.
internal const SilencePacketFrames = 4096_u32

// The most sample frames that a packet can decode to, unless its payload is large enough to hold two frames
// in each byte. The longest packets are those of Monkey's Audio, of about a million frames.
private const MaxPacketFrames = 1_u64 << 22

internal impl SoundPacket
{
    // Returns whether some of what the packet decodes to is not part of the sound.
    mtd const isTrimmed()->bool => .omittedBefore != 0 or .omittedAfter != 0

    // Returns this packet with every duration multiplied.
    mtd const scaled(factor: u32)->SoundPacket fail
    {
        if .decodedFrames() * factor > Swag.U32.Max
        {
            fail OverflowError{"sound packet duration is too large"}
        }

        return {.sourceOffset, .byteSize, .sampleFrameCount * factor, .omittedBefore * factor, .omittedAfter * factor}
    }

    // Returns the number of sample frames the decoder produces.
    mtd const decodedFrames()->u64 => cast(u64, .omittedBefore) + .sampleFrameCount + .omittedAfter

    // Decodes `payload`, which takes `bytesPerFrame` for each output frame, and writes the
    // contributed frames. `whole` holds the whole packet when some frames are left out.
    //
    // `destination` has room for these frames at least. Returns the number of bytes written. As for the decoder itself, a packet read without its
    // history can give fewer than expected, and the missing ones are the first.
    mtd const decode(codec: IPacketCodec,
                     payload: [..] const u8,
                     bytesPerFrame: u64,
                     whole: *Array!{u8},
                     destination: [..] u8)->u64 fail
        where ends codec
        where ends whole
    {
        let keptBytes = .sampleFrameCount * bytesPerFrame
        if not .isTrimmed()
        {
            return try codec.decodePacket(destination[until keptBytes], payload)
        }

        let wholeBytes = .decodedFrames() * bytesPerFrame
        whole.resize(wholeBytes)
        let produced = try codec.decodePacket(whole.toSlice(), payload)
        if produced > wholeBytes
        {
            fail InvalidFormatError{"compressed sound packet decoded to an unexpected size"}
        }

        let missing = wholeBytes - produced
        let first   = .omittedBefore * bytesPerFrame
        let begin   = Math.max(first, missing)
        let end     = first + keptBytes
        if begin >= end
        {
            return 0
        }

        Slice.copy(destination[until end - begin], whole.toSlice()[begin - missing until end - missing])
        return end - begin
    }
}

// Locates one recording of a chained Ogg file, whose recordings play one after the other.
//
// Internet radio recordings are stored this way, with one link per title. Every link has its own
// tags and its own codec setup.
#[Swag.Opaque]
struct SoundLink
{
    public
    {
        firstFrame: u64     // Audible sample frame of the sound at which the recording starts.
        frameCount: u64     // Number of sample frames the recording plays.
    }

    firstPacket: u64            // Index of the first packet of the recording.
    config:      Array!{u8}     // Header pages of the recording, which set its decoder up.
}

impl SoundLink
{
    // Reads the tags of this recording, as [[Audio.SoundTags.read]] reads those of a file.
    mtd const readTags(flags = SoundTagReadFlags.None)->SoundTags => catch Ogg.readTags(.config.toSlice(), flags) orelse {}
}

// Describes a validated sound source that may be prefetched or streamed.
//
// The value owns the bytes exposed by [[Audio.SoundFile.preloadedData]]. When
// the payload is not prefetched, voices reopen the source path and read the
// payload on demand. Keep this value alive while any voice borrows it.
#[Swag.Opaque]
struct SoundFile
{
    internal
    {
        path:                String                  // Source path used for deferred streaming reads.
        data:                Array!{u8}              // Prefetched payload bytes in [[Audio.SoundFile.sampleEncoding]].
        packets:             Array!{SoundPacket}     // Indexed source packets or chunks, empty for one contiguous byte stream.
        packetStarts:        Array!{u64}             // Decoded sample-frame start of every packet.
        decoderConfig:       Array!{u8}              // Codec initialization bytes copied from the container.
        linkTable:           Array!{SoundLink}       // Recordings of a chained file, empty for any other sound.
        packetCodecResolver: maybe PacketCodecResolver
        sampleSource:        maybe ISampleSource     // Computes the samples of a sound that stores none.
        layout:              maybe IByteLayout       // Mapping of the payload offsets onto the file, when they differ.
        restored:            RestoredPackets         // The same for packets their container changed, empty for any other.
        reordered:           ReorderedFrames         // The same for channels stored in another order than that of WAVE.
        mediaName:           Array!{u8}              // Human-readable track name copied from the container.
        mediaLanguage:       Array!{u8}              // Media language code copied from the container.
        leadingTrim:         u64                     // Decoded priming frames before audible frame zero.
        usesBandReplication: bool                    // HE-AAC packets need the header of an earlier one.
        trailingTrim:        u64                     // Decoded padding frames after the audible stream.
        timelineStart:       f64                     // Position of frame zero on an enclosing media timeline.

        frameCount: u64     // Number of sample frames across all channels.
        dataSize:   u64     // Payload size in bytes.
        dataOffset: u64     // Byte offset of the payload in the source file.

        encoding = SoundFileEncoding.Unknown     // Encoding of the payload bytes.

        availableFields:    SoundFileFields     // Properties validated by the loader.
        sampleRate:         u32      // Sample frames per second, in hertz.
        channelCount:       u32      // Number of interleaved channels.
        waveSpeakerMask:    u32      // WAVE speaker-position bit mask, when present.
        bitsPerSample:      u32      // Storage width of one channel sample, in bits.
        durationSeconds:    f32      // Playback duration in seconds.
        validBitsPerSample: u16      // Significant bits per sample, at most `bitsPerSample`.
        unmappedLayout:     bool     // The channels are in an order that no speaker mask describes.
        incomplete:         bool     // The source declares or holds more sound than this value plays.
    }
}

impl SoundFile
{
    // Returns the filename extensions that select a decoder in [[Audio.SoundFile.load]].
    //
    // Entries are lowercase and dot-prefixed. The returned array is owned by the caller and
    // can be used to build file-dialog filters or format-viewer registries.
    func decodableExtensions()->Array!{String}
    {
        var result: #returntype
        for format in SoundFileFormats
        {
            for extension in format.extensions
            {
                result.add(String.from(extension))
            }
        }

        return result
    }

    // Returns whether [[Audio.SoundFile.load]] accepts the extension of `fileName`.
    //
    // The comparison is case-insensitive and does not open the file or validate its contents.
    // An empty name or a name without an extension returns `false`.
    func canLoad(fileName: string)->bool => findSoundFileFormat(fileName) != null

    // Identifies the sound format from the first 4 KiB of `bytes` using its file header.
    //
    // Returns false if the prefix is empty, insufficient or unrecognized. If supplied, `extension`
    // receives the decoder's static, lowercase, dot-prefixed extension on success and is unchanged
    // on failure. The probe opens no file. Use [[Audio.SoundFile.load]] to validate the full source.
    func tryDetectFormat(bytes: [..] const u8, extension: maybe *string = null)->bool
    {
        if let format = probeSoundFileFormat(bytes)
        {
            if extension
            {
                deref extension = format.extensions[0]
            }

            return true
        }

        return false
    }

    // Returns the source path used to load this sound.
    mtd const sourcePath()->string => .path

    // Returns the payload bytes retained in memory.
    //
    // The slice is empty when loading used `preloadData: false` and remains
    // valid only while this sound file remains alive and unchanged.
    mtd const preloadedData()->[..] const u8 => .data.toSlice()

    // Returns whether the complete payload is retained in memory.
    mtd const isDataPreloaded()->bool => .data.count == .dataSize

    // Returns whether this source is made of independently indexed packets.
    mtd const isPacketStream()->bool => not .packets.isEmpty()

    // Returns the format a voice asks its device to play. Devices mix in single precision, and take these as they are.
    internal mtd const voiceEncoding()->SoundFileEncoding
    {
        switch .encoding
        {
        case .Pcm8, .Pcm16, .Pcm24, .Pcm32, .Float32: return .encoding
        default: return .preciseEncoding()
        }
    }

    // Returns whether indexed packets need the compressed packet codec.
    internal mtd const usesPacketCodec()->bool => isPacketEncoding(.encoding) and not .packets.isEmpty()

    // The packet table is sorted by decoded-frame start; callers clamp before looking up.
    internal mtd const packetAtDecodedFrame(frame: u64)->u64
    {
        var low  = 0_u64
        var high = .packetStarts.count
        while low + 1 < high
        {
            let middle = low + (high - low) / 2
            if .packetStarts[middle] <= frame
            {
                low = middle
            }
            else
            {
                high = middle
            }
        }

        return low
    }

    // Returns whether `other` indexes packets of the same stored sound, which one decoder can read in turn.
    internal mtd const hasSameStream(other: *const SoundFile)->bool
    {
        return not .packets.isEmpty() and
               not other.packets.isEmpty() and
               .path == other.path and
               .encoding == other.encoding and
               .sampleRate == other.sampleRate and
               .channelCount == other.channelCount and
               .waveSpeakerMask == other.waveSpeakerMask and
               .bitsPerSample == other.bitsPerSample and
               .validBitsPerSample == other.validBitsPerSample and
               .packetCodecResolver == other.packetCodecResolver and
               .linkTable.isEmpty() and
               other.linkTable.isEmpty() and
               not .reordered.count and
               not other.reordered.count and
               (.layout == null) == (other.layout == null) and
               .restored.isDeflated == other.restored.isDeflated and
               Slice.equals(.restored.prefix.toSlice(), other.restored.prefix.toSlice()) and
               Slice.equals(.decoderConfig.toSlice(), other.decoderConfig.toSlice())
    }

    // Returns the packet of `other` that has the bytes of packet `index`, or its packet count when there is none.
    //
    // `other` indexes the same stored sound from another place, so the two only agree on where the file
    // has a packet, and nearly on when it plays. A film whose edition repeats a part has the same bytes
    // at several times.
    internal mtd const findPacket(index: u64, other: *const SoundFile)->u64
    {
        const MaxClockDifference = 0.5_f64

        // A silence has no place in the file: it is found from the packet that follows it.
        var stored = index
        while stored < .packets.count and not .packets[stored].byteSize
        {
            stored += 1
        }

        if stored == .packets.count
        {
            return other.packets.count
        }

        let rate    = cast(f64, .sampleRate)
        let seconds = .timelineStart + (cast(f64, .packetStarts[stored]) - cast(f64, .leadingTrim)) / rate
        let frame   = (seconds - other.timelineStart) * rate + cast(f64, other.leadingTrim)
        let margin  = MaxClockDifference * rate
        if frame + margin < 0 or frame - margin > cast(f64, other.packetStarts.back())
        {
            return other.packets.count
        }

        let first      = other.packetAtDecodedFrame(cast(u64, Math.max(frame - margin, 0)))
        let last       = other.packetAtDecodedFrame(cast(u64, (frame + margin)))
        let origin     = .storedPacketOffset(stored)
        var result     = other.packets.count
        var difference = Swag.F64.Max
        for candidate in first to last
        {
            let packet = other.packets[candidate]
            if packet.byteSize != .packets[stored].byteSize or other.storedPacketOffset(candidate) != origin
            {
                continue
            }

            let distance = Math.abs(cast(f64, other.packetStarts[candidate]) - frame)
            if distance < difference
            {
                difference = distance
                result     = candidate
            }
        }

        // The packets skipped above, and the wanted one, last as long in both.
        let skipped = stored - index
        if result == other.packets.count or skipped > result
        {
            return other.packets.count
        }

        for step in skipped + 1
        {
            let mine   = .packets[index + step]
            let theirs = other.packets[result - skipped + step]
            if mine.byteSize != theirs.byteSize or
               mine.sampleFrameCount != theirs.sampleFrameCount or
               mine.omittedBefore != theirs.omittedBefore
            {
                return other.packets.count
            }
        }

        return result - skipped
    }

    // Returns where the source has the payload of a packet, before the container's changes are undone.
    private mtd const storedPacketOffset(index: u64)->u64
    {
        let offset = .packets[index].sourceOffset
        return .restored.count ? .restored.storedOffset(offset) : offset
    }

    // Returns the last packet before `index` that a decoder takes, or `index` when there is none or
    // when the silence between the two is too long to pass over.
    //
    // Transform codecs overlap a packet with the one decoded before it, whatever the silence
    // between them.
    internal mtd const packetBefore(index: u64)->u64
    {
        for previous in reversed(index)
        {
            if .packetStarts[index] - .packetStarts[previous] > Swag.U32.Max / 2
            {
                break
            }

            if .packets[previous].byteSize
            {
                return previous
            }
        }

        return index
    }

    // Returns the packet to start decoding from, to hear packet `index` as it sounds in sequence.
    //
    // A transform codec needs the overlap of the packet before. HE-AAC needs more: only some packets
    // state how the others describe the high bands.
    internal mtd const prerollPacket(index: u64)->u64
    {
        const MaxReplicationPreroll = 64_u64

        // Only the first piece of a Monkey's Audio frame says where the frame is.
        if .encoding == .Ape
        {
            var first = index
            while first and .packets[first].byteSize <= Ape.LastPieceMarkerBytes
            {
                first -= 1
            }

            return first
        }

        if .encoding == .Mp3
        {
            return catch .reservoirStart(index) orelse .packetBefore(index)
        }

        let nearest = .packetBefore(index)
        if (.encoding == .AacLc or .encoding == .AacLatm) and Aac.isPredicted(.packetConfig(nearest))
        {
            // The influence of a frame on the ones after it decays, and nothing marks where it ends.
            const PredictionPreroll = 64_u64
            var first = nearest
            for _ in PredictionPreroll
            {
                first = .packetBefore(first)
            }

            return first
        }

        if not .usesBandReplication
        {
            return nearest
        }

        var source = catch .openSource(.ReadWrite) { return nearest }
        var result = nearest
        for _ in MaxReplicationPreroll
        {
            if Aac.startsReplication(.packetConfig(result), .encoding == .AacLatm, ref source, .packets[result])
            {
                return result
            }

            let previous = .packetBefore(result)
            if previous == result
            {
                return result
            }

            result = previous
        }

        return nearest
    }

    // Returns the MP3 packet to decode first so that packet `index` has the samples of uninterrupted decoding.
    private mtd const reservoirStart(index: u64)->u64 fail
    {
        // More packets than it takes to hold a full reservoir at the lowest bit rates.
        const MaxReservoirPackets = 128

        var source = try .openSource(.ReadWrite)
        var first  = .packetBefore(index)

        // The filter banks keep one granule of overlap and less than one of history, so the last two
        // granules before the target are decoded in full. An MPEG-2 packet holds only one.
        var data = try Mp3.readPacketMainData(ref source, .packets[first])
        if data.granules == 1
        {
            first = .packetBefore(first)
            data  = try Mp3.readPacketMainData(ref source, .packets[first])
        }

        // The packets before those only bring the main data they borrow.
        var missing = data.borrowed
        for _ in MaxReservoirPackets
        {
            let previous = .packetBefore(first)
            if not missing or previous == first
            {
                break
            }

            data    = try Mp3.readPacketMainData(ref source, .packets[previous])
            missing -= Math.min(missing, data.size)
            first   = previous
        }

        return first
    }

    // Returns the recording of a chained file that holds packet `index`.
    internal mtd const linkOfPacket(index: u64)->*const SoundLink
    {
        var result = 0_u64
        while result + 1 < .linkTable.count and .linkTable[result + 1].firstPacket <= index
        {
            result += 1
        }

        return ref .linkTable[result]
    }

    // Returns the setup of the decoder that takes packet `index`.
    internal mtd const packetConfig(index: u64)->[..] const u8
        => .linkTable.isEmpty() ? .decoderConfig.toSlice() : .linkOfPacket(index).config.toSlice()

    // Returns the recordings that play one after the other, in playback order.
    //
    // A chained Ogg file has at least two. The slice is empty for any other sound and borrows this
    // value. A link of another codec, sample rate, or channel count ends the sound, which
    // [[Audio.SoundFile.isIncomplete]] then reports.
    mtd const links()->[..] const SoundLink => .linkTable.toSlice()

    // Returns the number of indexed packets or chunks in this source.
    mtd const packetCount()->u64 => .packets.count

    // Returns packet `index` in playback order.
    mtd const packet(index: u64)->SoundPacket fail
    {
        if index >= .packets.count
        {
            fail BadParameterError{"sound packet index exceeds the packet count"}
        }

        return .packets[index]
    }

    // Reads an owned range of the validated audio payload.
    //
    // `offset` is relative to the first payload byte. The range is clamped at the payload end,
    // and an offset at or beyond that end returns an empty array. A prefetched sound copies from
    // memory; a streamed sound opens its own [[Core.ByteSource]] on the file and can therefore
    // be sampled independently of any voice reading the same file. A sound made by
    // [[Audio.SoundFile.fromSource]] has no payload apart from the voice that plays it and fails with
    // [[Core.Errors.UnsupportedFormatError]].
    mtd const readPayload(offset, count: u64)->Array!{u8} fail
    {
        var result: #returntype
        if .sampleSource
        {
            fail UnsupportedFormatError{"a computed sound has no stored payload"}
        }

        if not count or offset >= .dataSize
        {
            return result
        }

        let wanted = Math.min(count, .dataSize - offset)
        result.reserve(wanted)
        #[Swag.Trusted("The reads below write the bytes in their order, and 'truncate' cuts the rest. After a failure nothing gives them")]
        {
            discard result.emplaceSlice(wanted)
        }

        let target = result.toSlice()
        if not .packets.isEmpty()
        {
            var source        = try .openSource(.ReadWrite)
            var index         = 0_u64
            var logicalStart  = 0_u64
            var logicalOffset = offset
            var written       = 0_u64

            // Fixed-width chunks are as long as their frames, so the first one is found directly.
            let bytesPerFrame = cast(u64, pcmSampleBits(.encoding) / 8) * .channelCount
            if bytesPerFrame
            {
                index        = .packetAtDecodedFrame(offset / bytesPerFrame)
                logicalStart = .packetStarts[index] * bytesPerFrame
            }

            for packet in .packets.toSlice()[index until]
            {
                let storedBytes = bytesPerFrame ? packet.sampleFrameCount * bytesPerFrame : cast(u64, packet.byteSize)
                let logicalEnd  = logicalStart + storedBytes
                if logicalOffset < logicalEnd and written < wanted
                {
                    let packetSkip = logicalOffset > logicalStart ? logicalOffset - logicalStart : 0
                    let readSize   = Math.min(storedBytes - packetSkip, wanted - written)
                    let part       = target[written until written + readSize]
                    if packet.byteSize
                    {
                        try source.seek(packet.sourceOffset + packetSkip)
                        try source.readExact(part)
                    }
                    else
                    {
                        Slice.fill(part, pcmSilence(.encoding))
                    }

                    written       += readSize
                    logicalOffset += readSize
                }

                logicalStart = logicalEnd
                if written == wanted
                {
                    break
                }
            }

            result.truncate(written)
            return result
        }

        if .isDataPreloaded()
        {
            Slice.copy(target, .data.toSlice()[offset until offset + wanted])
        }
        else
        {
            var source = try .openSource(.ReadWrite)
            try source.seek(.dataOffset + offset)
            try source.readExact(target)
        }

        return result
    }

    // Returns the validated payload encoding.
    mtd const sampleEncoding()->SoundFileEncoding => .encoding

    // Returns the number of sample frames across all channels.
    mtd const sampleFrameCount()->u64 => .frameCount

    // Returns the payload size in bytes.
    mtd const payloadSize()->u64 => .dataSize

    // Returns the sample rate in hertz.
    mtd const sampleRateHz()->u32 => .sampleRate

    // Returns the number of interleaved channels.
    mtd const numChannels()->u32 => .channelCount

    // Returns the speaker-position mask, or zero when the source omits it.
    mtd const speakerChannelMask()->u32 => .waveSpeakerMask

    // Returns whether the source states a channel layout that WAVE positions cannot express.
    //
    // The channels are then in the order of the source, and [[Audio.SoundFile.speakerChannelMask]] is
    // zero. Uncompressed sound in a layout that WAVE can express plays in the order of WAVE instead.
    mtd const hasUnmappedLayout()->bool => .unmappedLayout

    // Returns the storage width of one channel sample, in bits.
    //
    // For packets of a lossless codec, this is [[Audio.SoundFile.sampleValidBits]] in whole bytes.
    mtd const sampleStorageBits()->u32 => .bitsPerSample

    // Returns the significant width of one sample, in bits.
    //
    // Packets of FLAC, ALAC, WavPack, Monkey's Audio, DVD linear PCM and lossless DTS-HD have the width of the samples
    // they were made from. Lossy packets have none, and give 16. [[Audio.SoundFile.preciseEncoding]] tells which
    // output keeps the precision of either.
    mtd const sampleValidBits()->u16 => .validBitsPerSample

    // Returns the playback duration in seconds.
    mtd const durationInSeconds()->f32 => .durationSeconds

    // Returns the position of frame zero on the containing media timeline, in seconds.
    //
    // Standalone sounds and complete container tracks start at zero. A container may expose a
    // bounded packet window with a later origin so a player can seek without indexing the entire
    // media file first.
    mtd const timelineStartSeconds()->f64 => .timelineStart

    // Returns the human-readable track name supplied by the containing media, or an empty string.
    mtd const displayName()->string => cast(string, .mediaName.toSlice())

    // Returns the language code supplied by the containing media, or an empty string.
    mtd const language()->string => cast(string, .mediaLanguage.toSlice())

    // Returns whether the source declares or holds more sound than this value plays.
    //
    // A file that was cut short, as an interrupted download or recording is, plays the complete
    // packets or sample frames before the cut, and a file whose shape changes on the way plays the
    // part before the change. The frame count and the duration describe what plays.
    mtd const isIncomplete()->bool => .incomplete

    // Returns whether the loader validated the requested property.
    mtd const hasField(field: SoundFileFields)->bool => .availableFields.has(field)

    // Loads and validates a sound file.
    //
    // `preloadData` keeps the complete PCM, float, or G.711 WAVE payload or the
    // PCM of an AIFF, AIFF-C or Core Audio file in memory. Otherwise voices stream it from `path`. Packet
    // formats, including ADPCM WAVE, are always streamed.
    // A recognized extension selects the decoder. Without one, the selection follows
    // [[Audio.SoundFile.tryDetectFormat]]. Unrecognized formats, unsupported encodings, and malformed
    // files fail. A file cut short plays up to the cut, which [[Audio.SoundFile.isIncomplete]] reports,
    // and fails when no complete packet or sample frame comes before it.
    #[Swag.Propagate]
    func load(path: string, preloadData = true)->SoundFile fail
    {
        let format = findSoundFileFormat(path) orelse probeSoundFileFormat(path)
        if not format
        {
            fail UnsupportedFormatError{"unsupported file extension"}
        }

        switch #complete format.loader
        {
        case .Flac:       return Flac.openFile(path)
        case .Mp3:        return Mp3.openFile(path)
        case .Mp2:        return Mp2.openFile(path)
        case .Aac:        return Aac.openFile(path)
        case .Latm:       return Aac.openLatmFile(path)
        case .Ac3, .Eac3: return Dolby.openElementaryStream(path)
        case .Dts:        return Dts.openElementaryStream(path)
        case .Ogg:        return Ogg.openFile(path)
        case .Matroska:   return Matroska.openFile(path)
        case .Mp4:        return Mp4.openFile(path)
        case .WavPack:    return WavPack.openFile(path)
        case .Ape:        return Ape.openFile(path)
        case .Wav:        return Wav.openFile(path, preloadData)
        case .Aiff:       return Aiff.openFile(path, preloadData)
        case .Caf:        return Caf.openFile(path, preloadData)
        }
    }

    // Creates a sound whose samples `source` computes as a voice plays it.
    //
    // The sound is `frameCount` frames of interleaved Float32 long, over one through eight channels.
    // It borrows `source`, which must outlive it and every voice made from it, and which one voice
    // reads at a time. Fails with [[Core.Errors.BadParameterError]] on a zero sample rate or a channel
    // count out of range, and with [[Core.Errors.OverflowError]] on a sound too long to address.
    func fromSource(source: ISampleSource, sampleRateHz, channels: u32, frameCount: u64)->SoundFile fail
    {
        if not sampleRateHz or not channels or channels > 8
        {
            fail BadParameterError{"a computed sound needs a sample rate and one to eight channels"}
        }

        let bytesPerFrame = cast(u64, channels) * #sizeof(f32)
        if frameCount > Swag.U64.Max / bytesPerFrame
        {
            fail OverflowError{"computed sound exceeds the supported size"}
        }

        with var result: #returntype
        {
            .sampleSource       = source
            .encoding           = .Float32
            .sampleRate         = sampleRateHz
            .channelCount       = channels
            .bitsPerSample      = 32
            .validBitsPerSample = 32
            .waveSpeakerMask    = channels == 1 ? 0x0004 : channels == 2 ? 0x0003 : 0
            .frameCount         = frameCount
            .dataSize           = frameCount * bytesPerFrame
            .durationSeconds    = frameSeconds(frameCount, sampleRateHz)
            .availableFields    = .Format | .SampleRate | .ChannelCount | .BitsPerSample |
                                  .ValidBitsPerSample | .Duration | .FrameCount | .Data
        }

        return result
    }

    // Creates a streamed compressed sound from a container's packet index.
    //
    // The packet table and decoder configuration are copied, while media bytes stay in
    // `path` and are read only as playback reaches them. Memory holds the compact packet index,
    // never the compressed media payload. `frameCount` is validated against the sum of packet
    // durations.
    //
    // An AAC stream can turn out to be HE-AAC. When its packets are given with the 1024 frames of
    // the coded channels, the sample rate, the channel count, the durations and the trims of
    // `options` become those of the decoded sound. [[Audio.aacFormat]] tells them beforehand.
    //
    // `options.timelineStartSeconds` locates frame zero on an enclosing media timeline;
    // voice seeking and playback positions remain local to this sound. AC-3
    // supports up to six channels; DTS supports up to eight; MP3, MP2, and ADPCM support up to two; AAC, E-AC-3, FLAC, ALAC, Vorbis, Opus,
    // and DVD linear PCM support up to eight.
    //
    // The packets of an E-AC-3 stream can hold dependent substreams after the frame that `channels`
    // describes. The sound then has the channels of all of them, up to eight. The optional display name and language are copied from `options` and
    // remain valid for this value's lifetime.
    func openPacketStream(path: string,
                          encoding: SoundFileEncoding,
                          sampleRateHz,
                          channels: u32,
                          frameCount: u64,
                          packets: [..] const SoundPacket,
                          decoderConfig: [..] const u8,
                          options: PacketStreamOptions = {})->SoundFile fail
        where result from options.layout
    {
        return try openPacketStreamWith(path, encoding, sampleRateHz, channels, frameCount, packets, decoderConfig, options, ref findPacketCodec)
    }

    // Uses the selected built-in [[Audio.PacketDecoder]] for this stream.
    //
    // An empty selection fails.
    func openPacketStream(path: string,
                          decoder: PacketDecoder,
                          sampleRateHz,
                          channels: u32,
                          frameCount: u64,
                          packets: [..] const SoundPacket,
                          decoderConfig: [..] const u8,
                          options: PacketStreamOptions = {})->SoundFile fail
        where result from options.layout
    {
        if not decoder.resolve
        {
            fail UnsupportedFormatError{"unsupported packetized sound encoding"}
        }

        return try openPacketStreamWith(path, decoder.encoding, sampleRateHz, channels, frameCount, packets, decoderConfig, options, decoder.resolve)
    }

    // Returns the mapping of the payload offsets onto the file, or null when they are the same.
    internal mtd const sourceLayout()->maybe const IByteLayout => .reordered.count ? .reordered : .restored.count ? .restored : .layout

    // Opens the stream that the payload offsets of this sound address.
    internal mtd const openSource(share: File.FileShare)->ByteSource fail => try ByteSource.openFile(.path.toString(), share, .sourceLayout())

    internal mtd const resolvePacketCodec()->PacketCodecDesc fail
    {
        if .packetCodecResolver
        {
            let descriptor = .packetCodecResolver(.encoding)
            if descriptor.type
            {
                return descriptor
            }
        }

        fail UnsupportedFormatError{"unsupported packetized encoding"}
    }

    private func openPacketStreamWith(path: string,
                                      encoding: SoundFileEncoding,
                                      statedRate,
                                      statedChannels: u32,
                                      statedFrames: u64,
                                      storedPackets: [..] const SoundPacket,
                                      decoderConfig: [..] const u8,
                                      options: PacketStreamOptions,
                                      resolve: PacketCodecResolver)->SoundFile fail
    {
        let sampleRateHz = statedRate
        let channels     = statedChannels
        if not isPacketEncoding(encoding)
        {
            fail UnsupportedFormatError{"unsupported packetized sound encoding"}
        }

        if not sampleRateHz or not channels
        {
            fail BadParameterError{"packetized sound needs a non-zero sample rate and channel count"}
        }

        if channels > maxPacketChannelCount(encoding)
        {
            fail UnsupportedFormatError{"packetized sound encoding does not support this channel count"}
        }

        if not storedPackets.count
        {
            fail BadParameterError{"packetized sound needs packets"}
        }

        if packetEncodingNeedsConfig(encoding) and not decoderConfig.count
        {
            fail BadParameterError{"packetized sound needs decoder configuration"}
        }

        try checkSpeakerMask(options.speakerMask, channels)
        try checkTimelineStart(options.timelineStartSeconds)

        var stored     = try ByteSource.openFile(path, .ReadWrite, options.layout)
        let isRestored = options.packetPrefix.count or options.inflatedSizes.count
        if options.channelOrder.count and (encoding != .AdpcmImaQt or options.layout or isRestored)
        {
            fail BadParameterError{"channel order applies to uncompressed sound that its container does not transform"}
        }

        var packets: Array!{SoundPacket}
        if isRestored
        {
            let restored = try RestoredPackets.create(storedPackets, options, stored.size(), ref packets)
            var source   = try stored.openLayout(restored, .ReadWrite)
            var result   = try indexPacketStream(#move source, path, encoding, sampleRateHz, channels, statedFrames, packets.toSlice(), decoderConfig, options, resolve)
            result.restored = #move restored
            return result
        }

        if options.channelOrder.count
        {
            let reordered = try ReorderedFrames.create(storedPackets, options.channelOrder, cast(u32, Adpcm.ImaQtBlockBytes), channels, stored.size(), ref packets)
            var source    = try stored.openLayout(reordered, .ReadWrite)
            var result    = try indexPacketStream(#move source, path, encoding, sampleRateHz, channels, statedFrames, packets.toSlice(), decoderConfig, options, resolve)
            result.reordered = #move reordered
            return result
        }

        return try indexPacketStream(#move stored, path, encoding, sampleRateHz, channels, statedFrames, storedPackets, decoderConfig, options, resolve)
    }

    // Opens the packets of a stream that `source` presents in the form that their decoder reads.
    private func indexPacketStream(source: #move ByteSource,
                                   path: string,
                                   encoding: SoundFileEncoding,
                                   statedRate,
                                   statedChannels: u32,
                                   statedFrames: u64,
                                   packets: [..] const SoundPacket,
                                   decoderConfig: [..] const u8,
                                   options: PacketStreamOptions,
                                   resolve: PacketCodecResolver)->SoundFile fail
        where result from options.layout
    {
        var sampleRateHz = statedRate
        var channels     = statedChannels
        var frameCount   = statedFrames
        let sourceSize   = source.size()

        var speakerMask       = options.speakerMask
        var hasUnmappedLayout = options.hasUnmappedLayout

        // A codec that takes the same encoding in place of the built-in one sees what the container states.
        var frameScale = 1_u32
        var usesBandReplication = false
        if encoding == .AacLc or encoding == .AacLatm
        {
            let format = catch Aac.streamFormat(decoderConfig, encoding == .AacLatm, ref source, packets) orelse {}
            if format.usesBandReplication
            {
                var first = 0_u64
                while first < packets.count and not packets[first].byteSize
                {
                    first += 1
                }

                let isCoded = first < packets.count and packets[first].decodedFrames() == format.coreFrames
                frameScale          = isCoded ? format.packetFrames / format.coreFrames : 1
                sampleRateHz        = format.sampleRate
                channels            = format.channels
                usesBandReplication = true
                if frameCount > Swag.U64.Max / frameScale
                {
                    fail OverflowError{"sound packet table is too large"}
                }

                frameCount *= frameScale
            }

            let layout = Aac.programLayout(decoderConfig, channels)
            speakerMask       = layout.speakerMask ? layout.speakerMask : speakerMask
            hasUnmappedLayout = hasUnmappedLayout or layout.isUnmapped
        }

        // Dependent substreams add their channels to the ones of the independent frame. A container can count
        // channels that the packets do not have.
        var losslessBits:  u32
        var layeredConfig: Array!{u8}
        if encoding == .Eac3
        {
            let unit = Dolby.AccessUnit.findLayered(ref source, packets)
            if unit.layerCount
            {
                channels      = unit.channels
                speakerMask   = unit.speakerMask
                layeredConfig = Dolby.layeredConfig(speakerMask)
            }
            else if unit.channels and unit.channels < channels
            {
                channels    = unit.channels
                speakerMask = unit.speakerMask
            }
        }
        // A container can describe the core alone, while the access units have more channels or a higher rate.
        else if encoding == .Dts
        {
            let format = try Dts.extendedFormat(ref source, packets)
            var stated: u64
            for packet in packets where packet.byteSize
            {
                stated = packet.decodedFrames()
                break
            }

            // Access units of another duration than the container states play their core.
            let isExtended = format.sampleRate != 0 and
                             stated != 0 and
                             format.frames % stated == 0 and
                             frameCount <= Swag.U64.Max / (format.frames / stated)
            if isExtended
            {
                frameScale    = cast(u32, format.frames / stated)
                frameCount    *= frameScale
                sampleRateHz  = format.sampleRate
                speakerMask   = Dts.waveMask(format.speakers)
                channels      = Swag.countOnes(speakerMask)
                layeredConfig = Dts.extendedConfig(format)
                losslessBits  = format.sampleBits
            }

            let info = catch Dts.firstFrameInfo(ref source, packets) orelse {}
            if not isExtended and
               info.channels and
               (info.channels < channels or (info.extended and info.channels == channels + 1))
            {
                channels    = info.channels
                speakerMask = info.speakerMask
            }
        }

        let sampleBits = losslessBits ? losslessBits : codedSampleBits(encoding, decoderConfig, ref source, packets)
        with var result: #returntype
        {
            .layout              = options.layout
            .path                = path
            .encoding            = encoding
            .sampleRate          = sampleRateHz
            .channelCount        = channels
            .bitsPerSample       = (sampleBits + 7) & ~7_u32
            .validBitsPerSample  = cast(u16, sampleBits)
            .waveSpeakerMask     = speakerMask
            .timelineStart       = options.timelineStartSeconds
            .packetCodecResolver = resolve
            .usesBandReplication = usesBandReplication
            .mediaName.add(cast([..] const u8, options.displayName))
            .mediaLanguage.add(cast([..] const u8, options.language))
        }

        if not result.waveSpeakerMask and not hasUnmappedLayout
        {
            switch channels
            {
            case 1: result.waveSpeakerMask = 0x0004
            case 2: result.waveSpeakerMask = 0x0003
            case 3: result.waveSpeakerMask = 0x0007
            case 4: result.waveSpeakerMask = encoding == .Flac or encoding == .Opus or encoding == .Vorbis ? 0x0033 : 0x0107
            case 5: result.waveSpeakerMask = 0x0037
            case 6: result.waveSpeakerMask = 0x003F
            case 7: result.waveSpeakerMask = encoding == .Alac ? 0x013F : 0x070F
            case 8: result.waveSpeakerMask = encoding == .Alac ? 0x00FF : 0x063F
            }
        }

        result.unmappedLayout = hasUnmappedLayout
        result.leadingTrim    = Math.min(options.leadingTrimFrames, frameCount) * frameScale
        result.trailingTrim   = Math.min(options.trailingTrimFrames, frameCount) * frameScale
        result.packets.reserve(packets.count)
        result.packetStarts.reserve(packets.count)
        result.decoderConfig = #move layeredConfig
        if result.decoderConfig.isEmpty()
        {
            result.decoderConfig.add(decoderConfig)
        }

        var decodedFrames = 0_u64
        var payloadBytes  = 0_u64
        for stated in packets
        {
            let packet = try stated.scaled(frameScale)

            // A player allocates what the longest packet decodes to.
            if packet.byteSize and packet.decodedFrames() > Math.max(MaxPacketFrames, 2 * cast(u64, packet.byteSize))
            {
                fail InvalidFormatError{"sound packet states more sample frames than its codec can decode"}
            }

            // A packet may complete no frame at all: the first Vorbis packet of a stream only
            // primes the overlap of the next one. One without payload is silence, so it needs
            // a duration.
            if not packet.byteSize and not packet.sampleFrameCount
            {
                fail BadParameterError{"sound packets need a payload or a duration"}
            }

            if packet.sourceOffset > sourceSize or cast(u64, packet.byteSize) > sourceSize - packet.sourceOffset
            {
                fail InvalidFormatError{"sound packet runs past the end of its source file"}
            }

            if decodedFrames > Swag.U64.Max - packet.sampleFrameCount or
               payloadBytes > Swag.U64.Max - packet.byteSize
            {
                fail OverflowError{"sound packet table is too large"}
            }

            result.packetStarts.add(decodedFrames)
            result.packets.add(packet)
            decodedFrames += packet.sampleFrameCount
            payloadBytes  += packet.byteSize
        }

        if decodedFrames != frameCount
        {
            fail InvalidFormatError{"sound packet durations do not match the declared frame count"}
        }

        if result.leadingTrim > Swag.U32.Max
        {
            fail UnsupportedFormatError{"sound priming exceeds the supported seek-discard range"}
        }

        if result.leadingTrim >= decodedFrames
        {
            fail InvalidFormatError{"sound priming consumes every decoded frame"}
        }

        if result.trailingTrim >= decodedFrames - result.leadingTrim
        {
            fail InvalidFormatError{"sound padding consumes every audible frame"}
        }

        if result.trailingTrim and result.trailingTrim >= result.packets.back().sampleFrameCount
        {
            fail BadParameterError{"sound padding consumes the final packet"}
        }

        result.frameCount      = frameCount - result.leadingTrim - result.trailingTrim
        result.dataSize        = payloadBytes
        result.durationSeconds = frameSeconds(result.frameCount, sampleRateHz)
        result.availableFields = .Format |
                                 .SampleRate |
                                 .ChannelCount |
                                 .BitsPerSample |
                                 .ValidBitsPerSample |
                                 .Duration |
                                 .FrameCount |
                                 .Data
        if not options.hasUnmappedLayout
        {
            result.availableFields |= .SpeakerMask
        }

        return result
    }

    // Creates a streamed PCM sound from a container's chunk index.
    //
    // The chunk table is copied, while sample bytes stay in `path` and are read only as playback
    // reaches them. Every chunk must hold complete interleaved sample frames in playback order, and
    // one without payload is that many frames of silence, which count in [[Audio.SoundFile.payloadSize]].
    // Supported encodings are those of [[Audio.pcmSampleBits]].
    //
    // `options` places and names the sound, states its speaker mask, and maps the chunk offsets onto
    // the file. A chunk is cut at any frame, so trimmed frames are left out of `packets`: the call fails
    // with [[Core.Errors.BadParameterError]] when a chunk or `options` asks for them to be omitted.
    func openPcmPacketStream(path: string,
                             encoding: SoundFileEncoding,
                             sampleRateHz,
                             channels: u32,
                             packets: [..] const SoundPacket,
                             options: PacketStreamOptions = {})->SoundFile fail
        where result from options.layout
    {
        let bitsPerSample = pcmSampleBits(encoding)
        if not bitsPerSample
        {
            fail UnsupportedFormatError{"packetized PCM stream only supports fixed-width samples"}
        }

        if not sampleRateHz or not channels
        {
            fail BadParameterError{"packetized PCM needs channels and a non-zero sample rate"}
        }

        if not packets.count
        {
            fail BadParameterError{"packetized PCM needs source chunks"}
        }

        if options.leadingTrimFrames or options.trailingTrimFrames
        {
            fail BadParameterError{"packetized PCM leaves trimmed frames out of its chunks"}
        }

        try checkSpeakerMask(options.speakerMask, channels)
        try checkTimelineStart(options.timelineStartSeconds)

        if options.channelOrder.count and options.layout
        {
            fail BadParameterError{"channel order applies to uncompressed sound that its container does not transform"}
        }

        var stored = try ByteSource.openFile(path, .ReadWrite, options.layout)
        if not options.channelOrder.count
        {
            return try indexPcmChunks(stored.size(), path, encoding, sampleRateHz, channels, packets, options)
        }

        var presented: Array!{SoundPacket}
        let reordered = try ReorderedFrames.create(packets, options.channelOrder, bitsPerSample / 8, channels, stored.size(), ref presented)
        let source    = try stored.openLayout(reordered, .ReadWrite)
        var result    = try indexPcmChunks(source.size(), path, encoding, sampleRateHz, channels, presented.toSlice(), options)
        result.reordered = #move reordered
        return result
    }

    // Opens the chunks of a PCM sound, which address a stream of `sourceSize` bytes.
    private func indexPcmChunks(sourceSize: u64,
                                path: string,
                                encoding: SoundFileEncoding,
                                sampleRateHz,
                                channels: u32,
                                packets: [..] const SoundPacket,
                                options: PacketStreamOptions)->SoundFile fail
        where result from options.layout
    {
        let bitsPerSample = pcmSampleBits(encoding)
        let bytesPerFrame = cast(u64, channels) * cast(u64, (bitsPerSample / 8))
        with var result: #returntype
        {
            .unmappedLayout     = options.hasUnmappedLayout
            .layout             = options.layout
            .path               = path
            .encoding           = encoding
            .sampleRate         = sampleRateHz
            .channelCount       = channels
            .bitsPerSample      = bitsPerSample
            .validBitsPerSample = cast(u16, bitsPerSample)
            .timelineStart      = options.timelineStartSeconds
            .waveSpeakerMask    = options.speakerMask or options.hasUnmappedLayout ? options.speakerMask : channels == 1 ? 0x0004 : channels == 2 ? 0x0003 : 0
            .mediaName.add(cast([..] const u8, options.displayName))
            .mediaLanguage.add(cast([..] const u8, options.language))
        }

        result.packets.reserve(packets.count)
        result.packetStarts.reserve(packets.count)

        for packet in packets
        {
            if not packet.sampleFrameCount or packet.isTrimmed()
            {
                fail BadParameterError{"PCM source chunks need sample frames, all of them audible"}
            }

            if packet.sourceOffset > sourceSize or cast(u64, packet.byteSize) > sourceSize - packet.sourceOffset
            {
                fail InvalidFormatError{"PCM source chunk runs past the end of its source file"}
            }

            let storedBytes = packet.sampleFrameCount * bytesPerFrame
            if packet.byteSize and packet.byteSize != storedBytes
            {
                fail InvalidFormatError{"PCM source chunk size does not match its sample-frame count"}
            }

            if result.frameCount > Swag.U64.Max - packet.sampleFrameCount or
               result.dataSize > Swag.U64.Max - storedBytes
            {
                fail OverflowError{"packetized PCM stream exceeds the supported size"}
            }

            result.packetStarts.add(result.frameCount)
            result.packets.add(packet)
            result.frameCount += packet.sampleFrameCount
            result.dataSize   += storedBytes
        }

        result.durationSeconds = frameSeconds(result.frameCount, sampleRateHz)
        result.availableFields = .Format |
                                 .SampleRate |
                                 .ChannelCount |
                                 .BitsPerSample |
                                 .ValidBitsPerSample |
                                 .Duration |
                                 .FrameCount |
                                 .Data
        if result.waveSpeakerMask
        {
            result.availableFields |= .SpeakerMask
        }

        return result
    }
}
