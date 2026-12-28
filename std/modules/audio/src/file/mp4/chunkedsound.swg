//! Format: Uncompressed and ADPCM sound tracks of ISO Base Media files, MP4 and QuickTime.
//! Supported: Integer and floating-point PCM in both byte orders, G.711, and QuickTime, Microsoft and IMA ADPCM, in chunks of a classic table or runs of fragments, with their channel layout.
//! Not supported: MACE, companded formats other than G.711, and padded samples.
//! Role: These tracks count one sample for each instant. This file reads their sample entries, and indexes them by pieces of chunks instead of by sample.
//
#global #[Swag.StrictSafety]
#global namespace Mp4
#global public

using Core, Core.Errors

private const SignedLittleId = fourCc('s'_u32, 'o'_u32, 'w'_u32, 't'_u32)
private const SignedBigId    = fourCc('t'_u32, 'w'_u32, 'o'_u32, 's'_u32)
private const RawId          = fourCc('r'_u32, 'a'_u32, 'w'_u32, ' '_u32)
private const Integer24Id    = fourCc('i'_u32, 'n'_u32, '2'_u32, '4'_u32)
private const Integer32Id    = fourCc('i'_u32, 'n'_u32, '3'_u32, '2'_u32)
private const Float32Id      = fourCc('f'_u32, 'l'_u32, '3'_u32, '2'_u32)
private const Float64Id      = fourCc('f'_u32, 'l'_u32, '6'_u32, '4'_u32)
private const LinearId       = fourCc('l'_u32, 'p'_u32, 'c'_u32, 'm'_u32)
private const MuLawId        = fourCc('u'_u32, 'l'_u32, 'a'_u32, 'w'_u32)
private const ALawId         = fourCc('a'_u32, 'l'_u32, 'a'_u32, 'w'_u32)
private const IsoIntegerId   = fourCc('i'_u32, 'p'_u32, 'c'_u32, 'm'_u32)
private const IsoFloatId     = fourCc('f'_u32, 'p'_u32, 'c'_u32, 'm'_u32)
private const QuickTimeImaId = fourCc('i'_u32, 'm'_u32, 'a'_u32, '4'_u32)
private const MicrosoftId    = fourCc('m'_u32, 's'_u32, 0, 0x02)
private const MicrosoftImaId = fourCc('m'_u32, 's'_u32, 0, 0x11)

private const EndiannessId   = fourCc('e'_u32, 'n'_u32, 'd'_u32, 'a'_u32)
private const PcmConfigId    = fourCc('p'_u32, 'c'_u32, 'm'_u32, 'C'_u32)
private const SamplingRateId = fourCc('s'_u32, 'r'_u32, 'a'_u32, 't'_u32)
private const AppleLayoutId  = fourCc('c'_u32, 'h'_u32, 'a'_u32, 'n'_u32)
private const IsoLayoutId    = fourCc('c'_u32, 'h'_u32, 'n'_u32, 'l'_u32)

private const ChunkedIds: [15] u32 = [
    SignedLittleId, SignedBigId, RawId, Integer24Id, Integer32Id, Float32Id, Float64Id, LinearId, MuLawId, ALawId,
    IsoIntegerId, IsoFloatId, QuickTimeImaId, MicrosoftId, MicrosoftImaId]

// The most sample frames of one entry of the index.
private const PieceFrames = 4096_u32

// More channels than any layout has make no sound that plays.
private const MaxChunkedChannels = 64_u32

// Returns the encoding of integer or floating-point samples, or `Unknown` when there is none of that width.
private func linearEncoding(bits: u32, isFloat, isLittleEndian: bool, isSigned = true)->SoundFileEncoding
{
    if isFloat
    {
        switch bits
        {
        case 32: return isLittleEndian ? .Float32 : .Float32Be
        case 64: return isLittleEndian ? .Float64 : .Float64Be
        }

        return .Unknown
    }

    switch bits
    {
    case 8: return isSigned ? .Pcm8Signed : .Pcm8
    case 16 where isSigned: return isLittleEndian ? .Pcm16 : .Pcm16Be
    case 24 where isSigned: return isLittleEndian ? .Pcm24 : .Pcm24Be
    case 32 where isSigned: return isLittleEndian ? .Pcm32 : .Pcm32Be
    }

    return .Unknown
}

#[Swag.NoDoc]
impl Track
{
    // Returns whether the name of the sample entry is one of uncompressed or ADPCM sound.
    mtd const isNamedChunked()->bool => Slice.contains(ChunkedIds, .codec)

    // Returns whether the sample entry is one that MP4 alone has. Its version is not that of QuickTime.
    mtd const isIsoPcm()->bool => .codec == IsoIntegerId or .codec == IsoFloatId

    // Reads what follows the common fields of the sample entry. The encoding stays `Unknown` for a sound that
    // this module does not decode.
    //
    // `versionData` is where the fields that a version of the entry adds start.
    mtd parseChunkedDescription(source: *ByteSource, version: u16, versionData, start, end: u64) fail
        where ends .channelOrder
        where ends .soundConfig
        where ends source.window
    {
        if .channelCount > MaxChunkedChannels
        {
            return
        }

        switch .codec
        {
        case SignedLittleId:
            .encoding = linearEncoding(.sampleBits, false, true)

        case SignedBigId:
            .encoding = linearEncoding(.sampleBits, false, false)

        case RawId:
            .encoding = linearEncoding(.sampleBits, false, false, .sampleBits != 8)

        case MuLawId:
            .encoding = .MuLaw

        case ALawId:
            .encoding = .ALaw

        case Integer24Id, Integer32Id, Float32Id, Float64Id:
            let isLittle = try readFlag(source, start, end, EndiannessId, 1)
            let bits     = .codec == Integer24Id ? 24_u32 : .codec == Float64Id ? 64_u32 : 32_u32
            .encoding = linearEncoding(bits, .codec == Float32Id or .codec == Float64Id, isLittle)

        case IsoIntegerId, IsoFloatId:
            try .parseIsoPcm(source, start, end)

        case LinearId:
            try .parseLinear(source, version, versionData)

        case QuickTimeImaId:
            .encoding = .AdpcmImaQt

        default:
            try .parseMicrosoftAdpcm(source, version, versionData, start, end)
        }

        if .encoding == .Unknown
        {
            return
        }

        let isAdpcm = pcmSampleBits(.encoding) == 0
        if isAdpcm and .channelCount > 2
        {
            .encoding = .Unknown
            return
        }

        switch .encoding
        {
        case .AdpcmMs, .AdpcmIma:
            break

        case .AdpcmImaQt:
            .packetBytes  = cast(u32, Adpcm.ImaQtBlockBytes) * .channelCount
            .packetFrames = cast(u32, Adpcm.blockFrameCount(.encoding, .channelCount, .packetBytes))

        default:
            .packetBytes  = pcmSampleBits(.encoding) / 8 * .channelCount
            .packetFrames = 1
        }

        try .parseLayout(source, start, end)
    }

    // Reads the rate and the sample format of `ipcm` and `fpcm`. The entry has no room for a rate above
    // 65,535 Hz, which a box or the clock of the track states then.
    private mtd parseIsoPcm(source: *ByteSource, start, end: u64) fail
    {
        const LittleEndianFlag = 1_u8
        let config = try readSoundConfig(source, start, end, PcmConfigId)
        if config.count < FullBoxSize + 2
        {
            fail InvalidFormatError{"MP4 PCM sample entry has no sample format"}
        }

        let isLittle = (config[FullBoxSize] & LittleEndianFlag) != 0
        .encoding = linearEncoding(config[FullBoxSize + 1], .codec == IsoFloatId, isLittle)
        let rate = try readSoundConfig(source, start, end, SamplingRateId)
        if rate.count >= FullBoxSize + #sizeof(u32)
        {
            .sampleRate = Math.readBigEndian!{u32}(rate.toSlice(), FullBoxSize)
        }
        else if not .sampleRate
        {
            .sampleRate = .timescale
        }

        if not .sampleRate or .sampleRate > cast(u32, Swag.S32.Max)
        {
            fail InvalidFormatError{"MP4 audio track needs channels and a sample rate"}
        }
    }

    // Reads the sample format of `lpcm`, which only the second version of the entry has.
    private mtd parseLinear(source: *ByteSource, version: u16, versionData: u64) fail
    {
        const BitsAt        = 20_u64     // After the size, the rate, the channels and a fixed value.
        const FloatFlag     = 1_u32
        const BigEndianFlag = 2_u32
        const SignedFlag    = 4_u32
        if version != 2
        {
            .encoding = linearEncoding(.sampleBits, false, false)
            return
        }

        try source.seek(versionData + BitsAt)
        let bits        = try source.readBigEndian!{u32}()
        let flags       = try source.readBigEndian!{u32}()
        let packetBytes = try source.readBigEndian!{u32}()
        let encoding    = linearEncoding(bits, (flags & FloatFlag) != 0, (flags & BigEndianFlag) == 0, (flags & SignedFlag) != 0)
        if packetBytes == cast(u64, bits) / 8 * .channelCount
        {
            .encoding = encoding
        }
    }

    // Reads the block size of an ADPCM track named as in WAVE files, and the configuration of its decoder.
    private mtd parseMicrosoftAdpcm(source: *ByteSource, version: u16, versionData, start, end: u64) fail
    {
        const BytesPerFrameAt = 8_u64
        const WaveFormatSize  = 18_u64     // The header of WAVE, whose last field is the size of what follows.
        if version != 1
        {
            return
        }

        try source.seek(versionData + BytesPerFrameAt)
        let bytes    = try source.readBigEndian!{u32}()
        let encoding = .codec == MicrosoftId ? SoundFileEncoding.AdpcmMs : .AdpcmIma
        if .channelCount > 2 or bytes > Swag.U16.Max
        {
            return
        }

        let frames = Adpcm.blockFrameCount(encoding, .channelCount, bytes)
        if not frames
        {
            return
        }

        .encoding     = encoding
        .packetBytes  = bytes
        .packetFrames = cast(u32, frames)
        let format = try readSoundConfig(source, start, end, .codec)
        if format.count > WaveFormatSize
        {
            .soundConfig.add(format.toSlice()[WaveFormatSize until])
        }
    }

    // Reads where the channels are, from the box of QuickTime or that of MP4.
    private mtd parseLayout(source: *ByteSource, start, end: u64) fail
    {
        var layout: ChannelLayout
        let record = try readSoundConfig(source, start, end, AppleLayoutId)
        if record.count > FullBoxSize
        {
            layout = coreAudioLayout(record.toSlice()[FullBoxSize until], .channelCount)
        }
        else
        {
            layout = isoLayout((try readSoundConfig(source, start, end, IsoLayoutId)).toSlice(), .channelCount)
        }

        // The blocks of WAVE files code two channels together, as left and right.
        if layout.order.count and (.encoding == .AdpcmMs or .encoding == .AdpcmIma)
        {
            return
        }

        .speakerMask  = layout.speakerMask
        .channelOrder = #move layout.order
        .isUnmapped   = layout.isUnmapped
    }

    // Replaces a table of samples of one size with pieces of chunks, which each become a sample.
    //
    // A table can count sample frames or packets. It counts sample frames when it states a size too small for a packet.
    mtd cutChunks(count: u32, sourceSize: u64) fail
        where ends me
    {
        let countsFrames  = .fixedSize < .packetBytes
        let groupPackets  = .isGrouped() ? Math.max(1_u32, PieceFrames / .packetFrames) : 1_u32
        let samplePackets = Math.max(1_u32, .fixedSize / .packetBytes)
        let pieceSamples  = countsFrames ? groupPackets * .packetFrames : Math.max(1_u32, groupPackets / samplePackets)
        let starts        = #move .offsets
        let runs          = #move .chunks
        let times         = #move .times
        .offsets.clear()
        .chunks.clear()
        .times.clear()
        .ctsEntries.clear()
        .syncSamples.clear()

        var left        = cast(u64, count)
        var total       = 0_u64
        var runIndex    = 0_u64
        var description = 1_u32
        var clock       = RunClock{runs: times.toSlice()}
        for start, chunkIndex in starts
        {
            while runIndex + 1 < runs.count and cast(u64, runs[runIndex + 1].firstChunk) <= chunkIndex + 1
            {
                runIndex += 1
            }

            if not left or runIndex >= runs.count
            {
                break
            }

            let run     = runs[runIndex]
            var offset  = start
            var samples = Math.min(cast(u64, run.samplesPerChunk), left)
            left        -= samples
            description = Math.max(description, run.descriptionIndex)
            while samples
            {
                let taken = Math.min(samples, cast(u64, pieceSamples))
                var bytes = countsFrames ? (taken + .packetFrames - 1) / .packetFrames * .packetBytes : taken * .fixedSize

                // A file that was cut short plays the whole packets it holds.
                let room = offset < sourceSize ? sourceSize - offset : 0
                if bytes > room
                {
                    .isCut = true
                    bytes  = room / .packetBytes * .packetBytes
                }

                total += bytes
                if total > sourceSize
                {
                    fail InvalidFormatError{"MP4 chunks of a sound track overlap"}
                }

                if bytes
                {
                    .offsets.add(offset)
                    .sizes.add(cast(u32, bytes))
                    .times.add({1, try clock.advance(taken)})
                }

                if .isCut
                {
                    .chunks.add({1, 1, description})
                    return
                }

                offset  += bytes
                samples -= taken
            }
        }

        .chunks.add({1, 1, description})
    }

    // Returns whether packets that follow each other can be decoded as one.
    private mtd const isGrouped()->bool => .encoding != .AdpcmMs and .encoding != .AdpcmIma

    // Indexes the samples of a track cut by [[cutChunks]], stated by a table of sizes, or held by fragments.
    mtd buildChunkedPackets(source: *ByteSource)->SoundPackets fail
    {
        let frames = try .buildFrames(source.size())
        var result: #returntype
        for frame, index in frames
        {
            if frame.size % .packetBytes
            {
                fail InvalidFormatError{"MP4 sound sample ends inside a packet"}
            }

            let packets      = frame.size / .packetBytes
            let sampleFrames = packets * .packetFrames
            if sampleFrames > Swag.S32.Max
            {
                fail UnsupportedFormatError{"MP4 sound sample is too long"}
            }

            if .fragments.count and index
            {
                let silences = result.packets.count
                try .fillGap(ref result, index, cast(u32, sampleFrames))
                if result.packets.count != silences
                {
                    result.places.add({cast(u32, index), 0})
                }
            }

            if not .isGrouped()
            {
                for packet in packets
                {
                    result.places.add({cast(u32, index), cast(u32, packet) * .packetFrames})
                    .addPacket(ref result, {frame.offset + packet * .packetBytes, .packetBytes, .packetFrames})
                }

                continue
            }

            // Short samples that follow each other are read together.
            if result.packets.count
            {
                let last = result.packets.backPtr()
                if last.byteSize and
                   last.sourceOffset + last.byteSize == frame.offset and
                   last.sampleFrameCount + sampleFrames <= PieceFrames
                {
                    last.byteSize          += cast(u32, frame.size)
                    last.sampleFrameCount  += cast(u32, sampleFrames)
                    result.frameCount      += sampleFrames
                    result.maxPacketFrames = Math.max(result.maxPacketFrames, last.sampleFrameCount)
                    continue
                }
            }

            result.places.add({cast(u32, index), 0})
            .addPacket(ref result, {frame.offset, cast(u32, frame.size), cast(u32, sampleFrames)})
        }

        return result
    }

    // Opens uncompressed samples. They are cut at any frame, so the trimmed ones leave the index.
    mtd openChunkedPcm(path: string, packets: *SoundPackets, options: *PacketStreamOptions)->SoundFile fail
        where result from options.layout
    {
        var leading = options.leadingTrimFrames
        var first   = 0_u64
        while first < packets.packets.count and leading >= packets.packets[first].sampleFrameCount
        {
            leading -= packets.packets[first].sampleFrameCount
            first   += 1
        }

        if first == packets.packets.count or
           options.leadingTrimFrames + options.trailingTrimFrames >= packets.frameCount
        {
            fail InvalidFormatError{"MP4 edit list leaves out every sample of the sound"}
        }

        with ref packets.packets[first]
        {
            .sampleFrameCount -= cast(u32, leading)
            if .byteSize
            {
                .sourceOffset += leading * me.packetBytes
                .byteSize     -= cast(u32, leading) * me.packetBytes
            }
        }

        // The padding is shorter than a packet, and can still hold all that is left of the last one.
        var trailing = options.trailingTrimFrames
        var end      = packets.packets.count
        while trailing and trailing >= packets.packets[end - 1].sampleFrameCount
        {
            end      -= 1
            trailing -= packets.packets[end].sampleFrameCount
        }

        with ref packets.packets[end - 1]
        {
            .sampleFrameCount -= cast(u32, trailing)
            .byteSize         -= .byteSize ? cast(u32, trailing) * me.packetBytes : 0
        }

        options.leadingTrimFrames  = 0
        options.trailingTrimFrames = 0
        return try SoundFile.openPcmPacketStream(path, .encoding, .sampleRate, .channelCount, packets.packets.toSlice()[first until end], deref options)
    }
}

// Adds the durations of consecutive samples.
private struct RunClock
{
    runs:  [..] const TimeEntry
    index: u64
    used:  u32     // Samples already taken from the current run.
}

private impl RunClock
{
    // Returns the ticks of the next `count` samples. Those after the table have no duration.
    mtd advance(count: u64)->u32 fail
    {
        var left   = count
        var result = 0_u64
        while left and .index < .runs.count
        {
            let run   = .runs[.index]
            let taken = Math.min(left, cast(u64, run.sampleCount - .used))
            result += taken * run.sampleDelta
            left   -= taken
            .used  += cast(u32, taken)
            if .used == run.sampleCount
            {
                .index += 1
                .used  = 0
            }
        }

        if result > Swag.U32.Max
        {
            fail UnsupportedFormatError{"MP4 sound chunk lasts longer than 32 bits of ticks"}
        }

        return cast(u32, result)
    }
}

// Reads whether the first byte of a small box has `flag`. A box that is missing has none.
private func readFlag(source: *ByteSource, start, end: u64, kind: u32, flag: u8)->bool fail
{
    let bytes = try readSoundConfig(source, start, end, kind)
    return bytes.count >= 2 and (bytes[1] & flag) != 0
}
