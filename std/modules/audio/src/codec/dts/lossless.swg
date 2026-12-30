//! Format: Lossless extension of DTS-HD Master Audio, called XLL.
//! Supported: Frames of up to sixteen channel sets, linear and Rice codes with isolated samples, fixed and adaptive prediction, pairwise decorrelation, separate low bits, and embedded downmixes, checked against their checksums.
//! Not supported: The bands over 48 kHz of sound sampled above 96 kHz, whose filter ETSI TS 102 114 does not print, and channel sets of another rate than the first one.
//! Role: This file decodes the sample values of a lossless frame. The core and the speakers are joined in `extended.swg`.
//
#global #[Swag.StrictSafety]
#global namespace Dts

using Core, Core.Errors

private const LosslessSync      = 0x41A2_9547_u32
private const MaxSetChannels    = 16
private const MaxPredictorOrder = 15
private const MaxFrameSamples   = 65_536_u32     // Of one channel in one frame.
private const MaxBaseRate       = 96_000_u32

// Channels that are coded together.
struct ChannelSet
{
    first:          u32     // Number of the channels in the sets before.
    channels:       u32
    originalMask:   u32     // Channels that are coded whole, and not as the difference to the core.
    bits:           u32     // Width of a sample.
    storageBits:    u32
    sampleRate:     u32     // Of the first band alone, which is the only one decoded.
    speakers:       u32     // DTS speaker mask, or zero when the stream places its channels in another way.
    isPrimary:      bool
    isHierarchical: bool
    isEmbedded:     bool     // Its channels are mixed into the ones of the sets before.
    isActive:       bool     // It has the rate of the first set, and no other set replaces it.
    downmix:        u32      // Place of the first mix code. Each row has a scale code, then one code a channel.
    downmixRows:    u32
    bands:          u32

    segmentSamples: u32
    widthBits:      u32
    order:          [MaxSetChannels] u32
    pairScales:     [MaxSetChannels / 2] s32
    adaptiveOrder:  [MaxSetChannels] u32
    fixedOrder:     [MaxSetChannels] u32
    reflections:    [MaxSetChannels, MaxPredictorOrder] s32
    lowBytes:       u32     // Size of the low bits in every segment.
    lowBits:        [MaxSetChannels] u32
    droppedBits:    [MaxSetChannels] u32

    // Codes of the current segment, which the next one can keep.
    isShared:      bool
    isRice:        [MaxSetChannels] bool
    isolatedWidth: [MaxSetChannels] u32
    leadWidth:     [MaxSetChannels] u32
    width:         [MaxSetChannels] u32
}

// Settings that every channel set of a frame shares.
private struct FrameShape
{
    byteSize:     u32
    segments:     u32
    samples:      u32     // Of one segment in the first set.
    sizeBits:     u32
    checksums:    u32     // 0 none, 1 before the low bits, 2 also after them, 3 the same in every band.
    hasLowBits:   bool
    maskBits:     u32
    fixedLowBits: u32
}

// Decodes lossless frames. Every one stands alone.
struct LosslessFrame
{
    byteSize:     u32
    sets:         Array!{ChannelSet}
    channels:     u32     // Of all sets.
    samples:      u32     // Of one channel.
    downmixCodes: Array!{u16}
    values:       Array!{s32}     // One channel after the other, in the order of the sets.
    lowValues:    Array!{s32}
}

impl LosslessFrame
{
    mtd channelSamples(channel: u32)->[..] s32 => .values.toSlice()[cast(u64, channel) * .samples until cast(u64, channel + 1) * .samples]

    // Reads the headers of the frame at the start of `bytes`. Returns the offset of its band data.
    mtd readHeaders(bytes: [..] const u8, isSpeakerFeed: bool, shape: *FrameShape)->u64 fail
        where ends .downmixCodes
        where ends .sets
    {
        .sets.clear()
        .downmixCodes.clear()
        .channels = 0
        if bytes.count < 16 or Math.readBigEndian!{u32}(bytes, 0) != LosslessSync
        {
            fail InvalidFormatError{"DTS lossless frame has no sync word"}
        }

        var reader = ExtensionReader{data: bytes, bit: 32}
        if reader.read(4)
        {
            fail UnsupportedFormatError{"DTS lossless frame has an unknown version"}
        }

        let headerBytes = cast(u64, reader.read(8)) + 1
        if headerBytes > bytes.count or headerBytes < 8 or not isIntact(bytes[4 until headerBytes])
        {
            fail InvalidFormatError{"DTS lossless frame header is damaged"}
        }

        with shape
        {
            let frameBits = reader.read(5) + 1
            shape.byteSize = reader.read(frameBits) + 1
            let sets = reader.read(4) + 1
            .segments   = 1_u32 << reader.read(4)
            shape.samples    = 1_u32 << reader.read(4)
            .sizeBits   = reader.read(5) + 1
            .checksums  = reader.read(2)
            .hasLowBits = reader.readFlag()
            .maskBits   = reader.read(5) + 1
            if .hasLowBits
            {
                .fixedLowBits = reader.read(4)
            }

            if shape.byteSize < headerBytes
            {
                fail InvalidFormatError{"DTS lossless frame is smaller than its header"}
            }

            if .segments * shape.samples > MaxFrameSamples
            {
                fail InvalidFormatError{"DTS lossless frame has too many samples"}
            }

            me.byteSize = shape.byteSize
            me.samples  = .segments * shape.samples
            var offset = headerBytes
            for index in sets
            {
                offset += try me.readSet(bytes[offset until Math.max(offset, Math.min(shape.byteSize, bytes.count))], index, sets, isSpeakerFeed, shape)
            }

            return offset
        }
    }

    // Reads the header of one channel set. Returns its size.
    private mtd readSet(bytes: [..] const u8, index, setCount: u32, isSpeakerFeed: bool, shape: *FrameShape)->u64 fail
    {
        var reader = ExtensionReader{data: bytes}
        let size   = cast(u64, reader.read(10)) + 1
        if size > bytes.count or size < 6 or not isIntact(bytes[until size])
        {
            fail InvalidFormatError{"DTS lossless channel set header is damaged"}
        }

        reader.data = bytes[until size]
        var set: ChannelSet
        set.first        = .channels
        set.channels     = reader.read(4) + 1
        set.originalMask = reader.read(set.channels)
        set.bits         = reader.read(5) + 1
        set.storageBits  = reader.read(5) + 1
        set.sampleRate   = ExtensionSampleRates[reader.read(4)]
        let interpolation = reader.read(2)
        let replacement   = reader.read(2)
        set.isActive = not replacement or reader.readFlag()
        if set.bits > 24 or set.storageBits > 24 or set.bits > set.storageBits
        {
            fail UnsupportedFormatError{"DTS lossless samples have more than 24 bits"}
        }

        if interpolation
        {
            fail UnsupportedFormatError{"DTS lossless channel set needs interpolation"}
        }

        if isSpeakerFeed
        {
            .readPlacement(ref reader, ref set, shape.maskBits)
        }
        else
        {
            set.isPrimary      = true
            set.isHierarchical = true
            skipMapping(ref reader, set.channels, shape.maskBits)
        }

        set.bands = 1
        if set.sampleRate > MaxBaseRate
        {
            set.bands      = reader.readFlag() ? 4 : 2
            set.sampleRate /= set.bands
        }

        let samples = cast(u64, shape.samples) * set.sampleRate
        let base    = index ? .sets[0].sampleRate : set.sampleRate
        if samples % base
        {
            fail InvalidFormatError{"DTS lossless channel sets have unrelated rates"}
        }

        set.segmentSamples = cast(u32, samples / base)
        set.widthBits      = set.storageBits > 16 ? 5 : set.storageBits > 8 ? 4 : 3
        if set.widthBits < 5 and (setCount > 1 or set.bands > 1)
        {
            set.widthBits += 1
        }

        set.isActive = set.isActive and set.sampleRate == base
        try readBand(ref reader, ref set, shape)
        if reader.overrun
        {
            fail InvalidFormatError{"DTS lossless channel set header is truncated"}
        }

        .channels += set.channels
        .sets.add(set)

        return size
    }

    // Reads where the channels are heard, and how they are mixed into the sets before.
    private mtd readPlacement(reader: *ExtensionReader, set: *ChannelSet, maskBits: u32)
    {
        const PrimaryRows: [8] u32 = [1, 2, 2, 3, 3, 4, 4, 0]
        set.isPrimary = reader.readFlag()
        let hasDownmix = reader.readFlag()
        set.isEmbedded = hasDownmix and reader.readFlag()
        let kind = hasDownmix and set.isPrimary ? reader.read(3) : 0
        set.isHierarchical = reader.readFlag()
        if hasDownmix
        {
            var rows, columns: u32
            columns = set.channels
            if set.isPrimary
            {
                rows = PrimaryRows[kind]
                set.isEmbedded = false
                reader.skip(9_u64 * rows * columns)
            }
            else
            {
                for previous in .sets where previous.isPrimary or previous.isHierarchical
                {
                    rows += previous.channels
                }

                set.downmix     = cast(u32, .downmixCodes.count)
                set.downmixRows = rows
                for _ in rows * (columns + 1)
                {
                    if reader.overrun
                    {
                        break
                    }

                    .downmixCodes.add(cast(u16, reader.read(9)))
                }
            }
        }

        if reader.readFlag()
        {
            set.speakers = reader.read(maskBits)
        }
        else
        {
            reader.skip(25_u64 * set.channels)
        }
    }

    // Reads the channel sets and the duration of the frame at the start of `bytes`, which can end early.
    mtd readShape(bytes: [..] const u8, isSpeakerFeed: bool) fail
        where ends .downmixCodes
        where ends .sets
    {
        var shape: FrameShape
        discard try .readHeaders(bytes, isSpeakerFeed, ref shape)
    }

    // Returns the row that a channel of set `index` has in the downmix of a later set.
    private mtd const downmixRow(index: u64, channel: u32)->u32
    {
        var row: u32
        for before in index where .sets[before].isPrimary or .sets[before].isHierarchical
        {
            row += .sets[before].channels
        }

        return row + channel
    }

    private mtd const downmixCode(set: *const ChannelSet, row, column: u32)->u32
        => .downmixCodes[set.downmix + row * (set.channels + 1) + column]

    // Returns whether the downmix of a later set reaches the channel at `row` of set `index`.
    private mtd const reaches(later: *const ChannelSet, index: u64, row: u32)->bool
        => later.isEmbedded and
           row < later.downmixRows and
           (.sets[index].isPrimary or .sets[index].isHierarchical)

    // Adds the core to a channel that is coded as the difference to it. The core has the level of
    // the downmix, and the lossless channel the one before it.
    mtd addCore(index: u64, channel: u32, core: [..] const s32, isChosen: [16] bool)
    {
        let set   = ref .sets[index]
        let row   = .downmixRow(index, channel)
        var scale = DownmixUnit
        for ref later, other in .sets where other > index and isChosen[other] and .reaches(later, index, row)
        {
            scale = (scale * inverseScale(.downmixCode(later, row, 0)) + 32_768) >> 16
        }

        let shift   = 24 - set.bits
        let half    = shift ? 1_s64 << (shift - 1) : 0
        var samples = .channelSamples(set.first + channel)
        for position in .samples
        {
            var value = cast(s64, core[position])
            if scale != DownmixUnit
            {
                value = (value * scale + 32_768) >> 16
            }

            samples[position] = cast #wrap(s32, samples[position] + ((value + half) >> shift))
        }
    }

    // Takes the channels of each set out of the ones of the sets before, clause 8.6.2.
    mtd undoDownmix(isChosen: [16] bool)
    {
        for ref set, index in .sets where isChosen[index] and set.isEmbedded
        {
            for before in index where isChosen[before]
            {
                let base = ref .sets[before]
                for channel in base.channels
                {
                    let row = .downmixRow(before, channel)
                    if .reaches(set, before, row)
                    {
                        .undoRow(index, base, channel, row, isChosen)
                    }
                }
            }
        }

        // A set that is left out stays in the channels, at the level that its downmix gives them.
        for ref set, index in .sets where not isChosen[index] and set.isEmbedded
        {
            for before in index where isChosen[before]
            {
                let base = ref .sets[before]
                for channel in base.channels
                {
                    let row = .downmixRow(before, channel)
                    if .reaches(set, before, row)
                    {
                        let scale   = downmixScale(.downmixCode(set, row, 0))
                        var samples = .channelSamples(base.first + channel)
                        for position in .samples
                        {
                            samples[position] = cast #wrap(s32, (samples[position] * scale + 16_384) >> 15)
                        }
                    }
                }
            }
        }
    }

    // Takes one set out of one channel. A coefficient is relative to the scale of the channel, and
    // every later downmix changed both.
    private mtd undoRow(index: u64, base: *const ChannelSet, channel, row: u32, isChosen: [16] bool)
    {
        let set    = ref .sets[index]
        let output = .channelSamples(base.first + channel)
        for column in set.channels
        {
            var scale = downmixScale(.downmixCode(set, row, column + 1))

            // Encoders leave the sign out of this scale, and mean a positive one.
            scale = (scale * Math.abs(inverseScale(.downmixCode(set, row, 0))) + 32_768) >> 16
            let ownRow = .downmixRow(index, column)
            for ref later, other in .sets where other > index and isChosen[other] and .reaches(later, index, ownRow)
            {
                scale = (scale * inverseScale(.downmixCode(later, row, 0)) + 32_768) >> 16
                scale = (scale * downmixScale(.downmixCode(later, ownRow, 0)) + 16_384) >> 15
            }

            if not scale
            {
                continue
            }

            let input = .channelSamples(set.first + column)
            for position in .samples
            {
                let value = set.bits == base.bits ? input[position] : (input[position] << (24 - set.bits)) >> (24 - base.bits)
                output[position] = cast #wrap(s32, output[position] - ((value * scale + 16_384) >> 15))
            }
        }
    }

    // Decodes the frame at the start of `bytes`.
    mtd decode(bytes: [..] const u8, isSpeakerFeed: bool) fail
        where ends .downmixCodes
        where ends .lowValues
        where ends .sets
        where ends .values
    {
        var shape: FrameShape
        let offset = try .readHeaders(bytes, isSpeakerFeed, ref shape)
        if shape.byteSize > bytes.count or offset > shape.byteSize
        {
            fail InvalidFormatError{"DTS lossless frame is truncated"}
        }

        var reader = ExtensionReader{data: bytes[until shape.byteSize], bit: offset * 8}

        // The sizes of the first band come before the ones of the bands that are not decoded.
        var bands, entries: u32
        for set in .sets
        {
            entries += set.bands
            bands   = Math.max(bands, set.bands)
        }

        let sizes = reader
        reader.skip(cast(u64, entries) * shape.segments * shape.sizeBits)
        reader.alignByte()
        reader.skip(16)
        var position = reader.bit >> 3
        if reader.overrun or not isIntact(reader.data[offset until position])
        {
            fail InvalidFormatError{"DTS lossless size table is damaged"}
        }

        .values.resize(cast(u64, .channels) * .samples)
        .lowValues.resize(.values.count)
        Slice.clear(.lowValues.toSlice())
        reader = sizes
        for segment in shape.segments
        {
            for ref set in .sets
            {
                let size = cast(u64, reader.read(shape.sizeBits)) + 1
                if size > reader.data.count - position
                {
                    fail InvalidFormatError{"DTS lossless segment is truncated"}
                }

                if set.isActive
                {
                    try .readSegment(reader.data[position until position + size], set, segment, shape)
                }

                position += size
            }
        }

        for ref set in .sets where set.isActive
        {
            .rebuild(set, shape.fixedLowBits)
        }
    }

    private mtd readSegment(bytes: [..] const u8, set: *ChannelSet, segment: u32, shape: *const FrameShape) fail
    {
        const ChecksumBytes = 2_u64
        let lowBytes = set.lowBytes ? set.lowBytes + (shape.checksums >= 2 ? ChecksumBytes : 0) : 0
        if lowBytes >= bytes.count
        {
            fail InvalidFormatError{"DTS lossless segment is smaller than its low bits"}
        }

        let lowStart = bytes.count - lowBytes
        if (shape.checksums and not isIntact(bytes[until lowStart])) or
           (lowBytes and shape.checksums >= 2 and not isIntact(bytes[lowStart until]))
        {
            fail InvalidFormatError{"DTS lossless segment is damaged"}
        }

        var reader = ExtensionReader{data: bytes[until lowStart]}
        try readCodes(ref reader, set, segment == 0)
        let first = segment * set.segmentSamples
        for channel in set.channels
        {
            .readSamples(ref reader, set, channel, segment == 0, .channelSamples(set.first + channel)[first to])
        }

        if reader.overrun
        {
            fail InvalidFormatError{"DTS lossless segment ends inside its samples"}
        }

        if not lowBytes
        {
            return
        }

        reader = {data: bytes[lowStart until]}
        for channel in set.channels where set.lowBits[channel]
        {
            let start = cast(u64, set.first + channel) * .samples + first
            for index in set.segmentSamples
            {
                .lowValues[start + index] = cast(s32, reader.read(set.lowBits[channel]))
            }
        }

        if reader.overrun
        {
            fail InvalidFormatError{"DTS lossless segment ends inside its low bits"}
        }
    }

    private mtd readSamples(reader: *ExtensionReader, set: *const ChannelSet, channel: u32, isFirst: bool, output: [..] s32)
    {
        let code = set.isShared ? 0_u32 : channel
        var lead: u32
        if isFirst
        {
            // The first samples have no prediction yet, so they have a width of their own.
            if set.isShared
            {
                for index in set.channels
                {
                    lead = Math.max(lead, set.adaptiveOrder[index])
                }
            }
            else
            {
                lead = set.adaptiveOrder[channel]
            }

            lead = Math.min(lead, set.segmentSamples)
        }

        let rest  = output[lead to]
        let count = set.segmentSamples - lead
        if not set.isRice[code]
        {
            for index in lead
            {
                output[index] = reader.readSigned(set.leadWidth[code])
            }

            for index in count
            {
                rest[index] = reader.readSigned(set.width[code])
            }

            return
        }

        for index in lead
        {
            output[index] = reader.readRice(set.leadWidth[code])
        }

        let width = set.width[code]
        if not set.isolatedWidth[code]
        {
            for index in count
            {
                rest[index] = reader.readRice(width)
            }

            return
        }

        // The highest peaks are listed apart, so that no Rice code gets a long prefix.
        let placeBits = Math.bitWidth(set.segmentSamples) - 1
        Slice.clear(rest[until count])
        for _ in reader.read(placeBits)
        {
            let place = reader.read(placeBits)
            if place < count
            {
                rest[place] = 1
            }
        }

        for index in count
        {
            rest[index] = rest[index] ? reader.readSigned(set.isolatedWidth[code]) : reader.readRice(width)
        }
    }

    // Rebuilds the samples of a set from their prediction residuals.
    #[Swag.Safety(.Overflow, false)]
    private mtd rebuild(set: *const ChannelSet, fixedLowBits: u32)
    {
        let count = .samples
        for channel in set.channels
        {
            let samples = .channelSamples(set.first + channel)
            for _ in set.fixedOrder[channel]
            {
                for index in 1 until count
                {
                    samples[index] += samples[index - 1]
                }
            }

            predict(set, channel, samples, count)
        }

        for pair in set.channels / 2 where set.pairScales[pair]
        {
            let scale = cast(s64, set.pairScales[pair])
            let left  = .channelSamples(set.first + 2 * pair)
            var right = .channelSamples(set.first + 2 * pair + 1)
            for index in count
            {
                right[index] += cast #wrap(s32, (left[index] * scale + 4) >> 3)
            }
        }

        .reorder(set, count)
        for channel in set.channels
        {
            let dropped = set.droppedBits[channel]
            var shift   = set.lowBits[channel]
            if fixedLowBits
            {
                shift = fixedLowBits
            }
            else
            {
                // A shortened sample keeps one more low bit than the ones it states.
                shift = (dropped and shift ? shift - 1 : shift) + dropped
            }

            if not shift
            {
                continue
            }

            var samples = .channelSamples(set.first + channel)
            let lows    = .lowValues.toSlice()[cast(u64, set.first + channel) * .samples to]
            for index in count
            {
                samples[index] = (samples[index] << shift) + (lows[index] << dropped)
            }
        }
    }

    // Moves the channels of a set from their coding order to their own.
    private mtd reorder(set: *const ChannelSet, count: u32)
    {
        var isMoved: bool
        for channel in set.channels
        {
            isMoved = isMoved or set.order[channel] != channel
        }

        if not isMoved
        {
            return
        }

        var coded: Array!{s32}
        let first = cast(u64, set.first) * .samples
        coded.add(.values.toSlice()[first until first + cast(u64, set.channels) * .samples])
        for channel in set.channels
        {
            let start = cast(u64, channel) * .samples
            Slice.copy(.channelSamples(set.first + set.order[channel])[until count], coded.toSlice()[start until start + count])
        }
    }
}

private const DownmixUnit = 65_536_s64

// Returns the scale of a mix code: a sign, then an entry of the table, or zero for silence.
func downmixScale(code: u32)->s64
{
    let entry = code & 0xFF
    if not entry or entry > DownmixTable.count
    {
        return 0
    }

    return code & 0x100 ? DownmixTable[entry - 1] : -DownmixTable[entry - 1]
}

// Returns the inverse of the scale of a mix code. Scales below -40 dB have none.
func inverseScale(code: u32)->s64
{
    const FirstEntry = 41_u32
    let entry = code & 0xFF
    if entry < FirstEntry or entry - FirstEntry >= InverseDownmixTable.count
    {
        return 0
    }

    return code & 0x100 ? InverseDownmixTable[entry - FirstEntry] : -InverseDownmixTable[entry - FirstEntry]
}

// Reports whether a lossless frame starts `bytes`.
func startsLosslessFrame(bytes: [..] const u8)->bool
    => bytes.count >= 4 and Math.readBigEndian!{u32}(bytes, 0) == LosslessSync

// Skips the coefficients that map the channels of a set to speakers.
private func skipMapping(reader: *ExtensionReader, channels, maskBits: u32)
{
    if not reader.readFlag()
    {
        return
    }

    let coefficientBits = 6 + 2 * reader.read(3)
    for _ in reader.read(2) + 1
    {
        let active   = Swag.countOnes(reader.read(channels))
        let speakers = reader.read(6) + 1
        let hasMask  = reader.readFlag()
        if hasMask
        {
            reader.skip(maskBits)
        }

        reader.skip(cast(u64, speakers) * ((hasMask ? 0 : 25) + active * coefficientBits))
    }
}

// Reads how the first band of a set is coded.
private func readBand(reader: *ExtensionReader, set: *ChannelSet, shape: *const FrameShape) fail
{
    for channel in set.channels
    {
        set.order[channel] = channel
    }

    if reader.readFlag()
    {
        let placeBits = set.channels > 1 ? Math.bitWidth(set.channels - 1) : 0
        var used: u32
        for channel in set.channels
        {
            set.order[channel] = reader.read(placeBits)
            used |= 1_u32 << set.order[channel]
        }

        if used != (1_u32 << set.channels) - 1
        {
            fail InvalidFormatError{"DTS lossless channel order is not a permutation"}
        }

        for pair in set.channels / 2 where reader.readFlag()
        {
            set.pairScales[pair] = reader.readSigned(7)
        }
    }

    for channel in set.channels
    {
        set.adaptiveOrder[channel] = reader.read(4)
    }

    for channel in set.channels where not set.adaptiveOrder[channel]
    {
        set.fixedOrder[channel] = reader.read(2)
    }

    for channel in set.channels
    {
        for index in set.adaptiveOrder[channel]
        {
            let code  = reader.readSigned(8)
            let entry = Math.abs(code)
            if entry >= ReflectionTable.count
            {
                fail InvalidFormatError{"DTS lossless prediction coefficient exceeds its table"}
            }

            set.reflections[channel, index] = code < 0 ? -ReflectionTable[entry] : ReflectionTable[entry]
        }
    }

    if not shape.hasLowBits
    {
        return
    }

    set.lowBytes = reader.read(shape.sizeBits)
    for channel in set.channels
    {
        set.lowBits[channel] = reader.read(4)
    }

    for channel in set.channels
    {
        set.droppedBits[channel] = reader.read(4)
    }
}

// Reads the code widths of a segment. A later one can keep those before it.
private func readCodes(reader: *ExtensionReader, set: *ChannelSet, isFirst: bool) fail
{
    if not isFirst and reader.readFlag()
    {
        return
    }

    set.isShared = reader.readFlag()
    let codes = set.isShared ? 1 : set.channels
    for code in codes
    {
        set.isRice[code]        = reader.readFlag()
        set.isolatedWidth[code] = 0
        if not set.isShared and set.isRice[code] and reader.readFlag()
        {
            set.isolatedWidth[code] = reader.read(set.widthBits) + 1
        }
    }

    for code in codes
    {
        if isFirst
        {
            set.leadWidth[code] = readCodeWidth(reader, set, code)
        }

        set.width[code] = readCodeWidth(reader, set, code)
    }
}

// A linear code of one bit cannot have a sign, so its width counts from two.
private func readCodeWidth(reader: *ExtensionReader, set: *const ChannelSet, code: u32)->u32
{
    let width = reader.read(set.widthBits)
    return set.isRice[code] or not width ? width : width + 1
}

// Adds the prediction from the samples before. The coefficients follow from the reflections of the
// set, in the integers of clause 8.5.4.
#[Swag.Safety(.Overflow, false)]
private func predict(set: *const ChannelSet, channel: u32, samples: [..] s32, count: u32)
{
    let order = set.adaptiveOrder[channel]
    if not order
    {
        return
    }

    var coefficients: [MaxPredictorOrder] s64
    for index in order
    {
        let reflection = cast(s64, set.reflections[channel, index])
        for low in (index + 1) / 2
        {
            let high   = index - 1 - low
            let first  = coefficients[low]
            let second = coefficients[high]
            coefficients[low]  = first + ((reflection * second + 32_768) >> 16)
            coefficients[high] = second + ((reflection * first + 32_768) >> 16)
        }

        coefficients[index] = reflection
    }

    for index in order until count
    {
        var sum = 32_768_s64
        for lag in order
        {
            sum += coefficients[lag] * samples[index - 1 - lag]
        }

        samples[index] -= cast(s32, Math.clamp(sum >> 16, -8_388_608, 8_388_607))
    }
}
