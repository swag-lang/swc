//! Format: Format-neutral sound codec registry.
//! Supported: Incremental and packet decoder registration, lookup, lifecycle, packet framing queries, and byte-progress reporting.
//! Not supported: This file does not decode or encode a concrete sound format.
//! Role: This file owns the common codec contracts and registry used by concrete codec subfolders.
//
#global #[Swag.StrictSafety]

using Core, Core.Errors, Swag

var g_Codecs:       SharedList!{CodecDesc}
var g_PacketCodecs: SharedList!{RegisteredPacketCodec}

// Converts encoded audio incrementally between sound-file encodings.
//
// A codec instance is created per streaming voice. Implementations borrow the
// input and output buffers only for the duration of each call.
public interface ICodec
{
    // Returns whether this codec can produce `encoding`.
    mtd canEncode(encoding: SoundFileEncoding)->bool

    // Returns whether this codec can consume `encoding`.
    mtd canDecode(encoding: SoundFileEncoding)->bool

    // Initializes decoder state and returns the number of input bytes consumed.
    //
    // `source` contains bytes from the start of the encoded stream.
    // Implementations may consume headers or initial sample data.
    mtd initialize(source: [..] const u8)->u64 fail

    // Decodes one chunk and reports produced and consumed byte counts.
    //
    // `destination` can have more room than the samples of `source` need, or less: the result says how far each one went.
    mtd decode(destination: [..] u8, source: [..] const u8)->CodecProgress fail
}

// Decodes independently indexed compressed access units to interleaved PCM16.
//
// A codec registered with [[Audio.registerPacketCodec]] always writes PCM16, which is widened for a caller that asks
// for [[Audio.SoundFile.decodeFloat32]].
//
// Packet codecs are used by container readers such as MP4. One instance belongs to one
// voice, so implementations may retain overlap, prediction, and filter state between calls.
public interface IPacketCodec
{
    // Returns whether this codec can consume `encoding`.
    mtd canDecode(encoding: SoundFileEncoding)->bool

    // Initializes codec state from the container's decoder configuration.
    mtd initialize(config: [..] const u8, sampleRateHz, channels: u32) fail
        where ends me

    // Restores the state used before the first access unit.
    mtd reset()
        where ends me

    // Decodes one complete access unit to interleaved PCM16 at the start of `destination`, and returns bytes written.
    mtd decodePacket(destination: [..] u8, packet: [..] const u8)->u64 fail
        where ends me
}

// Returns whether `encoding` names packets a packet codec decodes.
//
// A packetized sound is one whose payload is a sequence of independently indexed compressed
// access units. Fixed-width sample encodings are chunked and go through the PCM conversion path.
public func isPacketEncoding(encoding: SoundFileEncoding)->bool
{
    switch encoding
    {
    case .AacLc, .AacLatm, .Ac3, .Eac3, .Dts, .Flac, .Mp3, .Mp2, .AdpcmMs, .AdpcmIma,
         .AdpcmImaQt, .Alac, .Vorbis, .Opus, .PcmDvd, .PcmAes3, .PcmPlanar, .WavPack, .Ape:
        return true

    default: return false
    }
}

// Returns the storage width of one channel sample of a fixed-width `encoding`, in bits.
//
// These are the encodings [[Audio.SoundFile.openPcmPacketStream]] takes: linear PCM, floating-point
// samples, and G.711. The result is zero for every other encoding.
public func pcmSampleBits(encoding: SoundFileEncoding)->u32
{
    switch encoding
    {
    case .Pcm8, .Pcm8Signed, .ALaw, .MuLaw:      return 8
    case .Pcm16, .Pcm16Be:                       return 16
    case .Pcm24, .Pcm24Be:                       return 24
    case .Pcm32, .Pcm32Be, .Float32, .Float32Be: return 32
    case .Float64, .Float64Be:                   return 64
    default: return 0
    }
}

// Returns whether packets of `encoding` need the decoder configuration their container carries.
//
// That configuration travels beside the stream: the AAC audio-specific config, the FLAC stream
// information, the ALAC specific configuration, the Vorbis headers, the Opus identification header,
// the sample description of DVD linear PCM, the channels of AES3 elements,
// the sample encoding of planar PCM.
public func packetEncodingNeedsConfig(encoding: SoundFileEncoding)->bool
{
    switch encoding
    {
    case .AacLc, .AacLatm, .Flac, .Alac, .Vorbis, .Opus, .PcmDvd, .PcmAes3, .PcmPlanar, .Ape: return true
    default: return false
    }
}

// Returns the number of sample frames that an ADPCM block of `blockBytes` decodes to, or zero for a block too
// short to hold its header.
//
// `encoding` is [[Audio.SoundFileEncoding.AdpcmMs]] or [[Audio.SoundFileEncoding.AdpcmIma]], and the result is
// zero for any other. The last block of a stream can be shorter than the others.
public func adpcmBlockFrameCount(encoding: SoundFileEncoding, channels, blockBytes: u32)->u32
{
    let isBlock = encoding == .AdpcmMs or encoding == .AdpcmIma
    return isBlock and channels ? cast(u32, Adpcm.blockFrameCount(encoding, channels, blockBytes)) : 0
}

// Reads the size and audio shape of an MPEG Layer III frame from its four-byte header.
//
// `byteSize` includes the header and `sampleFrames` counts frames across all channels.
// An invalid or unsupported header fails. The frame payload need not be present.
public func mp3FrameInfo(header: [..] const u8)->struct {byteSize: u32, sampleFrames: u32, sampleRate: u32, channels: u32} fail
{
    let frame = try Mp3.readHeader(header)
    return {cast(u32, frame.frameBytes), frame.frameSamples, frame.sampleRate, frame.channels}
}

// Returns the encoding to read the MPEG audio frame that starts `header` with.
//
// Containers identify MPEG audio without saying which layer it is. The result is
// [[Audio.SoundFileEncoding.Mp2]] for a Layer II frame and [[Audio.SoundFileEncoding.Mp3]] for
// anything else. It does not validate the header: [[Audio.elementaryFrame]] refuses what is not a
// frame of that encoding, Layer I included.
public func mpegAudioEncoding(header: [..] const u8)->SoundFileEncoding
    => header.count >= 2 and header[0] == 0xFF and (header[1] & 0xE6) == 0xE4 ? .Mp2 : .Mp3

// Locates one self-delimited frame of an elementary sound stream and describes its sound.
public struct ElementaryFrame
{
    public
    {
        byteSize:     u32      // Size of the whole frame in the stream, in bytes.
        headerSize:   u32      // Leading bytes that belong to the stream and not to the packet a decoder takes.
        sampleFrames: u32      // Decoded sample frames, or zero for a frame that only extends the one before it.
        sampleRate:   u32      // Sample frames per second, in hertz, or zero when an earlier frame states it.
        channels:     u32      // Number of interleaved channels, or zero when an earlier frame states it.
        speakerMask:  u32      // WAVE speaker mask, or zero when the channel count alone decides it.
        isExtension:  bool     // Its channels add to the frame before it, and the two make one packet.
    }
}

// Describes the sound of an AAC stream before and after the tools of HE-AAC.
//
// HE-AAC codes the low bands of the sound, often as one channel, and rebuilds the rest from
// parameters beside them. Containers disagree on which of the two shapes they state.
public struct AacFormat
{
    public
    {
        coreSampleRate:      u32      // Sample rate of the coded channels, in hertz.
        coreChannels:        u32      // Number of coded channels.
        sampleRate:          u32      // Sample rate of the decoded sound, in hertz.
        channels:            u32      // Number of decoded channels.
        packetFrames:        u32      // Decoded sample frames in every packet.
        usesBandReplication: bool     // The stream is HE-AAC.
        coreFrames:          u32      // Sample frames of the coded channels in every packet, 1024 or 960.
    }
}

// Reads the shape of an AAC stream from its decoder configuration and its first packets.
//
// `config` is the MPEG-4 `AudioSpecificConfig` record. It can leave HE-AAC unstated, so packets are
// read from `source` when it does; one that cannot be read shows nothing. Fails when `config` describes
// a stream that [[Audio.PacketDecoder.aacLc]] does not decode.
public func aacFormat(config: [..] const u8, source: *ByteSource, packets: [..] const SoundPacket)->AacFormat fail
    where ends source.window
        => try Aac.streamFormat(config, false, source, packets)

// Describes the sound of an ALAC stream.
public struct AlacFormat
{
    public
    {
        decoderConfig: Array!{u8}     // Configuration that the packets need, without what a container puts around it.
        packetFrames:  u32            // Decoded sample frames in every packet but the last, which can have less.
        sampleRate:    u32            // Sample rate, in hertz.
        channels:      u32            // Number of channels.
        sampleBits:    u32            // Width of one channel sample, in bits.
    }
}

// Reads the shape of an ALAC stream from the record of its container.
//
// `record` is the configuration, alone or inside the `frma` and `alac` atoms of QuickTime. The sample entry of a
// container can state another rate or width. Fails when the configuration is truncated or not supported.
public func alacFormat(record: [..] const u8)->AlacFormat fail
{
    let config = try Alac.findConfig(record)
    let stream = try Alac.readConfig(config)
    var result: AlacFormat
    result.decoderConfig.add(config)
    result.packetFrames = stream.frameSamples
    result.sampleRate   = stream.sampleRate
    result.channels     = stream.channels
    result.sampleBits   = stream.sampleBits
    return result
}

// Number of leading bytes that describe any frame [[Audio.elementaryFrame]] reads.
public const ElementaryFrameHeaderBytes = 256_u64

// Reads the frame at the start of `bytes`, taken from an elementary stream of `encoding`.
//
// A transport or program stream carries sound as such a stream, without a packet table. AAC must
// be framed by ADTS headers, or by the synchronized elements of LATM for
// [[Audio.SoundFileEncoding.AacLatm]], and its frames describe the coded channels, before HE-AAC adds
// to them; AC-3, E-AC-3, DTS, and MPEG Layers II and III frame themselves.
// [[Audio.ElementaryFrameHeaderBytes]] bytes are enough and fewer can fail, except at the end of
// the stream. Fails when no supported frame starts there, and for every other encoding.
public func elementaryFrame(encoding: SoundFileEncoding, bytes: [..] const u8)->ElementaryFrame fail
{
    switch encoding
    {
    case .AacLc:
        return try Aac.elementaryFrame(bytes)

    case .AacLatm:
        return try Aac.latmElementaryFrame(bytes)

    case .Mp3:
        let frame = try mp3FrameInfo(bytes)
        return {frame.byteSize, 0, frame.sampleFrames, frame.sampleRate, frame.channels}

    case .Mp2:
        let frame = try Mp2.readHeader(bytes)
        return {cast(u32, frame.frameBytes), 0, Mp2.FrameSamples, frame.sampleRate, frame.channels}

    case .Ac3:
        let frame = try Dolby.ac3FrameInfo(bytes)
        return {cast(u32, frame.frameBytes), 0, frame.frames, frame.sampleRate, frame.channels, frame.speakerMask}

    case .Eac3:

        // A substream other than the first independent one adds channels or another programme to
        // the frame before it. The first one alone is a complete sound, clause E.2.8.2. It can be a frame of AC-3,
        // which players without the other channels read.
        if bytes.count >= 6 and not Dolby.isEnhancedFrame(bytes)
        {
            return try elementaryFrame(.Ac3, bytes)
        }

        let frame  = try Dolby.eac3FrameInfo(bytes)
        let isMain = (bytes[2] & 0x38) == 0 and (bytes[2] >> 6) != 1
        return {cast(u32, frame.frameBytes), 0, isMain ? frame.frames : 0, frame.sampleRate, frame.channels, frame.speakerMask, (bytes[2] >> 6) == 1}

    case .Dts:

        // An extension substream completes the core before it, or has a sound of its own. Its header says so
        // when it is there in full.
        let extension = Dts.extensionSubstreamBytes(bytes)
        if extension
        {
            let alone = catch Dts.extensionFrameInfo(bytes) orelse {}
            return {cast(u32, extension), 0, alone.frames, alone.sampleRate, alone.channels, alone.speakerMask, not alone.frames}
        }

        let frame = try Dts.frameInfo(bytes)
        return {cast(u32, frame.frameBytes), 0, frame.frames, frame.sampleRate, frame.channels, frame.speakerMask}

    default:
        fail UnsupportedFormatError{"sound encoding has no self-delimited frames"}
    }
}

// Returns the decoder configuration of the elementary stream whose frame starts `bytes`.
//
// The result is what [[Audio.SoundFile.openPacketStream]] takes. It is empty for an encoding
// whose packets describe themselves, which [[Audio.packetEncodingNeedsConfig]] reports. A LATM
// element whose [[Audio.ElementaryFrame.sampleRate]] is zero has no configuration to return, and fails.
public func elementaryDecoderConfig(encoding: SoundFileEncoding, bytes: [..] const u8)->Array!{u8} fail
{
    if encoding == .AacLc
    {
        return try Aac.elementaryConfig(bytes)
    }

    if encoding == .AacLatm
    {
        return try Aac.latmElementaryConfig(bytes)
    }

    return {}
}

// Returns the number of sample frames one packet of `encoding` decodes to.
//
// A container builds its packet index before any decoding happens, so this reads the count from
// the packet header rather than decoding the packet. `packet` needs to hold the header only, not
// the whole access unit. Opus duration is in its table of contents; Vorbis duration also depends
// on the preceding packet, and the ones of ALAC and of 960-sample AAC on the configuration:
// [[Audio.PacketDurationProbe]] measures them.
#[Swag.Propagate]
public func packetFrameCount(encoding: SoundFileEncoding, packet: [..] const u8)->u32 fail
{
    switch encoding
    {
    case .AacLc, .AacLatm:
        return 1024

    case .Ac3:
        return Dolby.ac3PacketFrameCount(packet)

    case .Eac3:
        return Dolby.eac3PacketFrameCount(packet)

    case .Dts:
        return Dts.packetFrameCount(packet)

    case .Flac:
        return Flac.packetFrameCount(packet)

    case .Mp3:
        return Mp3.packetFrameCount(packet)

    case .Mp2:
        discard Mp2.readHeader(packet)
        return Mp2.FrameSamples

    case .Opus:
        let count = Opus.packetFrames(packet)
        if not count
        {
            fail InvalidFormatError{"Opus packet has an invalid table of contents"}
        }

        return cast(u32, count)

    case .AdpcmMs, .AdpcmIma:
        fail UnsupportedFormatError{"ADPCM block durations follow from the WAVE format, not from the block"}

    case .AdpcmImaQt:
        fail UnsupportedFormatError{"QuickTime ADPCM durations follow from the packet size and channel count"}

    case .Alac:
        fail UnsupportedFormatError{"ALAC packet duration needs the stream configuration"}

    case .WavPack:
        return WavPack.packetFrameCount(0, packet)

    case .Ape:
        fail UnsupportedFormatError{"Monkey's Audio frame duration follows from the file header"}

    case .Vorbis:
        fail UnsupportedFormatError{"Vorbis packet duration needs the preceding packet and stream configuration"}

    default:
        fail UnsupportedFormatError{"unsupported packetized sound encoding"}
    }
}

// Measures the duration of the packets a container indexes, in stream order.
//
// A Vorbis packet's duration depends on the block size of the preceding packet and the modes in
// the stream's setup header. AAC, AC-3, E-AC-3, DTS, FLAC, MP2, MP3, and Opus state their duration in
// the packet header, which [[Audio.packetFrameCount]] reads. ALAC states the usual duration in its
// configuration. When configured for Vorbis, one probe
// serves one stream: create it from the decoder configuration the container carries, then feed it
// every packet in order.
#[Swag.NoCopy]
public struct PacketDurationProbe
{
    encoding: SoundFileEncoding
    vorbis:   Vorbis.DurationProbe     // The Vorbis stream state, once a stream of Vorbis is configured.
    wavPack:  u32     // Version of the blocks, which a container without it leaves in the packets.
    alac:     Alac.StreamConfig
    aac:      u32     // Sample frames of the coded channels in every AAC packet.
}

public impl PacketDurationProbe
{
    // Prepares the probe for one stream of `encoding`, whose decoder configuration is `config`.
    mtd initialize(encoding: SoundFileEncoding, config: [..] const u8) fail
        where ends .vorbis
    {
        .vorbis   = {}
        .encoding = encoding
        if encoding == .Alac
        {
            .alac = try Alac.readConfig(config)
        }

        if encoding == .AacLc or encoding == .AacLatm
        {
            let format = catch Aac.AudioConfig.parse(config) orelse {}
            .aac = format.frameSamples
        }

        .wavPack = WavPack.configVersion(config)

        if encoding != .Vorbis
        {
            return
        }

        try .vorbis.initialize(config)
    }

    // Returns the number of sample frames `packet` decodes to.
    //
    // Only Vorbis needs packets in stream order because its duration depends on the previous
    // packet. Opus duration comes from each packet's header.
    mtd frames(packet: [..] const u8)->u32 fail
    {
        switch .encoding
        {
        case .Vorbis:
            return try .vorbis.frames(packet)

        case .Alac:
            return try Alac.packetFrameCount(.alac, packet)

        case .AacLc, .AacLatm:
            return .aac

        case .WavPack:
            return try WavPack.packetFrameCount(.wavPack, packet)

        case .Opus:
            let count = Opus.packetFrames(packet)
            if not count
            {
                fail InvalidFormatError{"Opus packet has an invalid table of contents"}
            }

            return cast(u32, count)

        default:
            return try packetFrameCount(.encoding, packet)
        }
    }
}

// Describes the byte-level progress of one incremental codec operation.
public struct CodecProgress
{
    public
    {
        bytesWritten: u64     // Bytes produced in the destination buffer.
        bytesRead:    u64     // Bytes consumed from the source buffer.
    }
}

struct CodecDesc
{
    type: *const Swag.TypeInfoStruct
    itf:  ICodec
}

struct RegisteredPacketCodec
{
    type: *const Swag.TypeInfoStruct
    itf:  IPacketCodec
}

// Returns whether `type` opens with the registry header every codec instance is destroyed through.
//
// A voice allocates a codec by its type, hands the caller an interface, and later reads the
// concrete type and the allocator back out of the first bytes of the instance. A codec that does
// not start with [[Audio.Codec]] therefore destroys something else, and nothing says so until the
// process faults inside the destructor.
#[Swag.ConstExpr]
func startsWithCodecHeader(type: *const Swag.TypeInfoStruct)->bool
{
    for field in type.fields
    {
        let fieldType = field.pointedType()
        if field.offset != 0 or not fieldType
        {
            continue
        }

        if fieldType.crc == #typeof(Codec).crc
        {
            return true
        }
    }

    return false
}

// Registers a codec implementation for subsequent voice creation.
//
// `T` must implement [[Audio.ICodec]]. Registration stores its type and
// interface dispatch table; codec instances are allocated on demand.
public func registerCodec!{T}()
{
    #assert(Reflection.hasInterface(#typeof(T), ICodec))
    #assert(startsWithCodecHeader(#typeof(T)))

    registerCodecImplementation(#typeof(T), Swag.makeInterface(null, #typeof(T), ICodec))
}

// Non-generic bridge used by registerCodec after its body is instantiated in the caller's
// module. The registry itself remains module-internal.
#[Swag.NoDoc]
public func registerCodecImplementation(type: *const Swag.TypeInfoStruct, itf: ICodec)
    where g_Codecs keeps itf
{
    g_Codecs.add({type, itf})
}

// Registers a packet codec implementation for subsequent voice creation.
//
// `T` must implement [[Audio.IPacketCodec]]. Registration stores its type and
// interface dispatch table; codec instances are allocated on demand.
public func registerPacketCodec!{T}()
{
    #assert(Reflection.hasInterface(#typeof(T), IPacketCodec))
    #assert(startsWithCodecHeader(#typeof(T)))

    registerPacketCodecImplementation(#typeof(T), Swag.makeInterface(null, #typeof(T), IPacketCodec))
}

// Non-generic bridge used by registerPacketCodec after its body is instantiated in the
// caller's module.
#[Swag.NoDoc]
public func registerPacketCodecImplementation(type: *const Swag.TypeInfoStruct, itf: IPacketCodec)
    where g_PacketCodecs keeps itf
{
    g_PacketCodecs.add({type, itf})
}

// Returns the type of the registered codec that converts `sourceEncoding` to `destinationEncoding`, or null.
func findCodec(destinationEncoding, sourceEncoding: SoundFileEncoding)->maybe *const Swag.TypeInfoStruct
{
    for codec in g_Codecs where codec.itf.canEncode(destinationEncoding) and codec.itf.canDecode(sourceEncoding)
    {
        return codec.type
    }

    return null
}

// Stores the source, destination, and concrete type of a codec instance.
//
// Every codec implementation declares a `Codec` as its first field: a voice reads the concrete
// type and the allocator back from it to destroy the instance. [[Audio.registerCodec]] and
// [[Audio.registerPacketCodec]] check this layout at compile time.
public struct Codec
{
    public readonly
    {
        sourceEncoding:      SoundFileEncoding     // Encoding read from the sound file.
        destinationEncoding: SoundFileEncoding     // Encoding requested by the active backend.
    }

    internal
    {
        // Concrete codec type used for destruction.
        late type: *const Swag.TypeInfoStruct
        late allocationAllocator: IAllocator
    }
}

// Makes an instance of a codec whose type was registered, or described by [[describePacketCodec]].
//
// [[destroyCodec]] releases it.
func newCodec(type: *const Swag.TypeInfoStruct, source, destination: SoundFileEncoding, allocator: IAllocator)->*Codec
{
    Swag.assert(startsWithCodecHeader(type))
    let storage = Memory.new(type, allocator)
    #[Swag.Trusted("The test above finds a codec header at the start of the new object")]
    {
        let codec = cast(*Codec, storage)
        codec.configure(source, destination, type, allocator)
        return codec
    }
}

// Releases a codec that [[newCodec]] made.
func destroyCodec(codec: ICodec)
    where ends codec
{
    #[Swag.Trusted("The module only keeps the codecs that 'newCodec' made, which start with this header")]
    {
        cast(*Codec, unwrap codec.buffer).destroy()
    }
}

// Releases a packet codec that [[newCodec]] made.
func destroyCodec(codec: IPacketCodec)
    where ends codec
{
    #[Swag.Trusted("The module only keeps the codecs that 'newCodec' made, which start with this header")]
    {
        cast(*Codec, unwrap codec.buffer).destroy()
    }
}

// Returns the samples of type `T` that the bytes of a buffer hold, without the rest that is no whole sample.
#[Swag.Inline]
func samplesOf!{T}(bytes: [..] u8)->[..] T
    when T == s16 or T == u16 or T == s32 or T == f32
    where result from bytes
    where never writes
{
    #[Swag.Trusted("The slice has the bytes of this count of samples, and any bytes make a valid number")]
    {
        return Swag.makeSlice(cast([*] T, bytes.buffer), bytes.count / #sizeof(T))
    }
}

impl Codec
{
    mtd configure(sourceEncoding, destinationEncoding: SoundFileEncoding, type: *const Swag.TypeInfoStruct, allocator: IAllocator)
        where .allocationAllocator keeps allocator
        where .type keeps type
    {
        .sourceEncoding      = sourceEncoding
        .destinationEncoding = destinationEncoding
        .type = type
        .allocationAllocator = allocator
    }

    // Whether the codec writes Float32 samples. A codec that only knows PCM16 is never asked to.
    mtd const writesFloat32()->bool => .destinationEncoding == .Float32

    // Returns the size of one channel sample of the output, in bytes.
    mtd const sampleBytes()->u64 => .writesFloat32() ? #sizeof(f32) : #sizeof(s16)

    // Destroys the codec that starts with this header, and frees it.
    mtd destroy()
        where ends me
    {
        let allocator = .allocationAllocator
        if .type.opDrop
        {
            .type.opDrop(me)
        }

        Memory.free(me, cast(u64, .type.sizeof), allocator)
    }
}

// Registers the built-in PCM codecs.
#init
{
    registerCodec!{CodecPcmToPcm16}()
    registerCodec!{CodecPcmToFloat32}()
}
