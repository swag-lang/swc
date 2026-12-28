#global #[Swag.StrictSafety]

using Core

alias PacketCodecResolver      = func(SoundFileEncoding)->PacketCodecDesc
alias PacketCodecBinder        = func(*Codec, *const Swag.TypeInfoStruct)->IPacketCodec
alias PacketOfflinePreparation = func(IPacketCodec, [..] const u8) fail

struct PacketCodecDesc
{
    type:              maybe *const Swag.TypeInfoStruct
    bind:              maybe PacketCodecBinder
    independentFrames: bool
    prepareOffline:    maybe PacketOfflinePreparation
    canWriteFloat32:   bool     // The codec writes Float32 samples when its destination encoding says so.
}

impl PacketCodecDesc
{
    mtd const create(encoding: SoundFileEncoding, allocator: Swag.IAllocator, output = SoundFileEncoding.Pcm16)->IPacketCodec
    {
        let type = unwrap .type
        return .bind!(newCodec(type, encoding, output, allocator), type)
    }
}

func describePacketCodec!{T}(independentFrames = false, prepareOffline: maybe PacketOfflinePreparation = null, canWriteFloat32 = false)->PacketCodecDesc
{
    #assert(Reflection.hasInterface(#typeof(T), IPacketCodec))
    #assert(startsWithCodecHeader(#typeof(T)))
    let bind: PacketCodecBinder = func(codec, _)
    {
        Swag.assert(codec.type == #typeof(T))
        #[Swag.Trusted("The test above finds the type of the object that starts with this header")]
        {
            return Swag.makeInterface(codec, #typeof(T), IPacketCodec)
        }
    }
    return {#typeof(T), bind, independentFrames, prepareOffline, canWriteFloat32}
}

// Selects a built-in decoder for indexed audio packets.
//
// A selection can be reused across tracks. Each voice or offline decode creates its own codec
// state when it first reads the packets.
#[Swag.Opaque]
public struct PacketDecoder
{
    encoding: SoundFileEncoding
    resolve:  maybe PacketCodecResolver
}

public impl PacketDecoder
{
    // Selects the AAC Low Complexity packet decoder.
    func aacLc()->PacketDecoder => {.AacLc, ref Aac.packetCodec}

    // Selects the Dolby Digital AC-3 packet decoder.
    func ac3()->PacketDecoder => {.Ac3, ref Dolby.ac3PacketCodec}

    // Selects the MPEG Layer III packet decoder.
    func mp3()->PacketDecoder => {.Mp3, ref Mp3.packetCodec}

    // Selects the Apple Lossless packet decoder.
    func alac()->PacketDecoder => {.Alac, func(_) => Alac.packetCodec()}

    // Selects the MPEG Layer II packet decoder.
    func mp2()->PacketDecoder => {.Mp2, func(_) => Mp2.packetCodec()}
}

private func bindRegisteredPacketCodec(codec: *Codec, type: *const Swag.TypeInfoStruct)->IPacketCodec
{
    Swag.assert(codec.type == type)
    #[Swag.Trusted("The test above finds the type of the object that starts with this header")]
    {
        return unwrap Swag.makeInterface(codec, type, IPacketCodec)
    }
}

func findPacketCodec(encoding: SoundFileEncoding)->PacketCodecDesc
{
    switch encoding
    {
    case .AacLc, .AacLatm: return Aac.packetCodec(encoding)
    case .Ac3:             return Dolby.ac3PacketCodec(encoding)
    case .Eac3:            return Dolby.eac3PacketCodec()
    case .Dts:             return Dts.packetCodec()
    case .Flac:            return Flac.packetCodec()
    case .Mp3:             return Mp3.packetCodec(encoding)
    case .Mp2:             return Mp2.packetCodec()
    case .AdpcmMs, .AdpcmIma, .AdpcmImaQt: return Adpcm.packetCodec()
    case .Vorbis:          return Vorbis.packetCodec()
    case .Opus:            return Opus.packetCodec()
    case .PcmDvd:          return dvdPcmPacketCodec()
    case .PcmAes3:         return aes3PacketCodec()
    case .PcmPlanar:       return planarPacketCodec()
    case .Alac:            return Alac.packetCodec()
    case .WavPack:         return WavPack.packetCodec()
    case .Ape:             return Ape.packetCodec()
    default:               break
    }

    for codec in g_PacketCodecs where codec.itf.canDecode(encoding)
    {
        return {type: codec.type, bind: ref bindRegisteredPacketCodec}
    }

    return {}
}
