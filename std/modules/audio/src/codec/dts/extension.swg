//! Format: Extension substreams of DTS-HD.
//! Supported: The header, the static description, and the descriptor of the first asset: its channels, its rate, and the place of its coded parts.
//! Not supported: Mixing several assets into one presentation, and a core frame inside an extension substream.
//! Role: This file finds the parts of the sound that a DTS-HD access unit has beside its core frame.
//
#global #[Swag.StrictSafety]
#global namespace Dts

using Core, Core.Errors

const ExtensionSampleRates: [16] u32 = [
    8_000, 16_000, 32_000, 64_000, 128_000, 22_050, 44_100, 88_200,
    176_400, 352_800, 12_000, 24_000, 48_000, 96_000, 192_000, 384_000]

// Parts an asset can have beside a core frame, as bits of its coding mask.
private const PartCore      = 0x010_u32
private const PartBitRate   = 0x020_u32
private const PartChannels  = 0x040_u32
private const PartRate      = 0x080_u32
private const PartLowRate   = 0x100_u32
private const PartLossless  = 0x200_u32
private const CoreSubstream = 0x001_u32

// The first asset of an extension substream.
struct ExtensionAsset
{
    index:         u32      // Number of the substream.
    byteSize:      u64      // Size of the substream.
    followsCore:   bool     // The asset completes the core frame before the substream.
    sampleRate:    u32      // Highest rate of its channels, or zero without the static description.
    channels:      u32
    speakers:      u32      // DTS speaker mask, or zero when it is not stated.
    isSpeakerFeed: bool     // Every channel is the feed of one speaker.
    seconds:       f64      // Duration, or zero without the static description.

    // Parts of the asset, all inside the substream. An absent one is empty.
    lossless:     [..] const u8 = []
    bitRate:      [..] const u8 = []
    moreChannels: [..] const u8 = []
    rate:         [..] const u8 = []
    lowRate:      [..] const u8 = []

    // The first lossless frame that starts here, for a stream whose peaks are spread over frames.
    hasLosslessSync: bool
    losslessOffset:  u64
    losslessDelay:   u32
}

// Counts the speakers of a mask of pairs and single ones, table 7-10.
private func maskSpeakers(mask: u32)->u32
{
    const Pairs = 0xAE66_u32
    return Swag.countOnes(mask) + Swag.countOnes(mask & Pairs)
}

// Returns the size of the DTS-HD extension substream at the start of `bytes`, or zero without one.
func extensionSubstreamBytes(bytes: [..] const u8)->u64
{
    if bytes.count < ExtensionHeaderBytes or Math.readBigEndian!{u32}(bytes, 0) != ExtensionSubstreamSync
    {
        return 0
    }

    // Eight bits of the user and two of the index come before the flag that widens both sizes.
    let fields = Math.readBigEndian!{u64}(bytes, 4) >> 16
    let isWide = (fields >> 37) & 1
    return (isWide ? (fields >> 5) & 0xF_FFFF : (fields >> 13) & 0xFFFF) + 1
}

// Reads the header of the extension substream at the start of `bytes`. Its parts are found only when
// `bytes` has the whole of it.
func readExtension(bytes: [..] const u8)->ExtensionAsset fail
{
    var result: ExtensionAsset
    result.byteSize = extensionSubstreamBytes(bytes)
    if not result.byteSize
    {
        fail InvalidFormatError{"DTS-HD extension substream has no sync word"}
    }

    var reader = ExtensionReader{data: bytes, bit: 40}
    result.index = reader.read(2)
    let isWide      = reader.readFlag()
    let headerBytes = cast(u64, reader.read(isWide ? 12 : 8)) + 1
    let sizeBits    = isWide ? 20_u32 : 16
    discard reader.read(sizeBits)
    if headerBytes > result.byteSize or headerBytes > bytes.count or headerBytes < ExtensionHeaderBytes
    {
        fail InvalidFormatError{"DTS-HD extension substream header is truncated"}
    }

    if not isIntact(bytes[5 until headerBytes])
    {
        fail InvalidFormatError{"DTS-HD extension substream header is damaged"}
    }

    reader.data = bytes[until headerBytes]
    let isDescribed = reader.readFlag()
    var assetCount  = 1_u32
    var hasMixing: bool
    var mixes:     [4] u32
    var mixCount:  u32
    if isDescribed
    {
        const ReferenceRates: [4] f64 = [32_000, 44_100, 48_000, 48_000]
        let clock = ReferenceRates[reader.read(2)]
        result.seconds = 512.0 * cast(f64, reader.read(3) + 1) / clock
        if reader.readFlag()
        {
            reader.skip(36)
        }

        let presentations = reader.read(3) + 1
        assetCount = reader.read(3) + 1
        var substreams: [8] u32
        for index in presentations
        {
            substreams[index] = reader.read(result.index + 1)
        }

        for index in presentations
        {
            reader.skip(8 * Swag.countOnes(substreams[index]))
        }

        hasMixing = reader.readFlag()
        if hasMixing
        {
            discard reader.read(2)
            let maskBits = (reader.read(2) + 1) << 2
            mixCount = reader.read(2) + 1
            for index in mixCount
            {
                mixes[index] = maskSpeakers(reader.read(maskBits))
            }
        }
    }

    let assetBytes = cast(u64, reader.read(sizeBits)) + 1
    reader.skip(cast(u64, assetCount - 1) * sizeBits)
    if headerBytes + assetBytes > result.byteSize
    {
        fail InvalidFormatError{"DTS-HD asset is larger than its substream"}
    }

    let mix = mixes[until mixCount]
    try readDescriptor(ref result, ref reader, isDescribed, hasMixing, mix, sizeBits, bytes, headerBytes, headerBytes + assetBytes)
    return result
}

private func readDescriptor(asset: *ExtensionAsset, reader: *ExtensionReader, isDescribed, hasMixing: bool, mixes: [..] const u32, sizeBits: u32, bytes: [..] const u8, start, end: u64) fail
{
    discard reader.read(9)
    discard reader.read(3)
    var hasStereo, hasSix: bool
    if isDescribed
    {
        if reader.readFlag()
        {
            discard reader.read(4)
        }

        if reader.readFlag()
        {
            discard reader.read(24)
        }

        if reader.readFlag()
        {
            reader.skip(8 * (cast(u64, reader.read(10)) + 1))
        }

        discard reader.read(5)
        asset.sampleRate    = ExtensionSampleRates[reader.read(4)]
        asset.channels      = reader.read(8) + 1
        asset.isSpeakerFeed = reader.readFlag()
        if asset.isSpeakerFeed
        {
            hasStereo      = asset.channels > 2 and reader.readFlag()
            hasSix         = asset.channels > 6 and reader.readFlag()
            asset.speakers = readSpeakers(reader)
        }
        else
        {
            discard reader.read(3)
        }
    }

    let hasRange = reader.readFlag()
    if hasRange
    {
        discard reader.read(8)
    }

    if reader.readFlag()
    {
        discard reader.read(5)
    }

    if hasRange and hasStereo
    {
        discard reader.read(8)
    }

    if hasMixing and reader.readFlag()
    {
        skipMixing(reader, mixes, asset.channels, hasStereo, hasSix)
    }

    // The parts follow each other in the order of the bits of the mask.
    let mode = reader.read(2)
    var mask: u32
    switch mode
    {
    case 0:  mask = reader.read(12)
    case 1:  mask = PartLossless
    case 2:  mask = PartLowRate
    default: fail UnsupportedFormatError{"DTS-HD asset uses an auxiliary coder"}
    }

    asset.followsCore = not mode and (mask & CoreSubstream) != 0
    if mask & PartCore
    {
        fail UnsupportedFormatError{"DTS-HD core inside an extension substream is not supported"}
    }

    var bitRateBytes, channelBytes, rateBytes, lowRateBytes, losslessBytes: u64
    if mask & PartBitRate
    {
        bitRateBytes = reader.read(14) + 1
    }

    if mask & PartChannels
    {
        channelBytes = reader.read(14) + 1
    }

    if mask & PartRate
    {
        rateBytes = reader.read(12) + 1
    }

    if mask & PartLowRate
    {
        lowRateBytes = reader.read(14) + 1
        if reader.readFlag()
        {
            discard reader.read(2)
        }
    }

    if mask & PartLossless
    {
        losslessBytes         = cast(u64, reader.read(sizeBits)) + 1
        asset.hasLosslessSync = reader.readFlag()
        if asset.hasLosslessSync
        {
            discard reader.read(4)
            asset.losslessDelay  = reader.read(reader.read(5) + 1)
            asset.losslessOffset = reader.read(sizeBits)
        }
    }

    if reader.overrun or bitRateBytes + channelBytes + rateBytes + lowRateBytes + losslessBytes > end - start
    {
        fail InvalidFormatError{"DTS-HD asset is smaller than its parts"}
    }

    if end > bytes.count
    {
        return
    }

    let channelStart  = start + bitRateBytes
    let rateStart     = channelStart + channelBytes
    let lowRateStart  = rateStart + rateBytes
    let losslessStart = lowRateStart + lowRateBytes
    asset.bitRate      = bytes[start until channelStart]
    asset.moreChannels = bytes[channelStart until rateStart]
    asset.rate         = bytes[rateStart until lowRateStart]
    asset.lowRate      = bytes[lowRateStart until losslessStart]
    asset.lossless     = bytes[losslessStart until losslessStart + losslessBytes]
}

// Reads the speakers of an asset, and skips the coefficients that place them elsewhere.
private func readSpeakers(reader: *ExtensionReader)->u32
{
    // The mask names pairs by one bit. These are the speakers of each bit in the order of `Speaker`.
    const Speakers: [16] u32 = [
        0x1, 0x6, 0x18, 0x20, 0x40, 0xA000, 0x180, 0x4000,
        0x8_0000, 0x1800, 0x6_0000, 0x600, 0x1_0000, 0x30_0000, 0x40_0000, 0x180_0000]
    var result: u32
    var maskBits = 16_u32
    if reader.readFlag()
    {
        maskBits = (reader.read(2) + 1) << 2
        let mask = reader.read(maskBits)
        for speakers, index in Speakers where (mask >> index) & 1
        {
            result |= speakers
        }
    }

    var layouts: [8] u32
    let count = reader.read(3)
    for index in count
    {
        layouts[index] = maskSpeakers(reader.read(maskBits))
    }

    for index in count
    {
        let channels = reader.read(5) + 1
        for _ in layouts[index]
        {
            reader.skip(5 * Swag.countOnes(reader.read(channels)))
        }
    }

    return result
}

private func skipMixing(reader: *ExtensionReader, mixes: [..] const u32, channels: u32, hasStereo, hasSix: bool)
{
    discard reader.read(7)
    discard reader.read(reader.read(2) == 3 ? 8 : 3)
    let isPerChannel = reader.readFlag()
    for outputs in mixes
    {
        reader.skip(6 * (isPerChannel ? outputs : 1))
    }

    let inputs = channels + (hasSix ? 6 : 0) + (hasStereo ? 2 : 0)
    for outputs in mixes
    {
        for _ in inputs
        {
            reader.skip(6 * Swag.countOnes(reader.read(outputs)))
        }
    }
}
