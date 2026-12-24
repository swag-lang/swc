//! Format: Video for Windows bitmap headers, as containers of that era carried them.
//! Supported: The size of the header, the four characters naming a codec, the codes that name MPEG-4 Part 2 or VC-1, and the names of the sound codecs of wave headers.
//! Not supported: Palettes, and any picture codec other than those named here.
//! Role: This file owns what a bitmap header says about a picture codec, for every container that carries one.
//
#global namespace Video
#global internal

using Core, Audio

// What a container that stored its frames whole took off their front, which is nothing.
var noStoredPrefix: [1] u8
func storedNothing()->[..] const u8 => noStoredPrefix[0 until 0]

// Size of the bitmap header a track of that era carries before anything else it states.
const BitmapInfoHeaderSize = 40_u64

// Where in that header the four characters naming the codec sit.
const BitmapCompressionOffset = 16_u64

// Packs four characters the way a bitmap header stores them, least significant first.
#[Swag.ConstExpr]
func fourCharacterCode(a, b, c, d: u32) => a | (b << 8) | (c << 16) | (d << 24)

// The four-character codes that name MPEG-4 Part 2.
//
// A track of that era states its codec the way an AVI file did, with four characters an encoder
// stamped into a bitmap header. Only codes that name ISO Part 2 belong here: the Microsoft codecs
// of the same years share the lineage but not the bitstream, so their codes are absent and a track
// naming one is refused rather than guessed at.
const Mpeg4FourCcs: [19] u32 = [
    fourCharacterCode('X'_u32, 'V'_u32, 'I'_u32, 'D'_u32),
    fourCharacterCode('D'_u32, 'I'_u32, 'V'_u32, 'X'_u32),
    fourCharacterCode('D'_u32, 'X'_u32, '5'_u32, '0'_u32),
    fourCharacterCode('F'_u32, 'M'_u32, 'P'_u32, '4'_u32),
    fourCharacterCode('M'_u32, 'P'_u32, '4'_u32, 'V'_u32),
    fourCharacterCode('M'_u32, 'P'_u32, '4'_u32, 'S'_u32),
    fourCharacterCode('M'_u32, '4'_u32, 'S'_u32, '2'_u32),
    fourCharacterCode('B'_u32, 'L'_u32, 'Z'_u32, '0'_u32),
    fourCharacterCode('R'_u32, 'M'_u32, 'P'_u32, '4'_u32),
    fourCharacterCode('S'_u32, 'E'_u32, 'D'_u32, 'G'_u32),
    fourCharacterCode('W'_u32, 'V'_u32, '1'_u32, 'F'_u32),
    fourCharacterCode('F'_u32, 'F'_u32, 'D'_u32, 'S'_u32),
    fourCharacterCode('F'_u32, 'V'_u32, 'F'_u32, 'W'_u32),
    fourCharacterCode('3'_u32, 'I'_u32, 'V'_u32, '2'_u32),
    fourCharacterCode('U'_u32, 'M'_u32, 'P'_u32, '4'_u32),
    fourCharacterCode('H'_u32, 'D'_u32, 'X'_u32, '4'_u32),
    fourCharacterCode('D'_u32, 'X'_u32, 'G'_u32, 'M'_u32),
    fourCharacterCode('S'_u32, 'M'_u32, 'P'_u32, '4'_u32),
    fourCharacterCode('P'_u32, 'M'_u32, '4'_u32, 'V'_u32)]

// Returns four characters in upper case.
//
// The case an encoder chose says who wrote the file, not what its frames hold.
func upperFourCc(code: u32)->u32
{
    var upper = 0_u32
    for shift in 4_u32
    {
        upper |= cast(u32, Latin1.toUpper(cast(u8, ((code >> (shift * 8)) & 0xFF)))) << (shift * 8)
    }

    return upper
}

// Format tags of wave headers beside those of uncompressed and MPEG audio.
const WaveTagVoice    = 0x000A_u32
const WaveTagAac      = 0x00FF_u32
const WaveTagWma1     = 0x0160_u32
const WaveTagWma2     = 0x0161_u32
const WaveTagWmaPro   = 0x0162_u32
const WaveTagLossless = 0x0163_u32
const WaveTagAc3      = 0x2000_u32
const WaveTagDts      = 0x2001_u32

// Names the sound that a wave header describes, or gives its format tag.
func waveCodecName(formatTag, sampleBits: u32)->String
{
    let encoding = Wav.formatEncoding(formatTag, sampleBits)
    if Audio.pcmSampleBits(encoding)
    {
        return String.from(encoding == .ALaw or encoding == .MuLaw ? "G.711" : "PCM")
    }

    if encoding == .Mp2 or encoding == .Mp3
    {
        return String.from(encoding == .Mp2 ? "MPEG Layer II" : "MP3")
    }

    switch formatTag
    {
    case WaveTagVoice:    return String.from("Windows Media Audio Voice")
    case WaveTagWma1:     return String.from("Windows Media Audio 1")
    case WaveTagWma2:     return String.from("Windows Media Audio 2")
    case WaveTagWmaPro:   return String.from("Windows Media Audio Professional")
    case WaveTagLossless: return String.from("Windows Media Audio Lossless")
    case WaveTagAac:      return String.from("AAC")
    case WaveTagAc3:      return String.from("AC-3")
    case WaveTagDts:      return String.from("DTS")
    default:              return Format.toString("0x%{X}", formatTag)
    }
}

// Whether four characters name a picture codec this module reads as MPEG-4 Part 2.
func isMpeg4FourCc(code: u32)->bool => Slice.contains(Mpeg4FourCcs, upperFourCc(code))

// Whether `code` names VC-1, or the WMV9 pictures that its simple and main profiles cover.
func isVc1FourCc(code: u32)->bool
{
    const Wmv3 = 0x33564D57_u32
    const Wvc1 = 0x31435657_u32
    let upper = upperFourCc(code)
    return upper == Wmv3 or upper == Wvc1
}

// The four characters a bitmap header names its codec with.
func bitmapCompression(header: [..] const u8)->u32
{
    if header.count < BitmapCompressionOffset + 4
    {
        return 0
    }

    var code = 0_u32
    for shift in 4_u64
    {
        code |= cast(u32, header[BitmapCompressionOffset + shift]) << cast(u32, (shift * 8))
    }

    return code
}

// The setup headers at the front of a coded sample: everything before the first coded plane.
//
// A track of that era states no setup headers in the container, and a decoder needs them before it
// can read anything, so they are taken from where the stream itself carries them.
func inlineSetupHeaders(sample: [..] const u8)->[..] const u8
{
    var at = Mpeg4.nextStartCode(sample, 0)
    while at < sample.count
    {
        let code = cast(u32, sample[at + 3])
        if code == Mpeg4.CodeVop
        {
            return sample[until at]
        }

        at = Mpeg4.nextStartCode(sample, at + 1)
    }

    return sample
}
