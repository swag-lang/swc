//! Format: Lossy extensions of the DTS core: XBR, XXCh, and X96, in an extension substream or, for the last, in the core frame.
//! Supported: Finer samples of the core bands, channel sets of the same rate with their embedded downmix, and the bands above 24 kHz with scalar codes, prediction, joint bands and noise.
//! Not supported: Bands with vector codes, whose codebook the document does not print. They stay silent.
//! Role: This file adds what these parts say to the subbands of the core, and takes the added channels out of its sound. ETSI TS 102 114, clauses 6.2 to 6.5.
//
#global namespace Dts

using Core, Core.Errors

const RateExtension = 2_u32     // Type of the extension of a core frame that doubles its rate.
const RateSubbands  = 64_u32

private const BitRateSync      = 0x655E_315E_u32
private const ChannelSync      = 0x4700_4A03_u32
private const RateSync         = 0x1D95_F262_u32
private const MaxSets          = 4
private const MaxRateRevision  = 8_u32
private const FirstRateVersion = 8_u32     // Of the streams that always start at band 32.

// Channels that a set adds to the core.
private struct AddedSet
{
    speakers:   u32
    first:      u32     // Index of its first coded channel.
    channels:   u32
    isEmbedded: bool                          // Its channels are mixed into the ones before.
    scale:      u32                           // Mix code of the level that all channels before the set have.
    targets:    [MaxCodedChannels] u32        // Speakers that each channel is mixed into.
    codes:      [MaxCodedChannels, 32] u8     // Mix codes, by speaker.
}

// The channel sets of an XXCh extension.
struct AddedChannels
{
    sets:         [MaxSets] AddedSet
    count:        u32
    coreSpeakers: u32     // Speakers of the core, which can place its surround pair at the sides.
}

// Header of the sets of an XXCh extension.
private struct AddedHeader
{
    byteSize:     u64
    hasChecksums: bool
    maskBits:     u32
    setCount:     u32
    setBytes:     [MaxSets] u64
    coreSpeakers: u32
}

private func readAddedHeader(bytes: [..] const u8)->AddedHeader fail
{
    var reader = ExtensionReader{data: bytes}
    if reader.read(32) != ChannelSync
    {
        fail InvalidFormatError{"DTS channel extension has no sync word"}
    }

    var result: AddedHeader
    result.byteSize     = reader.read(6) + 1
    result.hasChecksums = reader.readFlag()
    result.maskBits     = reader.read(5) + 1
    result.setCount     = reader.read(2) + 1
    var total = result.byteSize
    for index in result.setCount
    {
        result.setBytes[index] = reader.read(14) + 1
        total += result.setBytes[index]
    }

    result.coreSpeakers = reader.read(result.maskBits)
    if reader.overrun or
       total > bytes.count or
       reader.bit > result.byteSize * 8 or
       result.maskBits < 6 or
       not isIntact(bytes[4 until result.byteSize])
    {
        fail InvalidFormatError{"DTS channel extension header is damaged"}
    }

    return result
}

// Returns the speakers of the core and of the channels that an XXCh extension adds to it, or zero for
// more than a sound can have.
func addedSpeakers(bytes: [..] const u8, core: u32)->u32
{
    let header = catch readAddedHeader(bytes) orelse {}
    var result = placeCore(core, header.coreSpeakers)
    var start  = header.byteSize
    for index in header.setCount
    {
        var reader   = ExtensionReader{data: bytes, bit: start * 8 + 7}
        let channels = reader.read(3) + 1
        let speakers = reader.read(header.maskBits - 6) << 6
        if (result & speakers) != 0 or Swag.countOnes(speakers) != channels
        {
            return 0
        }

        result |= speakers
        start  += header.setBytes[index]
    }

    return Swag.countOnes(result) <= MaxSpeakers and waveMask(result) ? result : 0
}

// Moves the surround pair in the speakers of a core to the sides when `stated` has it there.
func placeCore(speakers, stated: u32)->u32
{
    const Surround = SpeakerSurroundLeft | SpeakerSurroundRight
    if (stated & SpeakerSidePair) == SpeakerSidePair and not (stated & Surround)
    {
        return (speakers & ~Surround) | ((speakers & Surround) << SideToSurround)
    }

    return speakers
}

// Returns the X96 extension inside a core frame, which ends with it, or nothing.
func embeddedRate(packet: [..] const u8, header: *const FrameHeader, isSwapped: bool)->[..] const u8
    where result from packet
{
    const HeaderBytes = 6_u64
    if header.extension != RateExtension
    {
        return []
    }

    var offset = 0_u64
    while offset + HeaderBytes <= packet.count
    {
        var reader = BitReader{data: packet.buffer + offset, byteSize: packet.count - offset, littleEndianWords: isSwapped}
        if reader.read(32) == RateSync and reader.read(12) + 1 == packet.count - offset
        {
            return packet[offset until]
        }

        offset += 4
    }

    return []
}

// Reports whether an extension that doubles the rate has a revision that this decoder reads.
func isKnownRate(bytes: [..] const u8, isEmbedded, isSwapped: bool)->bool
{
    if bytes.count < 6
    {
        return false
    }

    var reader = BitReader{data: bytes.buffer, byteSize: bytes.count, littleEndianWords: isSwapped}
    let isRate = reader.read(32) == RateSync
    discard reader.read(isEmbedded ? 12 : 6)
    let revision = reader.read(4)
    return isRate and revision != 0 and revision <= MaxRateRevision
}

// What the parts beside a core frame add to it.
struct Refinement
{
    history: [MaxCodedChannels, RateSubbands, 4] f64     // Last samples of the predicted bands.
    bands:   Array!{f64}     // Bands of the doubled rate, channel by channel.
    noise:   u32
}

impl Refinement
{
    mtd reset()
    {
        Memory.clear(ref .history, #sizeof(.history))
        .bands.clear()
        .noise = 0
    }
}

// Returns a reader of the core syntax for one set of an extension.
private func setReader(bytes: [..] const u8, start, end: u64)->BitReader
    =>
{data: bytes.buffer, byteSize: Math.min(end, bytes.count), bytePosition: start}

impl Codec
{
    // Decodes the channels of an XXCh extension after the ones of the core.
    mtd decodeAddedChannels(bytes: [..] const u8, header: *const FrameHeader, first: u32)->AddedChannels fail
        where ends .subbands
    {
        let sets = try readAddedHeader(bytes)
        var result: AddedChannels
        result.coreSpeakers = sets.coreSpeakers
        var start = sets.byteSize
        var base  = first
        for index in sets.setCount
        {
            let end    = start + sets.setBytes[index]
            var reader = ExtensionReader{data: bytes[until end], bit: start * 8}
            let body   = start + reader.read(7) + 1
            var set    = AddedSet{first: base}
            set.channels = reader.read(3) + 1
            set.speakers = reader.read(sets.maskBits - 6) << 6
            if body > end or
               base + set.channels > MaxCodedChannels or
               Swag.countOnes(set.speakers) != set.channels or
               (sets.hasChecksums and not isIntact(bytes[start until body]))
            {
                fail InvalidFormatError{"DTS channel set header is damaged"}
            }

            if reader.readFlag()
            {
                set.isEmbedded = reader.readFlag()
                set.scale      = reader.read(6)
                for channel in set.channels
                {
                    set.targets[channel] = reader.read(sets.maskBits)
                }

                for channel in set.channels
                {
                    for speaker in sets.maskBits where (set.targets[channel] >> speaker) & 1
                    {
                        set.codes[channel, speaker] = cast(u8, reader.read(7))
                    }
                }
            }

            if reader.overrun
            {
                fail InvalidFormatError{"DTS channel set header is truncated"}
            }

            // The rest of the header, and the subframes, have the syntax of the core.
            let position = reader.bit >> 3
            var core     = setReader(bytes, position, end)
            core.skip(cast(u32, reader.bit & 7))
            .subbands.resize(cast(u64, base + set.channels) * header.frames)
            Memory.clear(.subbands.storage() + cast(u64, base) * header.frames, cast(u64, set.channels) * header.frames * #sizeof(f64))
            try .decodeChannels(ref core, header, base, base + set.channels, body)
            result.sets[index] = set
            result.count       += 1
            base               += set.channels
            start              = end
        }

        return result
    }

    // Adds the finer parts of an XBR extension to the bands of `channels` channels.
    mtd refineBands(bytes: [..] const u8, header: *const FrameHeader, channels: u32) fail
    {
        var top = ExtensionReader{data: bytes}
        if top.read(32) != BitRateSync
        {
            fail InvalidFormatError{"DTS bit-rate extension has no sync word"}
        }

        let headerBytes = cast(u64, top.read(6)) + 1
        let setCount    = top.read(2) + 1
        var setBytes: [MaxSets] u64
        for index in setCount
        {
            setBytes[index] = top.read(14) + 1
        }

        let hasTransitions = top.readFlag()
        var setChannels: [MaxSets] u32
        var active:      [MaxSets, 8] u32
        for index in setCount
        {
            setChannels[index] = top.read(3) + 1
            let width = top.read(2) + 5
            for channel in setChannels[index]
            {
                active[index, channel] = top.read(width) + 1
                if active[index, channel] > MaxSubbands
                {
                    fail InvalidFormatError{"DTS bit-rate extension has more bands than the core"}
                }
            }
        }

        if top.overrun or
           headerBytes > bytes.count or
           top.bit > headerBytes * 8 or
           not isIntact(bytes[4 until headerBytes])
        {
            fail InvalidFormatError{"DTS bit-rate extension header is damaged"}
        }

        let blocks = header.frames / 32
        var start  = headerBytes
        var base   = 0_u32
        for index in setCount
        {
            let end = start + setBytes[index]
            if end > bytes.count or base + setChannels[index] > channels
            {
                fail InvalidFormatError{"DTS bit-rate extension differs from its core"}
            }

            var reader   = setReader(bytes, start, end)
            var position = 0_u32
            for subframe in .subframeCount
            {
                let count = .subsubframeCounts[subframe]
                var widths:     [8] u32
                var allocation: [8, MaxSubbands] u32
                var scales:     [8, MaxSubbands, 2] f64
                for channel in setChannels[index]
                {
                    widths[channel] = reader.read(2) + 2
                }

                for channel in setChannels[index]
                {
                    for band in active[index, channel]
                    {
                        allocation[channel, band] = reader.read(widths[channel])
                        if allocation[channel, band] >= StepSizeLossless.count
                        {
                            fail InvalidFormatError{"DTS bit allocation exceeds the core limit"}
                        }
                    }
                }

                for channel in setChannels[index]
                {
                    widths[channel] = reader.read(3)
                }

                for channel in setChannels[index]
                {
                    let isFine = .scaleSelectors[base + channel] == 6
                    for band in active[index, channel] where allocation[channel, band]
                    {
                        let hasSecond = hasTransitions and .transitions[base + channel, subframe, band] != 0
                        for part in hasSecond ? 2 : 1
                        {
                            let code = reader.read(widths[channel])
                            scales[channel, band, part] = ScaleFactors[Math.min(isFine ? code : 2 * code, ScaleFactors.count - 1)]
                        }
                    }
                }

                for subsubframe in count
                {
                    for channel in setChannels[index]
                    {
                        for band in active[index, channel] where allocation[channel, band]
                        {
                            const RawCodes = 7_u32
                            let bits   = allocation[channel, band]
                            let audio  = try reader.readBand(bits, RawCodes)
                            let change = hasTransitions ? .transitions[base + channel, subframe, band] : 0
                            let scale  = scales[channel, band, change and subsubframe >= change ? 1 : 0]
                            let factor = quantFactor(StepSizeLossless[bits] * scale)
                            var output = .subbands.storage() + cast(u64, base + channel) * header.frames + band * blocks + position + subsubframe * SamplesPerSubband
                            for sample in SamplesPerSubband
                            {
                                output[sample] += Math.clamp(Math.floor(cast(f64, audio[sample]) * factor + 0.5), SubbandMinimum, SubbandMaximum)
                            }
                        }
                    }

                    try reader.checkSync(subsubframe == count - 1 or header.syncSubsubframes)
                }

                position += count * SamplesPerSubband
            }

            base  += setChannels[index]
            start = end
        }
    }

    // Decodes an X96 extension: 64 bands of each channel, with the ones of the core added to the lower half.
    mtd decodeDoubledRate(bytes: [..] const u8, header: *const FrameHeader, channels: u32, isEmbedded, isSwapped: bool) fail
        where ends .refinement.bands
    {
        var top   = BitReader{data: bytes.buffer, byteSize: bytes.count, littleEndianWords: isSwapped}
        var sets  = 1_u32
        var start = 6_u64
        var setBytes: [MaxSets] u64
        var counts:   [MaxSets] u32
        discard top.read(32)
        let size     = top.read(isEmbedded ? 12 : 6) + 1
        let revision = top.read(4)
        var hasChecksums: bool
        if isEmbedded
        {
            setBytes[0] = bytes.count - Math.min(start, bytes.count)
            counts[0]   = header.primaryChannels
        }
        else
        {
            start        = size
            hasChecksums = top.read(1) != 0
            sets         = top.read(2) + 1
            for index in sets
            {
                setBytes[index] = top.read(12) + 1
            }

            for index in sets
            {
                counts[index] = top.read(3) + 1
            }

            if top.overrun or start < 8 or start > bytes.count or not isIntact(bytes[4 until start])
            {
                fail InvalidFormatError{"DTS rate extension header is damaged"}
            }
        }

        let blocks = header.frames / 32
        let stride = cast(u64, RateSubbands) * blocks
        .refinement.bands.resize(stride * channels)
        Memory.clear(.refinement.bands.storage(), .refinement.bands.count * #sizeof(f64))
        var ends: [MaxCodedChannels] u32
        var base: u32
        for index in sets
        {
            let end = start + setBytes[index]
            if end > bytes.count or base + counts[index] > channels
            {
                fail InvalidFormatError{"DTS rate extension differs from its core"}
            }

            var reader = top
            var body: u64
            if not isEmbedded
            {
                reader = setReader(bytes, start, end)
                body   = start + reader.read(7) + 1
                if body > end or (hasChecksums and not isIntact(bytes[start until body]))
                {
                    fail InvalidFormatError{"DTS rate extension channel set is damaged"}
                }
            }

            try .decodeRateSet(ref reader, header, base, counts[index], revision, ref ends, body)
            base  += counts[index]
            start = end
        }

        for channel in channels
        {
            let core   = .subbands.storage() + cast(u64, channel) * header.frames
            var output = .refinement.bands.storage() + stride * channel
            for sample in cast(u64, MaxSubbands) * blocks
            {
                output[sample] += core[sample]
            }
        }
    }

    private mtd decodeRateSet(reader: *BitReader, header: *const FrameHeader, base, count, revision: u32, ends: *[MaxCodedChannels] u32, body: u64) fail
    {
        let blocks   = header.frames / 32
        let stride   = cast(u64, RateSubbands) * blocks
        let bands    = .refinement.bands.storage()
        let isFine   = reader.read(1) != 0
        let first    = revision < FirstRateVersion ? reader.read(5) : MaxSubbands
        let channels = base + count
        var joint, scaleSelector, allocationSelector: [MaxCodedChannels] u32
        var selectors: [MaxCodedChannels, 10] u32
        for channel in base until channels
        {
            (deref ends)[channel] = reader.read(6) + 1
        }

        for channel in base until channels
        {
            joint[channel] = try jointSource(reader.read(3), base, channel)
        }

        for channel in base until channels
        {
            scaleSelector[channel] = reader.read(3)
        }

        for channel in base until channels
        {
            allocationSelector[channel] = reader.read(3)
        }

        for book in isFine ? 10 : 6
        {
            for channel in base until channels
            {
                selectors[channel, book] = reader.read(QuantSelectBits[book])
            }
        }

        if body
        {
            reader.seek(body)
        }
        else if header.crc
        {
            reader.skip(16)
        }

        for channel in base until channels
        {
            if first > 27 and first != MaxSubbands or scaleSelector[channel] > 5
            {
                fail InvalidFormatError{"DTS rate extension states a reserved codebook"}
            }
        }

        var position: u32
        for subframe in .subframeCount
        {
            let parts   = .subsubframeCounts[subframe]
            let samples = parts * SamplesPerSubband
            var predictors: [MaxCodedChannels, RateSubbands] u32     // One more than the vector, or zero.
            var allocation: [MaxCodedChannels, RateSubbands] u32
            var scales:     [MaxCodedChannels, RateSubbands] f64
            var gains:      [MaxCodedChannels, RateSubbands] f64
            for channel in base until channels
            {
                for band in first until Math.max(first, cast(s32, (deref ends)[channel]))
                {
                    predictors[channel, band] = reader.read(1)
                }
            }

            for channel in base until channels
            {
                for band in first until Math.max(first, cast(s32, (deref ends)[channel])) where predictors[channel, band]
                {
                    predictors[channel, band] = reader.read(12) + 1
                }
            }

            for channel in base until channels
            {
                const FewLevels  = 5     // Books of 17 levels, and of 33.
                const ManyLevels = 7
                let selector = allocationSelector[channel]
                let book     = isFine ? ManyLevels : FewLevels
                let limit    = isFine ? 15_s32 : 7
                var value: s32
                for band in first until Math.max(first, cast(s32, (deref ends)[channel]))
                {
                    if selector < 7
                    {
                        value += (try reader.readHuffman(QuantBookRoots[book, selector])) - QuantBookBias[book]
                    }
                    else
                    {
                        value = cast(s32, reader.read(isFine ? 4 : 3))
                    }

                    if value < 0 or value > limit
                    {
                        fail InvalidFormatError{"DTS bit allocation exceeds the limit of the rate extension"}
                    }

                    allocation[channel, band] = cast(u32, value)
                }
            }

            for channel in base until channels
            {
                var index: s32
                for band in first until Math.max(first, cast(s32, (deref ends)[channel]))
                {
                    scales[channel, band] = try reader.readScale(scaleSelector[channel], ref index)
                }
            }

            var books: [MaxCodedChannels] u32
            for channel in base until channels where joint[channel]
            {
                books[channel] = reader.read(3)
                if books[channel] == 7
                {
                    fail InvalidFormatError{"DTS packet states a reserved joint-intensity codebook"}
                }
            }

            for channel in base until channels where joint[channel]
            {
                for band in (deref ends)[channel] until Math.max((deref ends)[channel], (deref ends)[joint[channel] - 1])
                {
                    gains[channel, band] = try reader.readJointGain(books[channel])
                }
            }

            if header.crc
            {
                reader.skip(16)
            }

            for channel in base until channels
            {
                for band in first until Math.max(first, cast(s32, (deref ends)[channel]))
                {
                    var output = bands + stride * channel + band * blocks + position
                    if not allocation[channel, band]
                    {
                        for sample in samples
                        {
                            const Multiplier = 1_664_525_u32
                            const Increment  = 1_013_904_223_u32
                            const Range      = 4_294_967_296.0_f64
                            .refinement.noise = cast #wrap(u32, cast(u64, .refinement.noise) * Multiplier + Increment)
                            output[sample]    = Math.round((cast(f64, .refinement.noise) / Range - 0.5) * scales[channel, band])
                        }
                    }
                    else if allocation[channel, band] == 1
                    {
                        // One address of a vector codes two subsubframes.
                        reader.skip(10 * ((parts + 1) / 2))
                    }
                }
            }

            for part in parts
            {
                for channel in base until channels
                {
                    for band in first until Math.max(first, cast(s32, (deref ends)[channel])) where allocation[channel, band] > 1
                    {
                        let bits   = allocation[channel, band] - 1
                        let audio  = try reader.readBand(bits, bits <= 10 ? selectors[channel, bits - 1] : 0)
                        let step   = header.bitRateIndex == 31 ? StepSizeLossless[bits] : StepSizeLossy[bits]
                        let factor = quantFactor(step * scales[channel, band])
                        var output = bands + stride * channel + band * blocks + position + part * SamplesPerSubband
                        for sample in SamplesPerSubband
                        {
                            output[sample] = Math.clamp(Math.floor(cast(f64, audio[sample]) * factor + 0.5), SubbandMinimum, SubbandMaximum)
                        }
                    }
                }

                try reader.checkSync(part == parts - 1 or header.syncSubsubframes)
            }

            for channel in base until channels
            {
                for band in first until Math.max(first, cast(s32, (deref ends)[channel])) where predictors[channel, band]
                {
                    let row = bands + stride * channel + band * blocks
                    var recent: [4] f64
                    for index in 4
                    {
                        if position
                        {
                            recent[index] = row[position - 1 - index]
                        }
                        else if header.predictorHistory
                        {
                            recent[index] = .refinement.history[channel, band, 3 - index]
                        }
                    }

                    predictBand(row + position, samples, predictors[channel, band] - 1, recent)
                }

                for band in (deref ends)[channel] until joint[channel] ? Math.max((deref ends)[channel], (deref ends)[joint[channel] - 1]) : (deref ends)[channel]
                {
                    let source = bands + stride * (joint[channel] - 1) + band * blocks + position
                    scaleBand(bands + stride * channel + band * blocks + position, source, gains[channel, band], samples)
                }
            }

            position += samples
        }

        if position != blocks or reader.overrun
        {
            fail InvalidFormatError{"DTS rate extension does not fill the frame"}
        }

        for channel in base until channels
        {
            for band in RateSubbands
            {
                Memory.copy(ref .refinement.history[channel, band, 0], bands + stride * channel + band * blocks + blocks - 4, 4 * #sizeof(f64))
            }
        }
    }
}

// Takes the channels of `added` out of the ones before them, and gives those their own level again.
// `samples` has `count` samples of each channel, and `speakers` names the channels.
func separateChannels(added: *const AddedChannels, samples: [*] s32, count: u32, speakers: [..] const u32)
{
    var own = added.count
    while own
    {
        own -= 1
        let set = ref added.sets[own]
        if not set.isEmbedded
        {
            continue
        }

        let level = cast(f64, inverseScale(shortMixCode(set.scale | 0x40))) / 65_536.0
        for speaker, target in speakers
        {
            // The channels of this set and of the ones after it are not in the mix.
            var isBefore = speaker != 0
            for later in own until added.count
            {
                isBefore = isBefore and not (added.sets[later].speakers & speaker)
            }

            if not isBefore
            {
                continue
            }

            var output = samples + cast(u64, target) * count
            var rows:  [MaxCodedChannels] u32
            var gains: [MaxCodedChannels] f64
            var total: u32
            for channel in set.channels where set.targets[channel] & speaker
            {
                let code = set.codes[channel, cast(u64, Swag.trailingZeros(speaker))]
                gains[total] = cast(f64, downmixScale(shortMixCode(code))) / 32_768.0
                rows[total]  = set.first + channel
                total        += 1
            }

            for index in count
            {
                var value = cast(f64, output[index])
                for row in total
                {
                    value -= cast(f64, samples[cast(u64, rows[row]) * count + index]) * gains[row]
                }

                output[index] = cast(s32, Math.round(Math.clamp(value * level, SubbandMinimum, SubbandMaximum)))
            }
        }
    }
}

// Widens a mix code of seven bits, which has every fourth entry of the table.
private func shortMixCode(code: u32)->u32
{
    let entry = code & 0x3F
    return entry ? ((code & 0x40) << 2) | ((entry - 1) * 4 + 1) : 0
}
