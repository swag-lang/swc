//! Format: Dolby Digital (AC-3) packet decoder component.
//! Supported: Independent AC-3 sync frames through 5.1 channels, including coupling, rematrixing, exponent reuse, bit allocation, and LFE.
//! Not supported: Dependent substreams and formats other than AC-3.
//! Role: This file owns AC-3 frame syntax, audio blocks, coupling, rematrixing, and packet dispatch.
//
#global namespace Dolby

using Core, Core.Errors, Core.Math

private struct Ac3Bsi
{
    fscod:     u32
    frameSize: u32
    bsid:      u32
    acmod:     u32
    nfchans:   u32
    lfeon:     bool
}

internal struct Ac3Block
{
    blockSwitch: [MaxFullBandwidthChannels] bool
    dither:      [MaxFullBandwidthChannels] bool

    coupling:          bool
    channelCoupled:    [MaxFullBandwidthChannels] bool
    phaseFlagsInUse:   bool
    couplingBegin:     u32
    couplingEnd:       u32
    couplingSubbands:  u32
    couplingBands:     u32
    couplingBandJoin:  [18] bool
    couplingCoordNew:  [MaxFullBandwidthChannels] bool
    couplingMaster:    [MaxFullBandwidthChannels] u32
    couplingCoordExp:  [MaxFullBandwidthChannels, 18] u32
    couplingCoordMant: [MaxFullBandwidthChannels, 18] u32
    couplingCoord:     [MaxFullBandwidthChannels, 18] f64
    couplingPhase:     [18] bool

    rematrix:      [4] bool
    rematrixCount: u32

    couplingExpStrategy: u32
    channelExpStrategy:  [MaxFullBandwidthChannels] u32
    lfeExpStrategy:      u32
    channelBandwidth:    [MaxFullBandwidthChannels] u32
    channelEnd:          [MaxFullBandwidthChannels] s32
    channelExponents:    [MaxFullBandwidthChannels, SamplesPerBlock] s32
    couplingStart:       s32
    couplingEndMantissa: s32
    couplingExponents:   [SamplesPerBlock] s32
    lfeExponents:        [7] s32

    slowDecayCode:    u32
    fastDecayCode:    u32
    slowGainCode:     u32
    dbPerBitCode:     u32
    floorCode:        u32
    coarseSnr:        u32
    channelFineSnr:   [MaxFullBandwidthChannels] u32
    channelFastGain:  [MaxFullBandwidthChannels] u32
    couplingFineSnr:  u32
    couplingFastGain: u32
    lfeFineSnr:       u32
    lfeFastGain:      u32
    couplingFastLeak: u32
    couplingSlowLeak: u32
    channelDelta:     [MaxFullBandwidthChannels] DeltaAllocation
    couplingDelta:    DeltaAllocation

    channelBap:  [MaxFullBandwidthChannels, SamplesPerBlock] s32
    couplingBap: [SamplesPerBlock] s32
    lfeBap:      [7] s32
}

// `chbwcod` is defined from 0 through 60; larger six-bit values are reserved.
private const MaxChannelBandwidthCode = 60_u32

// The lowest sample rate has up to six bytes per kbps in a sync frame.
private const MaxAc3FrameBytes = 6 * BitRates[BitRates.count - 1]

#[Swag.ReflectPublic]
private struct Ac3Codec
{
    using base: Codec

    sampleRate:      u32
    channels:        u32
    block:           Ac3Block
    imdct:           [MaxChannels] Imdct
    stereoImdct:     StereoImdct
    surroundImdct:   SurroundImdct
    mantissaGains:   PreparedMantissaGains
    coefficients:    [MaxChannels, SamplesPerBlock] f64
    dither:          DitherGenerator
    packetCopy:      [MaxAc3FrameBytes + MantissaReadPadding] u8
    packetCopyBytes: u64
}

private func ac3RateShift(bsid: u32)->u32 => bsid > 8 and bsid <= 10 ? bsid - 8 : 0

private func parseAc3Bsi(reader: *BitReader)->Ac3Bsi fail
{
    if reader.read(16) != 0x0B77
    {
        fail InvalidFormatError{"AC-3 packet has an invalid sync word"}
    }

    discard reader.read(16)
    var result: #returntype
    result.fscod = reader.read(2)
    let frameSizeCode = reader.read(6)
    if result.fscod >= 3 or frameSizeCode >= 38
    {
        fail InvalidFormatError{"AC-3 packet has a reserved sample-rate or frame-size code"}
    }

    let bitRate = BitRates[frameSizeCode >> 1]
    if not result.fscod
    {
        result.frameSize = 4 * bitRate
    }
    else if result.fscod == 1
    {
        result.frameSize = 2 * ((320 * bitRate) / 147 + (frameSizeCode & 1))
    }
    else
    {
        result.frameSize = 6 * bitRate
    }

    result.bsid = reader.read(5)
    discard reader.read(3)
    if result.bsid > 10
    {
        fail InvalidFormatError{"E-AC-3 packet was sent to the AC-3 decoder"}
    }

    result.acmod   = reader.read(3)
    result.nfchans = FullBandwidthChannels[result.acmod]
    if result.acmod & 1 and result.acmod != 1
    {
        discard reader.read(2)
    }

    if result.acmod & 4
    {
        discard reader.read(2)
    }

    if result.acmod == 2
    {
        discard reader.read(2)
    }

    result.lfeon = reader.readBit() != 0
    discard reader.read(5)
    if reader.readBit()
    {
        discard reader.read(8)
    }

    if reader.readBit()
    {
        discard reader.read(8)
    }

    if reader.readBit()
    {
        reader.skip(7)
    }

    if not result.acmod
    {
        reader.skip(5)
        if reader.readBit()
        {
            reader.skip(8)
        }

        if reader.readBit()
        {
            reader.skip(8)
        }

        if reader.readBit()
        {
            reader.skip(7)
        }
    }

    reader.skip(2)
    if reader.readBit()
    {
        if result.bsid == 6
        {
            reader.skip(14)
        }
        else
        {
            reader.skip(14)
        }
    }

    if reader.readBit()
    {
        if result.bsid == 6
        {
            reader.skip(14)
        }
        else
        {
            reader.skip(14)
        }
    }

    if reader.readBit()
    {
        let additional = reader.read(6) + 1
        reader.skip(cast(u64, additional) * 8)
    }

    if reader.overrun
    {
        fail InvalidFormatError{"AC-3 bit-stream information is truncated"}
    }

    return result
}

// The group code contains three cumulative offsets, each in [-2, 2].
// Coupling can supply a five-bit starting value. Bit 15 distinguishes a valid
// zero tuple from reserved codes and tuples with an out-of-range exponent.
private const Ac3ExponentGroups: [32, 128] u16 = #run
{
    var result: [32, 128] u16
    for base in 32
    {
        for code in 125
        {
            let first  = cast(s32, base) + cast(s32, code / 25) - 2
            let second = first + cast(s32, (code / 5) % 5) - 2
            let third  = second + cast(s32, code % 5) - 2
            if first >= 0 and
               first <= 24 and
               second >= 0 and
               second <= 24 and
               third >= 0 and
               third <= 24
            {
                result[base, code] = cast(u16, first | (second << 5) | (third << 10) | 0x8000)
            }
        }
    }

    return result
}

private func decodeExponentGroups!{GroupSize: u32}(reader: *BitReader, groups, absolute, skip: u32, destination: [*] s32) fail
{
    var previous = cast(s32, absolute)
    var written  = 0_u32
    if skip
    {
        destination[0] = previous
        written        = 1
    }

    for groups
    {
        let code    = reader.read(7)
        let decoded = cast(u32, Ac3ExponentGroups[previous, code])
        if not decoded
        {
            if code >= 125
            {
                fail InvalidFormatError{"AC-3 exponent group has a reserved code"}
            }

            fail InvalidFormatError{"AC-3 exponent is outside its valid range"}
        }

        let first  = cast(s32, decoded & 31)
        let second = cast(s32, (decoded >> 5) & 31)
        previous = cast(s32, (decoded >> 10) & 31)
        if GroupSize == 1
        {
            destination[written]     = first
            destination[written + 1] = second
            destination[written + 2] = previous
        }
        else if GroupSize == 2
        {
            destination[written]     = first
            destination[written + 1] = first
            destination[written + 2] = second
            destination[written + 3] = second
            destination[written + 4] = previous
            destination[written + 5] = previous
        }
        else
        {
            Simd.store(destination + written, Simd.splat(first))
            Simd.store(destination + written + 4, Simd.splat(second))
            Simd.store(destination + written + 8, Simd.splat(previous))
        }

        written += 3 * GroupSize
    }
}

internal func decodeExponents(reader: *BitReader, strategy, groups, absolute, skip: u32, destination: [*] s32) fail
{
    switch strategy
    {
    case 1: try decodeExponentGroups!{1}(reader, groups, absolute, skip, destination)
    case 2: try decodeExponentGroups!{2}(reader, groups, absolute, skip, destination)
    case 3: try decodeExponentGroups!{4}(reader, groups, absolute, skip, destination)
    }
}

private func readDelta(reader: *BitReader, delta: *DeltaAllocation) fail
{
    delta.count = reader.read(2) + 1
    if delta.count > 8
    {
        fail InvalidFormatError{"AC-3 delta allocation has too many segments"}
    }

    for segment in delta.count
    {
        delta.offset[segment] = reader.read(5)
        delta.length[segment] = reader.read(4)
        delta.value[segment]  = reader.read(3)
    }
}

private impl Ac3Codec
{
    mtd resetState()
    {
        Memory.set(ref .block, 0, #sizeof(.block))
        Memory.set(ref .coefficients, 0, #sizeof(.coefficients))
        .stereoImdct.active = false
        .surroundImdct.reset()
        for channel in MaxChannels
        {
            .imdct[channel].reset()
        }

        .dither.state = 0x1234ABCD
    }

    mtd readCoupling(reader: *BitReader, bsi: *const Ac3Bsi) fail
    {
        let block = ref .block
        if reader.readBit()
        {
            block.coupling = reader.readBit() != 0
            if block.coupling
            {
                for channel in bsi.nfchans
                {
                    block.channelCoupled[channel] = reader.readBit() != 0
                }

                if bsi.acmod == 2
                {
                    block.phaseFlagsInUse = reader.readBit() != 0
                }

                block.couplingBegin    = reader.read(4)
                block.couplingEnd      = reader.read(4)
                block.couplingSubbands = 3 + block.couplingEnd - block.couplingBegin
                if block.couplingSubbands > 18
                {
                    fail InvalidFormatError{"AC-3 coupling range is invalid"}
                }

                block.couplingBands       = block.couplingSubbands
                block.couplingBandJoin[0] = false
                var band = 1_u32
                while band < block.couplingSubbands
                {
                    block.couplingBandJoin[band] = reader.readBit() != 0
                    if block.couplingBandJoin[band]
                    {
                        block.couplingBands -= 1
                    }

                    band += 1
                }
            }
            else
            {
                for channel in bsi.nfchans
                {
                    block.channelCoupled[channel] = false
                }
            }
        }

        if not block.coupling
        {
            return
        }

        for channel in bsi.nfchans where block.channelCoupled[channel]
        {
            block.couplingCoordNew[channel] = reader.readBit() != 0
            if block.couplingCoordNew[channel]
            {
                block.couplingMaster[channel] = reader.read(2)
                for band in block.couplingBands
                {
                    block.couplingCoordExp[channel, band]  = reader.read(4)
                    block.couplingCoordMant[channel, band] = reader.read(4)
                }
            }
        }

        if bsi.acmod == 2 and
           block.phaseFlagsInUse and
           (block.couplingCoordNew[0] or block.couplingCoordNew[1])
        {
            for band in block.couplingBands
            {
                block.couplingPhase[band] = reader.readBit() != 0
            }
        }

        // The phase flags above belong to the coordinates of the same block.
        for channel in bsi.nfchans where block.channelCoupled[channel]
        {
            var coordinate: f64
            var coordBand = 0_u32
            for subband in block.couplingSubbands
            {
                if not block.couplingBandJoin[subband]
                {
                    let exponent = block.couplingCoordExp[channel, coordBand]
                    let mantissa = block.couplingCoordMant[channel, coordBand]
                    coordinate = exponent == 15 ? cast(f64, mantissa) / 16.0 : cast(f64, (mantissa + 16)) / 32.0
                    coordinate *= mantissaScale(cast(s32, (exponent + 3 * block.couplingMaster[channel])))
                    if channel == 1 and block.phaseFlagsInUse and block.couplingPhase[coordBand]
                    {
                        coordinate = -coordinate
                    }

                    coordBand += 1
                }

                block.couplingCoord[channel, subband] = coordinate
            }
        }
    }

    mtd readExponents(reader: *BitReader, bsi: *const Ac3Bsi) fail
    {
        let block = ref .block
        if block.coupling
        {
            block.couplingExpStrategy = reader.read(2)
        }

        for channel in bsi.nfchans
        {
            block.channelExpStrategy[channel] = reader.read(2)
        }

        if bsi.lfeon
        {
            block.lfeExpStrategy = reader.readBit()
        }

        for channel in bsi.nfchans where block.channelExpStrategy[channel] != 0 and not block.channelCoupled[channel]
        {
            let bandwidth = reader.read(6)
            if bandwidth > MaxChannelBandwidthCode
            {
                fail InvalidFormatError{"AC-3 channel bandwidth code is reserved"}
            }

            block.channelBandwidth[channel] = bandwidth
        }

        if block.coupling
        {
            block.couplingStart       = cast(s32, block.couplingBegin) * 12 + 37
            block.couplingEndMantissa = cast(s32, (block.couplingEnd + 3)) * 12 + 37
            if block.couplingExpStrategy
            {
                let divisor  = cast(s32, (3 * ExponentGroupSize[block.couplingExpStrategy]))
                let groups   = cast(u32, ((block.couplingEndMantissa - block.couplingStart) / divisor))
                let absolute = reader.read(4) << 1
                try decodeExponents(reader, block.couplingExpStrategy, groups, absolute, 0, ref block.couplingExponents)
            }
        }

        for channel in bsi.nfchans where block.channelExpStrategy[channel] != 0
        {
            block.channelEnd[channel] = block.channelCoupled[channel] ? 37 + cast(s32, (12 * block.couplingBegin)) : 37 + 3 * cast(s32, (block.channelBandwidth[channel] + 12))
            let groupSize = cast(s32, ExponentGroupSize[block.channelExpStrategy[channel]])
            let groups    = cast(u32, ((block.channelEnd[channel] - 1 + 3 * groupSize - 1) / (3 * groupSize)))
            let absolute  = reader.read(4)
            try decodeExponents(reader, block.channelExpStrategy[channel], groups, absolute, 1, ref block.channelExponents[channel, 0])
            discard reader.read(2)
        }

        if bsi.lfeon and block.lfeExpStrategy
        {
            let absolute = reader.read(4)
            try decodeExponents(reader, 1, 2, absolute, 1, ref block.lfeExponents)
        }
    }

    mtd readAllocation(reader: *BitReader, bsi: *const Ac3Bsi, blockIndex: u32, couplingChanged: bool) fail
    {
        let block = ref .block

        // An unchanged allocation is valid only within the current sync frame.
        var refreshAll      = not blockIndex
        var refreshCoupling = couplingChanged
        if reader.readBit()
        {
            refreshAll          = true
            block.slowDecayCode = reader.read(2)
            block.fastDecayCode = reader.read(2)
            block.slowGainCode  = reader.read(2)
            block.dbPerBitCode  = reader.read(2)
            block.floorCode     = reader.read(3)
        }
        else if not blockIndex
        {
            fail InvalidFormatError{"first AC-3 block omits bit-allocation parameters"}
        }

        if reader.readBit()
        {
            refreshAll      = true
            block.coarseSnr = reader.read(6)
            if block.coupling
            {
                block.couplingFineSnr  = reader.read(4)
                block.couplingFastGain = reader.read(3)
            }

            for channel in bsi.nfchans
            {
                block.channelFineSnr[channel]  = reader.read(4)
                block.channelFastGain[channel] = reader.read(3)
            }

            if bsi.lfeon
            {
                block.lfeFineSnr  = reader.read(4)
                block.lfeFastGain = reader.read(3)
            }
        }
        else if not blockIndex
        {
            fail InvalidFormatError{"first AC-3 block omits signal-to-noise offsets"}
        }

        if block.coupling and reader.readBit()
        {
            refreshCoupling        = true
            block.couplingFastLeak = reader.read(3)
            block.couplingSlowLeak = reader.read(3)
        }

        if reader.readBit()
        {
            refreshAll = true
            if block.coupling
            {
                block.couplingDelta.mode = reader.read(2)
            }

            for channel in bsi.nfchans
            {
                block.channelDelta[channel].mode = reader.read(2)
            }

            if block.coupling and block.couplingDelta.mode == 1
            {
                try readDelta(reader, ref block.couplingDelta)
            }

            for channel in bsi.nfchans where block.channelDelta[channel].mode == 1
            {
                try readDelta(reader, ref block.channelDelta[channel])
            }
        }
        else if not blockIndex
        {
            block.couplingDelta.mode = 2
            for channel in bsi.nfchans
            {
                block.channelDelta[channel].mode = 2
            }
        }

        let rateShift = ac3RateShift(bsi.bsid)
        let rateIndex = bsi.fscod + 3 * rateShift
        let slowDecay = SLOW_DECAY[block.slowDecayCode] >> rateShift
        let fastDecay = FAST_DECAY[block.fastDecayCode] >> rateShift
        let slowGain  = SLOW_GAIN[block.slowGainCode]
        let dbKnee    = DB_PER_BIT[block.dbPerBitCode]
        let floor     = FLOOR[block.floorCode]
        for channel in bsi.nfchans where refreshAll or block.channelExpStrategy[channel]
        {
            let delta = ref block.channelDelta[channel]
            try bitAllocation!{false}(rateIndex, 0, block.channelEnd[channel], ref block.channelExponents[channel, 0], FAST_GAIN[block.channelFastGain[channel]], slowGain, fastDecay, slowDecay, dbKnee, floor, ((cast(s32, block.coarseSnr) - 15) * 16 + cast(s32, block.channelFineSnr[channel])) * 4, 0, 0, delta, ref block.channelBap[channel, 0], ref .mantissaGains.channel[channel, 0])
        }

        if block.coupling and (refreshAll or refreshCoupling or block.couplingExpStrategy)
        {
            try bitAllocation!{false}(rateIndex, block.couplingStart, block.couplingEndMantissa, ref block.couplingExponents, FAST_GAIN[block.couplingFastGain], slowGain, fastDecay, slowDecay, dbKnee, floor, ((cast(s32, block.coarseSnr) - 15) * 16 + cast(s32, block.couplingFineSnr)) * 4, cast(s32, (block.couplingFastLeak << 8)) + 768, cast(s32, (block.couplingSlowLeak << 8)) + 768, ref block.couplingDelta, ref block.couplingBap, ref .mantissaGains.coupling)
        }

        if bsi.lfeon and (refreshAll or block.lfeExpStrategy)
        {
            try bitAllocation!{false}(rateIndex, 0, 7, ref block.lfeExponents, FAST_GAIN[block.lfeFastGain], slowGain, fastDecay, slowDecay, dbKnee, floor, ((cast(s32, block.coarseSnr) - 15) * 16 + cast(s32, block.lfeFineSnr)) * 4, 0, 0, null, ref block.lfeBap, ref .mantissaGains.lfe)
        }
    }

    mtd preparePacketBits(packet: [..] const u8)->BitReader
    {
        if not packet.count or packet.count > MaxAc3FrameBytes
        {
            return BitReader.create(packet.buffer, packet.count)
        }

        // Bytes after the logical packet remain zero even when sync sizes change.
        let buffer = cast([*] u8, ref .packetCopy[0])
        Memory.copy(buffer, packet.buffer, packet.count)

        // A frame taken from PCM16 samples comes in little-endian words.
        if packet.count % 2 == 0 and buffer[0] == 0x77 and buffer[1] == 0x0B
        {
            let words = Swag.makeSlice(cast([*] u16, buffer), packet.count / 2)
            for ref word in words
            {
                deref word = Math.byteSwap(deref word)
            }
        }

        if .packetCopyBytes > packet.count
        {
            Memory.set(buffer + packet.count, 0, .packetCopyBytes - packet.count)
        }

        .packetCopyBytes = packet.count
        return BitReader.create(buffer, packet.count)
    }

    mtd readMantissas(reader: *BitReader, bsi: *const Ac3Bsi, coefficients: [*] f64)
    {
        let block  = ref .block
        let copied = reader.data == cast([*] const u8, ref .packetCopy[0])
        if copied and not reader.overrun
        {
            // Reads stay within the padded allocation. The logical limit is
            // checked once at the end of the block, before any PCM is emitted.
            readPreparedMantissas!{false, true}(reader, block, bsi.nfchans, bsi.lfeon, coefficients, ref .mantissaGains, ref .dither)
            reader.overrun = reader.bitPos > reader.size * 8
        }
        else
        {
            readPreparedMantissas!{true, true}(reader, block, bsi.nfchans, bsi.lfeon, coefficients, ref .mantissaGains, ref .dither)
        }

        if bsi.acmod == 2
        {
            applyRematrix(block, coefficients)
        }
    }

    #[Swag.Inline]
    mtd parseBlock(reader: *BitReader, bsi: *const Ac3Bsi, blockIndex: u32, coefficients: [*] f64) fail
    {
        let block = ref .block
        for channel in bsi.nfchans
        {
            block.blockSwitch[channel] = reader.readBit() != 0
        }

        for channel in bsi.nfchans
        {
            block.dither[channel] = reader.readBit() != 0
        }

        if reader.readBit()
        {
            reader.skip(8)
        }

        if not bsi.acmod and reader.readBit()
        {
            reader.skip(8)
        }

        let hadCoupling   = block.coupling
        let previousStart = block.couplingStart
        let previousEnd   = block.couplingEndMantissa
        try .readCoupling(reader, bsi)
        if bsi.acmod == 2 and reader.readBit()
        {
            var rematrixCount = 4_u32
            if block.coupling
            {
                if block.couplingBegin > 2
                {
                    rematrixCount = 4
                }
                else if block.couplingBegin > 0
                {
                    rematrixCount = 3
                }
                else
                {
                    rematrixCount = 2
                }
            }

            block.rematrixCount = rematrixCount
            for band in block.rematrixCount
            {
                block.rematrix[band] = reader.readBit() != 0
            }
        }

        try .readExponents(reader, bsi)
        let couplingChanged = not hadCoupling or
                              previousStart != block.couplingStart or
                              previousEnd != block.couplingEndMantissa
        try .readAllocation(reader, bsi, blockIndex, couplingChanged)
        if reader.readBit()
        {
            let skipBytes = reader.read(9)
            reader.skip(cast(u64, skipBytes) * 8)
        }

        .readMantissas(reader, bsi, coefficients)
        if reader.overrun
        {
            fail InvalidFormatError{"AC-3 audio block is truncated"}
        }
    }

    #[Swag.Inline]
    mtd synthesizeBlock!{T}(bsi: *const Ac3Bsi, blockSwitch: *const ([MaxFullBandwidthChannels] bool), coefficients: [*] const f64, destination: [*] T, channels: u32)
    {
        if channels == 2 and
           not (deref blockSwitch)[0] and
           (bsi.nfchans < 2 or not (deref blockSwitch)[1])
        {
            if bsi.acmod == 2
            {
                .stereoImdct.processFused(ref .imdct, coefficients, destination)
            }
            else
            {
                .stereoImdct.process(ref .imdct, coefficients, destination)
            }

            return
        }

        if channels == MaxChannels
        {
            .surroundImdct.process(ref .imdct, cast(*const ([MaxChannels, SamplesPerBlock] f64), coefficients), blockSwitch, destination)
            return
        }

        switch channels
        {
        case 3: .surroundImdct.processMapped!{3, T}(ref .imdct, coefficients, blockSwitch, bsi.acmod, bsi.nfchans, bsi.lfeon, destination)
            return

        case 4: .surroundImdct.processMapped!{4, T}(ref .imdct, coefficients, blockSwitch, bsi.acmod, bsi.nfchans, bsi.lfeon, destination)
            return

        case 5: .surroundImdct.processMapped!{5, T}(ref .imdct, coefficients, blockSwitch, bsi.acmod, bsi.nfchans, bsi.lfeon, destination)
            return
        }

        .stereoImdct.restore(ref .imdct)
        for channel in channels
        {
            let source     = .sourceChannel(channel, bsi)
            let shortBlock = source < bsi.nfchans and (deref blockSwitch)[source]
            .imdct[source].process(coefficients + source * SamplesPerBlock, shortBlock, destination + channel, channels)
        }
    }

    mtd sourceChannel(destination: u32, bsi: *const Ac3Bsi)->u32 => dolbySourceChannel(destination, bsi.acmod, bsi.nfchans, bsi.lfeon)

    mtd readFrameHeader(reader: *BitReader, packetSize: u64)->Ac3Bsi fail
    {
        let bsi = try parseAc3Bsi(reader)
        if bsi.frameSize != packetSize
        {
            fail InvalidFormatError{"AC-3 packet size does not match its sync-frame header"}
        }

        if (SampleRates[bsi.fscod] >> ac3RateShift(bsi.bsid)) != .sampleRate
        {
            fail InvalidFormatError{"AC-3 packet sample rate differs from its container track"}
        }

        let decodedChannels = bsi.nfchans + (bsi.lfeon ? 1 : 0)
        if decodedChannels != .channels
        {
            fail InvalidFormatError{"AC-3 packet channel layout differs from its container track"}
        }

        return bsi
    }

    mtd decodeFrame!{T}(packet: [..] const u8, destination: [*] T) fail
    {
        var reader = .preparePacketBits(packet)
        let bsi    = try .readFrameHeader(ref reader, packet.count)
        for blockIndex in BlocksPerAc3Frame
        {
            try .parseBlock(ref reader, ref bsi, blockIndex, ref .coefficients[0, 0])
            .synthesizeBlock(ref bsi, ref .block.blockSwitch, ref .coefficients[0, 0], destination + blockIndex * SamplesPerBlock * .channels, .channels)
        }
    }
}

impl IPacketCodec for Ac3Codec
{
    mtd impl canDecode(encoding: SoundFileEncoding)->bool => encoding == .Ac3

    mtd impl initialize(_: [..] const u8, sampleRateHz, channels: u32) fail
    {
        if not sampleRateHz or not channels or channels > MaxChannels
        {
            fail BadParameterError{"AC-3 audio needs one to six channels and a non-zero sample rate"}
        }

        .sampleRate = sampleRateHz
        .channels   = channels
        .resetState()
    }

    mtd impl reset() => .resetState()

    mtd impl decodePacket(target: [..] u8, packet: [..] const u8)->u64 fail
    {
        let destination: [*] void = target.buffer
        let destinationSize = target.count
        let required = cast(u64, BlocksPerAc3Frame) * SamplesPerBlock * .channels * .base.sampleBytes()
        if destinationSize < required
        {
            fail BadParameterError{"AC-3 destination buffer is too small"}
        }

        if .base.writesFloat32()
        {
            try .decodeFrame(packet, cast([*] f32, destination))
        }
        else
        {
            try .decodeFrame(packet, cast([*] s16, destination))
        }

        return required
    }
}

// The packet parser owns dither and bit allocation. The synthesis worker owns
// overlap state and consumes completed batches in input order.
private struct Ac3PreparedFrame
{
    bsi:         Ac3Bsi
    blockSwitch: [BlocksPerAc3Frame, MaxFullBandwidthChannels] bool
}

internal const Ac3PipelineFrames  = BlocksPerAc3Frame * SamplesPerBlock
private const Ac3PipelineCapacity = 16_u64

internal struct Ac3DecodeBatch!{T}
{
    private headers:     [Ac3PipelineCapacity] Ac3PreparedFrame
    private spectra:     Array!{f64}
    private packetLimit: u64
    pcm:                 Array!{T}
    count:               u64
}

internal impl Ac3DecodeBatch
{
    mtd initialize(channels: u32)
    {
        // Keep the maximum batch footprint independent of channel count.
        .packetLimit = Math.min(Ac3PipelineCapacity, 32_u64 / channels)
        let capacity = .packetLimit * Ac3PipelineFrames * channels
        .spectra.reserve(capacity)
        .pcm.reserve(capacity)
    }

    mtd const capacity()->u64 => .packetLimit
}

internal struct Ac3DecodePipeline
{
    private codec: Ac3Codec
}

internal func isNativeAc3Codec(type: *const Swag.TypeInfoStruct)->bool => type == #typeof(Ac3Codec)

internal impl Ac3DecodePipeline
{
    mtd initialize(sampleRate, channels: u32)
    {
        .codec.sampleRate = sampleRate
        .codec.channels   = channels
        .codec.resetState()
    }

    mtd decode!{T}(packet: [..] const u8, output: [*] T) fail
    {
        try .codec.decodeFrame(packet, output)
    }

    mtd prepareFrame!{T, FixedChannels: u32}(batch: *Ac3DecodeBatch!{T}, packet: [..] const u8) fail
    {
        var reader = .codec.preparePacketBits(packet)
        let header = ref batch.headers[batch.count]
        header.bsi = try .codec.readFrameHeader(ref reader, packet.count)
        let channels = FixedChannels ? FixedChannels : .codec.channels
        let spectra  = batch.spectra.storage() + batch.count * Ac3PipelineFrames * channels
        for blockIndex in BlocksPerAc3Frame
        {
            let destination = spectra + blockIndex * channels * SamplesPerBlock
            try .codec.parseBlock(ref reader, ref header.bsi, blockIndex, destination)
            for channel in header.bsi.nfchans
            {
                header.blockSwitch[blockIndex, channel] = .codec.block.blockSwitch[channel]
            }
        }

        batch.count += 1
    }

    mtd prepare!{T}(batch: *Ac3DecodeBatch!{T}, packet: [..] const u8) fail
    {
        if .codec.channels == 2
        {
            try .prepareFrame!{T, 2}(batch, packet)
        }
        else
        {
            try .prepareFrame!{T, 0}(batch, packet)
        }
    }

    mtd synthesizeFrames!{T, FixedChannels: u32}(batch: *Ac3DecodeBatch!{T})
    {
        let channels = FixedChannels ? FixedChannels : .codec.channels
        let spectra  = batch.spectra.storage()
        let pcm      = batch.pcm.storage()
        for packet in batch.count
        {
            let header = ref batch.headers[packet]
            for blockIndex in 0_u64 until BlocksPerAc3Frame
            {
                let offset       = (packet * Ac3PipelineFrames + blockIndex * SamplesPerBlock) * channels
                let coefficients = spectra + offset
                let switches     = cast(*const ([MaxFullBandwidthChannels] bool), ref header.blockSwitch[blockIndex, 0])
                .codec.synthesizeBlock(ref header.bsi, switches, coefficients, pcm + offset, channels)
            }
        }
    }

    mtd synthesize!{T}(batch: *Ac3DecodeBatch!{T})
    {
        if .codec.channels == 2
        {
            .synthesizeFrames!{T, 2}(batch)
        }
        else
        {
            .synthesizeFrames!{T, 0}(batch)
        }
    }
}

// What one sync frame says about the stream it belongs to.
internal struct FrameInfo
{
    frameBytes:  u64
    sampleRate:  u32
    channels:    u32
    speakerMask: u32
    frames:      u32     // Sample frames the frame decodes to.
}

// Returns whether a frame is one of E-AC-3. Its version is at the same place in both formats, and `header` needs six bytes.
internal func isEnhancedFrame(header: [..] const u8)->bool => header[5] >> 3 > 10

// The channels each `acmod` names, before the low frequency effects channel is counted.
internal const AcmodChannels: [8] u32 = [2, 1, 2, 3, 3, 4, 4, 5]

// Reads the shape of one AC-3 sync frame without decoding it, clause 5.3.
internal func ac3FrameInfo(packet: [..] const u8)->FrameInfo fail
{
    const BitRates: [19] u32 = [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 448, 512, 576, 640]
    const Rates:    [3] u32  = [48_000, 44_100, 32_000]

    if packet.count < 7
    {
        fail InvalidFormatError{"AC-3 packet header is truncated"}
    }

    if packet[0] != 0x0B or packet[1] != 0x77
    {
        fail InvalidFormatError{"AC-3 packet has no sync word"}
    }

    let fscod    = cast(u32, (packet[4] >> 6)) & 3
    let sizeCode = cast(u32, packet[4]) & 0x3F
    if fscod >= 3 or sizeCode >= 38
    {
        fail InvalidFormatError{"AC-3 frame states a reserved sampling frequency or size"}
    }

    var result: #returntype
    result.sampleRate = Rates[cast(u64, fscod)] >> ac3RateShift(cast(u32, packet[5] >> 3))
    result.frames     = 1536

    let bitRate = cast(u64, BitRates[cast(u64, sizeCode) >> 1])
    if not fscod
    {
        result.frameBytes = 4 * bitRate
    }
    else if fscod == 1
    {
        result.frameBytes = 2 * ((320 * bitRate) / 147 + cast(u64, (sizeCode & 1)))
    }
    else
    {
        result.frameBytes = 6 * bitRate
    }

    // The channel mode and the low frequency effects flag follow the bit stream identification.
    let acmod = cast(u32, (packet[6] >> 5)) & 7
    var skip  = 3_u32
    if (acmod & 1) != 0 and acmod != 1
    {
        skip += 2
    }

    if (acmod & 4) != 0
    {
        skip += 2
    }

    if acmod == 2
    {
        skip += 2
    }

    let lfe = (cast(u32, packet[6]) >> (7 - skip)) & 1
    result.channels    = AcmodChannels[cast(u64, acmod)] + lfe
    result.speakerMask = dolbySpeakerMask(acmod, lfe != 0)
    return result
}

// Returns the number of sample frames one AC-3 sync frame decodes to.
//
// Every AC-3 frame carries six blocks of 256 samples, so only the sync word needs checking.
public func ac3PacketFrameCount(packet: [..] const u8)->u32 fail
{
    if packet.count < 7
    {
        fail InvalidFormatError{"AC-3 packet header is truncated"}
    }

    if packet[0] != 0x0B or packet[1] != 0x77
    {
        fail InvalidFormatError{"AC-3 packet has no sync word"}
    }

    return 1536
}

#init
{
    initializeDolbyCore()
}

internal func ac3PacketCodec(_: SoundFileEncoding)->PacketCodecDesc => describePacketCodec!{Ac3Codec}(canWriteFloat32: true)
