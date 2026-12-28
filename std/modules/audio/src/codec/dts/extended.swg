//! Format: DTS-HD access units, a core frame with the extension substreams after it.
//! Supported: The lossy extensions of a core, the lossless one with and without a core, its peaks spread over several access units, the speakers of up to eight channels, and the return to the core where a lossless frame is missing.
//! Not supported: Sound above 96 kHz, which is given at the rate of its first band.
//! Role: This file finds what an access unit decodes to, and joins the core, the lossless sound, and the speakers.
//
#global #[Swag.StrictSafety]
#global namespace Dts

using Core, Core.Errors

private const MaxProbedPackets = 128_u32     // Until one shows where a lossless frame starts.
private const MaxPendingBytes  = 1_048_576_u64
private const PcmShift         = 8_u32     // From 24 to 16 bits.

// Sound of the access units of a stream, where it is more than its core.
struct ExtendedFormat
{
    sampleRate: u32     // Zero for a stream that is its core.
    speakers:   u32     // DTS speaker mask.
    frames:     u32     // Sample frames of one access unit.
    sampleBits: u32     // Width of the lossless samples, or zero without them.
}

// Parts of an access unit.
private struct AccessUnit
{
    core:     [..] const u8 = []
    hasAsset: bool
    asset:    ExtensionAsset
}

// Channel sets that make the sound: the first ones whose speakers have WAVE positions.
private struct SetChoice
{
    speakers: u32
    count:    u32
    isChosen: [16] bool
}

private func findCore(packet: [..] const u8)->u64
{
    let info = catch frameInfo(packet) orelse {}
    return Math.min(info.frameBytes, packet.count)
}

private func splitAccessUnit(packet: [..] const u8)->AccessUnit
{
    var result: AccessUnit
    let offset = findCore(packet)
    result.core = packet[until offset]

    // The first asset of the first substream is the main sound. Some multiplexers align it.
    for start in [offset, (offset + 3) & ~3_u64]
    {
        let rest = packet[Math.min(start, packet.count) until]
        if extensionSubstreamBytes(rest)
        {
            result.asset    = catch readExtension(rest) { break }
            result.hasAsset = true
            break
        }
    }

    return result
}

private func chooseSets(sets: [..] const ChannelSet)->SetChoice
{
    var result: SetChoice
    for set, index in sets where set.isActive
    {
        let speakers = set.speakers or index ? set.speakers : usualSpeakers(set.channels)
        let all      = result.speakers | speakers
        if Swag.countOnes(speakers) != set.channels or
           (speakers & result.speakers) != 0 or
           Swag.countOnes(all) > MaxSpeakers or
           not waveMask(all)
        {
            break
        }

        result.speakers        = all
        result.isChosen[index] = true
        result.count           = cast(u32, index) + 1
    }

    return result
}

// Finds what the access units of a stream decode to. Returns no rate when the core frame is all there is.
func extendedFormat(source: *ByteSource, packets: [..] const SoundPacket)->ExtendedFormat fail
    where ends source.window
{
    var bytes:  Array!{u8}
    var probed: u32
    var found:  ExtendedFormat     // Without the lossless sound.
    for packet in packets where packet.byteSize
    {
        probed += 1
        if probed > MaxProbedPackets
        {
            break
        }

        bytes.resize(packet.byteSize)
        catch source.seek(packet.sourceOffset) { break }
        catch source.readExact(bytes.toSlice()) { break }
        let unit = splitAccessUnit(bytes.toSlice())
        if not found.sampleRate and unit.core.count
        {
            found = catch coreFormat(unit) orelse {}
        }

        if not unit.hasAsset or not unit.asset.lossless.count
        {
            if not unit.core.count and unit.hasAsset and unit.asset.lowRate.count
            {
                fail UnsupportedFormatError{"DTS low bit-rate sound is not supported"}
            }

            break
        }

        let asset = ref unit.asset
        if not asset.hasLosslessSync or asset.losslessOffset >= asset.lossless.count
        {
            continue
        }

        var frame: LosslessFrame
        catch frame.readShape(asset.lossless[asset.losslessOffset until], asset.isSpeakerFeed) { break }
        let choice = chooseSets(frame.sets.toSlice())
        let rate   = frame.sets[0].sampleRate
        if not choice.count
        {
            break
        }

        if unit.core.count
        {
            let core = catch frameInfo(unit.core) { break }
            if (rate != core.sampleRate and rate != 2 * core.sampleRate) or frame.samples != core.frames * (rate / core.sampleRate)
            {
                break
            }
        }

        var sampleBits: u32
        for set, index in frame.sets where choice.isChosen[index]
        {
            sampleBits = Math.max(sampleBits, set.bits)
        }

        return {rate, choice.speakers, frame.samples, sampleBits}
    }

    return found
}

// Returns the X96 extension of an access unit, and whether it is inside the core frame.
private func rateExtension(unit: *const AccessUnit, header: *const FrameHeader, isSwapped: bool, isEmbedded: *bool)->[..] const u8
{
    deref isEmbedded = false
    if unit.hasAsset and isKnownRate(unit.asset.rate, false, false)
    {
        return unit.asset.rate
    }

    let inside = embeddedRate(unit.core, header, isSwapped)
    deref isEmbedded = isKnownRate(inside, true, isSwapped)
    return deref isEmbedded ? inside : []
}

// Finds what the lossy extensions of an access unit make of its core. Returns no rate without them.
private func coreFormat(unit: AccessUnit)->ExtendedFormat fail
{
    var reader    = try BitReader.create(unit.core)
    let header    = try parseFrameHeader(ref reader)
    var isEmbedded: bool
    let isDoubled = rateExtension(ref unit, ref header, reader.littleEndianWords, ref isEmbedded).count != 0
    if not isDoubled and (not unit.hasAsset or not (unit.asset.bitRate.count + unit.asset.moreChannels.count))
    {
        return {}
    }

    var speakers = header.centerSurround ? SpeakerRearCenter : 0
    for speaker in CoreSpeakers[header.mode]
    {
        speakers |= speaker
    }

    speakers |= header.lfe ? SpeakerLowFrequency : 0
    if unit.hasAsset and unit.asset.moreChannels.count
    {
        let more = addedSpeakers(unit.asset.moreChannels, speakers)
        speakers = more ? more : speakers
    }

    let factor = isDoubled ? 2_u32 : 1
    return {header.sampleRate * factor, speakers, header.frames * factor}
}

// Returns the decoder configuration of `format`.
func extendedConfig(format: ExtendedFormat)->Array!{u8}
{
    var result: Array!{u8}
    result.resize(#sizeof(u32))
    Math.writeLittleEndian(result.toSlice(), 0, format.speakers)
    return result
}

// Describes a sound that has a substream alone.
func extensionFrameInfo(bytes: [..] const u8)->FrameInfo fail
{
    let asset = try readExtension(bytes)
    var rate  = asset.sampleRate
    while rate > 96_000
    {
        rate /= 2
    }

    let speakers = asset.speakers ? asset.speakers : usualSpeakers(asset.channels)
    let frames   = cast(u32, Math.round(asset.seconds * cast(f64, rate)))
    if asset.followsCore or not rate or not frames or not asset.channels
    {
        fail UnsupportedFormatError{"DTS-HD extension substream has no sound of its own"}
    }

    return {asset.byteSize, rate, asset.channels, frames, waveMask(speakers), false}
}

// The state of a stream that has more than its core.
struct ExtendedSound
{
    speakers:     u32     // DTS speakers of the output, or zero for a stream that is its core.
    positions:    u32     // The same as a WAVE mask.
    filters:      [MaxSpeakers] IntegerSynthesis
    lowFrequency: [2] s32               // Last samples of the core, for the doubled rate.
    core:         Array!{s32}           // Samples of the core in 24 bits, one channel after the other.
    coreSpeakers: [MaxSpeakers] u32     // Speaker of each channel above.
    coreCount:    u32
    lossless:     LosslessFrame
    pending:      Array!{u8}     // Lossless bytes that wait for their time.
    delay:        u32            // Access units until the first of them.
    isPending:    bool
}

impl ExtendedSound
{
    mtd reset()
        where ends .pending
    {
        for ref filter in .filters
        {
            filter.reset()
        }

        .lowFrequency = [0, 0]
        .pending.clear()
        .isPending = false
    }

    mtd const coreChannel(speaker: u32)->maybe [..] const s32
    {
        let samples = .core.count / Math.max(.coreCount, 1)
        for index in .coreCount where .coreSpeakers[index] == speaker
        {
            return .core.toSlice()[index * samples until (index + 1) * samples]
        }

        // A core has one surround pair, which the lossless sound can place at the sides.
        return speaker & SpeakerSidePair ? .coreChannel(speaker >> SideToSurround) : null
    }

    // Decodes the lossless frame of this access unit, whose lossless part of `asset` is `bytes`. Returns false when it has none.
    mtd decodeLossless(asset: *const ExtensionAsset, bytes: [..] const u8, frames: u32)->bool fail
        where ends .lossless.downmixCodes
        where ends .lossless.lowValues
        where ends .lossless.sets
        where ends .lossless.values
        where ends .pending
    {
        if not .isPending
        {
            if not asset.hasLosslessSync or asset.losslessOffset >= bytes.count
            {
                return false
            }

            .pending.clear()
            .pending.add(bytes[asset.losslessOffset until])
            .delay     = asset.losslessDelay
            .isPending = true
        }
        else
        {
            .delay -= .delay ? 1 : 0
            .pending.add(bytes)
        }

        defer #fail
        {
            .isPending = false
        }

        if .pending.count > MaxPendingBytes
        {
            fail InvalidFormatError{"DTS lossless frames wait for too long"}
        }

        if .delay
        {
            return false
        }

        try .lossless.decode(.pending.toSlice(), asset.isSpeakerFeed)
        if .lossless.samples != frames
        {
            fail InvalidFormatError{"DTS lossless frame has another duration than its core"}
        }

        // Without a frame that crosses into the next access unit, the next one tells where it starts.
        .pending.removeAtOrdered(0, .lossless.byteSize)
        .isPending = startsLosslessFrame(.pending.toSlice())
        return true
    }

    // Completes the lossless samples with the core and takes the channels apart. Returns the chosen sets.
    mtd joinCore()->SetChoice fail
    {
        let choice = chooseSets(.lossless.sets.toSlice())
        if not choice.count
        {
            fail UnsupportedFormatError{"DTS lossless speakers have no WAVE positions"}
        }

        for set, index in .lossless.sets where choice.isChosen[index]
        {
            for channel in set.channels where not ((set.originalMask >> channel) & 1)
            {
                let core = .coreChannel(speakerAt(set, channel, index == 0))
                if not core
                {
                    fail InvalidFormatError{"DTS lossless channel has no core to complete"}
                }

                .lossless.addCore(index, channel, core, choice.isChosen)
            }
        }

        .lossless.undoDownmix(choice.isChosen)
        return choice
    }

    // Writes the sound as interleaved samples.
    mtd const write!{T}(output: [..] T, choice: SetChoice, isLossless: bool, frames: u32)
    {
        Slice.clear(output[until cast(u64, frames) * Swag.countOnes(.positions)])
        if not isLossless
        {
            for index in .coreCount
            {
                .place!{T, false}(output, .coreSpeakers[index], .core.toSlice()[cast(u64, index) * frames to], 0, frames)
            }

            return
        }

        for index in .lossless.sets.count where choice.isChosen[index]
        {
            for channel in .lossless.sets[index].channels
            {
                let set = .lossless.sets[index]
                .place!{T, true}(output, speakerAt(set, channel, index == 0), .lossless.channelSamples(set.first + channel), 24 - set.bits, frames)
            }
        }
    }

    private mtd const place!{T, IsLossless: bool}(output: [..] T, speaker: u32, samples: [..] const s32, shift, frames: u32)
    {
        let position = wavePosition(speaker, .speakers)
        if not (position & .positions)
        {
            return
        }

        let stride = Swag.countOnes(.positions)
        let target = output[Swag.countOnes(.positions & (position - 1)) to]
        for frame in frames
        {
            #static if #typeof(T) == f32
            {
                // A lossless sample has a width, and only a damaged one leaves it.
                let sample = samples[frame] << shift
                target[frame * stride] = cast(f32, IsLossless ? Math.clamp(sample, -8_388_608, 8_388_607) : sample) * sampleStep(24)
            }
            else
            {
                target[frame * stride] = cast(s16, Math.clamp((samples[frame] << shift) >> PcmShift, -32_768, 32_767))
            }
        }
    }
}

private func speakerAt(set: ChannelSet, channel: u32, isFirst: bool)->u32
{
    var rest = set.speakers or not isFirst ? set.speakers : usualSpeakers(set.channels)
    for _ in channel
    {
        rest &= rest - 1
    }

    return rest & (~rest + 1)
}

private const CoreSpeakers: [10, 5] u32 = [
    [SpeakerCenter, 0, 0, 0, 0],
    [SpeakerLeft, SpeakerRight, 0, 0, 0],
    [SpeakerLeft, SpeakerRight, 0, 0, 0],
    [SpeakerLeft, SpeakerRight, 0, 0, 0],
    [SpeakerLeft, SpeakerRight, 0, 0, 0],
    [SpeakerCenter, SpeakerLeft, SpeakerRight, 0, 0],
    [SpeakerLeft, SpeakerRight, SpeakerRearCenter, 0, 0],
    [SpeakerCenter, SpeakerLeft, SpeakerRight, SpeakerRearCenter, 0],
    [SpeakerLeft, SpeakerRight, SpeakerSurroundLeft, SpeakerSurroundRight, 0],
    [SpeakerCenter, SpeakerLeft, SpeakerRight, SpeakerSurroundLeft, SpeakerSurroundRight]]

impl Codec
{
    mtd decodeExtended(output: [..] u8, packet: [..] const u8)->u64 fail
        where ends .extended.lossless.sets
        where ends .extended.core
        where ends .extended.lossless.values
        where ends .refinement.bands
        where ends .extended.pending
        where ends .subbands
        where ends .extended.lossless.downmixCodes
        where ends .extended.lossless.lowValues
    {
        let unit  = splitAccessUnit(packet)
        let sound = ref .extended
        var frames: u32
        sound.coreCount = 0
        if unit.core.count
        {
            let info = try frameInfo(unit.core)
            if info.frameBytes > packet.count
            {
                fail InvalidFormatError{"DTS packet is truncated"}
            }

            if .sampleRate % info.sampleRate or .sampleRate / info.sampleRate > 2
            {
                fail InvalidFormatError{"DTS packet shape differs from its container track"}
            }

            frames = info.frames * (.sampleRate / info.sampleRate)
        }
        else if unit.hasAsset
        {
            frames = (try extensionFrameInfo(packet)).frames
        }

        let required = cast(u64, frames) * .channels * .base.sampleBytes()
        if not frames
        {
            fail InvalidFormatError{"DTS-HD access unit has no sound"}
        }

        if output.count < required
        {
            fail BadParameterError{"DTS destination buffer is too small"}
        }

        // A lossless frame that cannot be read leaves the sound of the core.
        var choice:     SetChoice
        var isLossless: bool
        if unit.hasAsset and unit.asset.lossless.count
        {
            var error: Swag.Error
            isLossless = catch sound.decodeLossless(ref unit.asset, unit.asset.lossless, frames) into error orelse false
            if unit.core.count
            {
                try .decodeCoreSamples(ref unit, isLossless)
            }

            if isLossless
            {
                choice     = catch sound.joinCore() into error orelse {}
                isLossless = choice.count != 0
            }

            if not isLossless and not unit.core.count and error.value()
            {
                fail InvalidFormatError{"DTS lossless frame is damaged"}
            }
        }
        else if unit.core.count
        {
            try .decodeCoreSamples(ref unit)
        }

        if .base.writesFloat32()
        {
            sound.write(samplesOf!{f32}(output), choice, isLossless, frames)
        }
        else
        {
            sound.write(samplesOf!{s16}(output), choice, isLossless, frames)
        }

        return required
    }

    // Decodes a core frame into integer samples, with its lossy extensions unless the lossless one
    // completes it: that is the difference to the core alone, and takes the center surround channel
    // out of the side pair itself. A damaged extension leaves the sound without it.
    mtd decodeCoreSamples(unit: *const AccessUnit, isCompleted = false) fail
        where ends .extended.core
        where ends .refinement.bands
        where ends .subbands
    {
        let packet = unit.core
        var reader = try BitReader.create(packet)
        var header = try parseFrameHeader(ref reader)
        if reader.bytePosition > packet.count
        {
            fail InvalidFormatError{"DTS packet is truncated"}
        }

        header.matrixedSides = header.matrixedSides and not isCompleted
        let sound    = ref .extended
        let factor   = .sampleRate / header.sampleRate
        let frames   = header.frames * factor
        var channels = header.primaryChannels + (header.centerSurround ? 1 : 0)
        try .decodeSubbands(packet, ref reader, ref header, header.centerSurround)
        var added:      AddedChannels
        var isEmbedded: bool
        var isDoubled:  bool
        if not isCompleted
        {
            if unit.hasAsset and unit.asset.moreChannels.count
            {
                added = catch .decodeAddedChannels(unit.asset.moreChannels, ref header, channels) orelse {}
                for set in added.sets[until added.count]
                {
                    channels += set.channels
                }
            }

            if unit.hasAsset and unit.asset.bitRate.count
            {
                discard catch .refineBands(unit.asset.bitRate, ref header, channels)
            }

            let rate = rateExtension(unit, ref header, reader.littleEndianWords, ref isEmbedded)
            if factor == 2 and rate.count
            {
                isDoubled = true
                catch .decodeDoubledRate(rate, ref header, channels, isEmbedded, reader.littleEndianWords) { isDoubled = false }
            }
        }

        if not isDoubled
        {
            Slice.clear(Slice.asMutableBytes(.refinement.history))
        }

        sound.coreCount = channels + (header.lfe ? 1 : 0)
        sound.core.resize(cast(u64, sound.coreCount) * frames)
        for channel in channels
        {
            let blocks  = header.frames / 32
            let speaker = channel < header.primaryChannels ? CoreSpeakers[header.mode, channel] : channel == header.primaryChannels and header.centerSurround ? SpeakerRearCenter : 0
            sound.coreSpeakers[channel] = placeCore(speaker, added.coreSpeakers)
            let samples = sound.core.toSlice()[cast(u64, channel) * frames to]
            if isDoubled
            {
                let bands = .refinement.bands.toSlice()[cast(u64, channel) * RateSubbands * blocks to]
                sound.filters[channel].run!{64}(bands, blocks, RateSubbands, blocks, true, samples)
                continue
            }

            let subbands = .subbands.toSlice()[cast(u64, channel) * header.frames to]
            if factor == 2
            {
                sound.filters[channel].run!{64}(subbands, blocks, MaxSubbands, blocks, header.perfectFilter, samples)
            }
            else
            {
                sound.filters[channel].run!{32}(subbands, blocks, MaxSubbands, blocks, header.perfectFilter, samples)
            }
        }

        if header.lfe
        {
            sound.coreSpeakers[channels] = SpeakerLowFrequency
            .synthesizeLowFrequency(sound.core.toSlice()[cast(u64, channels) * frames to], ref header, factor)
        }

        var addedMask: u32
        for ref set in added.sets[until added.count]
        {
            addedMask |= set.speakers
            var rest = set.speakers
            for channel in set.channels
            {
                sound.coreSpeakers[set.first + channel] = rest & (~rest + 1)
                rest &= rest - 1
            }
        }

        // The samples of the added channels are in the ones of the core, unless the output lacks them.
        if not (addedMask & ~sound.speakers)
        {
            separateChannels(ref added, sound.core.toSlice(), frames, sound.coreSpeakers[until sound.coreCount])
        }
    }

    private mtd synthesizeLowFrequency(output: [..] s32, header: *const FrameHeader, factor: u32)
    {
        // At the doubled rate, the samples of the core go to the end first, so that the filter can work in place.
        let count   = header.frames
        let samples = output[(factor - 1) * count to]
        .runLowFrequencyFilter(samples, 1, header.lfe == 1)
        if factor == 1
        {
            return
        }

        // Clause 6.2.4.7: five taps, two times as many samples.
        const Outer = 0.1255367767634299_f64
        const Next  = 0.499999138002168_f64
        const Inner = 0.7489281704688042_f64
        var before = [cast(f64, .extended.lowFrequency[0]), cast(f64, .extended.lowFrequency[1])]
        for index in count
        {
            let sample = cast(f64, samples[index])
            output[2 * index]     = cast(s32, Math.round((sample + before[1]) * Outer + before[0] * Inner))
            output[2 * index + 1] = cast(s32, Math.round((sample + before[0]) * Next))
            before[1]             = before[0]
            before[0]             = sample
        }

        .extended.lowFrequency = [cast(s32, before[0]), cast(s32, before[1])]
    }
}
