using Core, Core.Errors

private func ac3TestAppendBits(bytes: *Array!{u8}, bitCount: *u64, value: u32, count: u32)
{
    for bit in count
    {
        if not (deref bitCount & 7)
        {
            bytes.add(0)
        }

        let shift = count - bit - 1
        if (value >> shift) & 1
        {
            bytes[deref bitCount >> 3] |= cast(u8, 1_u32 << (7 - cast(u32, deref bitCount & 7)))
        }

        deref bitCount += 1
    }
}

private func ac3TestFrameWithBandwidth(bandwidth, exponentStrategy: u32, invalidDelta: bool, absoluteExponent = 12_u32, groupCode = 62_u32)->Array!{u8}
{
    var frame: Array!{u8}
    var bits = 0_u64
    ac3TestAppendBits(ref frame, ref bits, 0x0B77, 16)     // Sync word.
    ac3TestAppendBits(ref frame, ref bits, 0, 16)          // CRC.
    ac3TestAppendBits(ref frame, ref bits, 0, 2)           // 48 kHz.
    ac3TestAppendBits(ref frame, ref bits, 0, 6)           // 32 kbps, 128-byte frame.
    ac3TestAppendBits(ref frame, ref bits, 8, 5)           // AC-3 bit-stream id.
    ac3TestAppendBits(ref frame, ref bits, 0, 3)           // Bit-stream mode.
    ac3TestAppendBits(ref frame, ref bits, 1, 3)           // Mono.
    ac3TestAppendBits(ref frame, ref bits, 0, 1)           // No LFE.
    ac3TestAppendBits(ref frame, ref bits, 0, 5)           // Dialnorm.
    ac3TestAppendBits(ref frame, ref bits, 0, 1)           // No compression word.
    ac3TestAppendBits(ref frame, ref bits, 0, 1)           // No language code.
    ac3TestAppendBits(ref frame, ref bits, 0, 1)           // No audio production info.
    ac3TestAppendBits(ref frame, ref bits, 0, 2)           // Copyright and original bits.
    ac3TestAppendBits(ref frame, ref bits, 0, 3)           // No extended BSI or additional bytes.

    ac3TestAppendBits(ref frame, ref bits, 0, 1)     // Block switching.
    ac3TestAppendBits(ref frame, ref bits, 0, 1)     // Dither.
    ac3TestAppendBits(ref frame, ref bits, 0, 1)     // No dynamic range word.
    ac3TestAppendBits(ref frame, ref bits, 0, 1)     // No coupling.
    ac3TestAppendBits(ref frame, ref bits, exponentStrategy, 2)
    if exponentStrategy
    {
        ac3TestAppendBits(ref frame, ref bits, bandwidth, 6)
        ac3TestAppendBits(ref frame, ref bits, absoluteExponent, 4)     // Absolute exponent.
        let end    = 37 + 3 * cast(s32, (bandwidth + 12))
        let groups = cast(u32, ((end - 1 + 2) / 3))
        for _ in groups
        {
            ac3TestAppendBits(ref frame, ref bits, groupCode, 7)
        }

        ac3TestAppendBits(ref frame, ref bits, 0, 2)     // Gain range.
    }

    ac3TestAppendBits(ref frame, ref bits, 1, 1)      // First block has allocation parameters.
    ac3TestAppendBits(ref frame, ref bits, 0, 11)     // Allocation parameters.
    ac3TestAppendBits(ref frame, ref bits, 1, 1)      // SNR offsets present.
    ac3TestAppendBits(ref frame, ref bits, 15, 6)     // Coarse SNR: zero bit allocation.
    ac3TestAppendBits(ref frame, ref bits, 0, 7)      // Fine SNR and fast gain.
    ac3TestAppendBits(ref frame, ref bits, invalidDelta ? 1 : 0, 1)
    if invalidDelta
    {
        ac3TestAppendBits(ref frame, ref bits, 1, 2)     // New delta allocation.
        ac3TestAppendBits(ref frame, ref bits, 1, 2)     // Two segments.
        ac3TestAppendBits(ref frame, ref bits, 31, 5)
        ac3TestAppendBits(ref frame, ref bits, 15, 4)
        ac3TestAppendBits(ref frame, ref bits, 0, 3)
        ac3TestAppendBits(ref frame, ref bits, 31, 5)
        ac3TestAppendBits(ref frame, ref bits, 1, 4)
        ac3TestAppendBits(ref frame, ref bits, 0, 3)
    }

    ac3TestAppendBits(ref frame, ref bits, 0, 1)     // No skip field.

    while frame.count < 128
    {
        frame.add(0)
    }

    return frame
}

private func ac3TestPackets(path: string)->Array!{SoundPacket} fail
{
    const BitRates: [19] u32 = [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 448, 512, 576, 640]
    let bytes  = try File.readAllBytes(path)
    var result: #returntype
    var offset = 0_u64
    while offset < bytes.count
    {
        if bytes.count - offset < 5 or bytes[offset] != 0x0B or bytes[offset + 1] != 0x77
        {
            fail InvalidFormatError{"AC-3 test fixture has an invalid sync frame"}
        }

        let fscod    = bytes[offset + 4] >> 6
        let sizeCode = bytes[offset + 4] & 0x3F
        if fscod >= 3 or sizeCode >= 38
        {
            fail InvalidFormatError{"AC-3 test fixture has a reserved frame-size code"}
        }

        let bitRate   = BitRates[sizeCode >> 1]
        let frameSize = fscod == 0 ? 4 * bitRate :
                        fscod == 1 ? 2 * ((320 * bitRate) / 147 + (sizeCode & 1)) :
                        6 * bitRate
        if frameSize > bytes.count - offset
        {
            fail InvalidFormatError{"AC-3 test fixture has a truncated sync frame"}
        }

        result.add(SoundPacket{offset, frameSize, 1536})
        offset += frameSize
    }

    return result
}

private func eac3TestPackets(path: string)->Array!{SoundPacket} fail
{
    let bytes  = try File.readAllBytes(path)
    var result: #returntype
    var offset = 0_u64
    while offset < bytes.count
    {
        if bytes.count - offset < 6 or bytes[offset] != 0x0B or bytes[offset + 1] != 0x77
        {
            fail InvalidFormatError{"E-AC-3 test fixture has an invalid sync frame"}
        }

        let frameSize = 2 * (((cast(u32, bytes[offset + 2]) & 7) << 8) | bytes[offset + 3]) + 2
        let fscod     = bytes[offset + 4] >> 6
        const Blocks: [4] u32 = [1, 2, 3, 6]
        let blockCount = fscod == 3 ? 6 : Blocks[(bytes[offset + 4] >> 4) & 3]
        if frameSize > bytes.count - offset
        {
            fail InvalidFormatError{"E-AC-3 test fixture has a truncated sync frame"}
        }

        result.add(SoundPacket{offset, frameSize, blockCount * 256})
        offset += frameSize
    }

    return result
}

private func dolbyRequireInvalidFile(path: String, bytes: [..] const u8)
{
    discard expect File.writeAllBytes(path.toString(), bytes)
    requireError(try SoundFile.load(path.toString()), InvalidFormatError)
}

private func dolbyRequireDecodeFormatError(path: string, encoding: SoundFileEncoding, frameFrames: u32, bytes: [..] const u8, expectedMessage: string)
{
    discard expect File.writeAllBytes(path, bytes)
    let packets: [1] SoundPacket = [SoundPacket{0, cast(u32, bytes.count), frameFrames}]
    var config:  Array!{u8}
    var sound = expect SoundFile.openPacketStream(path, encoding, 48_000, 1, frameFrames, packets, config.toSlice())
    var error:   Swag.Error
    discard catch sound.decodePcm16(func(_)->bool => true) into error
    Swag.require(error.value() is InvalidFormatError)
    Swag.require(Errors.message(error.value()) == expectedMessage)
}

// A stereo frame whose first block opens a coupling strategy, up to the flag that picks enhanced coupling.
private func eac3TestEnhancedCouplingFrame()->Array!{u8}
{
    var frame: Array!{u8}
    var bits = 0_u64
    ac3TestAppendBits(ref frame, ref bits, 0x0B77, 16)     // Sync word.
    ac3TestAppendBits(ref frame, ref bits, 0, 2)           // Independent substream.
    ac3TestAppendBits(ref frame, ref bits, 0, 3)           // Substream id.
    ac3TestAppendBits(ref frame, ref bits, 255, 11)        // 512-byte frame.
    ac3TestAppendBits(ref frame, ref bits, 0, 2)           // 48 kHz.
    ac3TestAppendBits(ref frame, ref bits, 3, 2)           // Six blocks.
    ac3TestAppendBits(ref frame, ref bits, 2, 3)           // Stereo.
    ac3TestAppendBits(ref frame, ref bits, 0, 1)           // No LFE.
    ac3TestAppendBits(ref frame, ref bits, 16, 5)          // E-AC-3 bit-stream id.
    ac3TestAppendBits(ref frame, ref bits, 0, 5)           // Dialnorm.
    ac3TestAppendBits(ref frame, ref bits, 0, 4)           // No compression, mixing, information or additional data.
    ac3TestAppendBits(ref frame, ref bits, 0, 12)          // Audio-frame flags.
    ac3TestAppendBits(ref frame, ref bits, 1, 1)           // The first block couples its channels.
    ac3TestAppendBits(ref frame, ref bits, 0, 5)           // The others keep its strategy.
    ac3TestAppendBits(ref frame, ref bits, 0, 25)          // Exponent strategies.
    ac3TestAppendBits(ref frame, ref bits, 0, 10)          // SNR offsets.
    ac3TestAppendBits(ref frame, ref bits, 0, 1)           // No block start information.
    ac3TestAppendBits(ref frame, ref bits, 0, 2)           // No dynamic range word or spectral extension.
    ac3TestAppendBits(ref frame, ref bits, 1, 1)           // Enhanced coupling.

    while frame.count < 512
    {
        frame.add(0)
    }

    return frame
}

private func eac3TestChannelBandwidthFrame(bandwidth: u32, invalidDelta: bool)->Array!{u8}
{
    var frame: Array!{u8}
    var bits = 0_u64
    ac3TestAppendBits(ref frame, ref bits, 0x0B77, 16)     // Sync word.
    ac3TestAppendBits(ref frame, ref bits, 0, 2)           // Independent substream.
    ac3TestAppendBits(ref frame, ref bits, 0, 3)           // Substream id.
    ac3TestAppendBits(ref frame, ref bits, 255, 11)        // 512-byte frame.
    ac3TestAppendBits(ref frame, ref bits, 0, 2)           // 48 kHz.
    ac3TestAppendBits(ref frame, ref bits, 3, 2)           // Six blocks.
    ac3TestAppendBits(ref frame, ref bits, 1, 3)           // Mono.
    ac3TestAppendBits(ref frame, ref bits, 0, 1)           // No LFE.
    ac3TestAppendBits(ref frame, ref bits, 16, 5)          // E-AC-3 bit-stream id.
    ac3TestAppendBits(ref frame, ref bits, 0, 5)           // Dialnorm.
    ac3TestAppendBits(ref frame, ref bits, 0, 1)           // No compression word.
    ac3TestAppendBits(ref frame, ref bits, 0, 1)           // No mixing metadata.
    ac3TestAppendBits(ref frame, ref bits, 0, 1)           // No information metadata.
    ac3TestAppendBits(ref frame, ref bits, 0, 1)           // No additional BSI bytes.

    ac3TestAppendBits(ref frame, ref bits, 1, 1)     // Six-block exponent strategy.
    ac3TestAppendBits(ref frame, ref bits, 0, 1)     // No adaptive hybrid transform.
    ac3TestAppendBits(ref frame, ref bits, 0, 2)     // SNR strategy zero.
    ac3TestAppendBits(ref frame, ref bits, 0, 1)     // No transient pre-noise processing.
    ac3TestAppendBits(ref frame, ref bits, 1, 1)     // Read per-block block-switch flags.
    ac3TestAppendBits(ref frame, ref bits, 1, 1)     // Read per-block dither flags.
    ac3TestAppendBits(ref frame, ref bits, 0, 1)     // Reuse allocation defaults.
    ac3TestAppendBits(ref frame, ref bits, 0, 1)     // No fast gain codes.
    ac3TestAppendBits(ref frame, ref bits, invalidDelta ? 1 : 0, 1)
    ac3TestAppendBits(ref frame, ref bits, 0, 1)     // No skipped data.
    ac3TestAppendBits(ref frame, ref bits, 0, 1)     // No spectral-extension attenuation.
    for block in 6
    {
        ac3TestAppendBits(ref frame, ref bits, block == 0 ? 1 : 0, 2)
    }     // Decode exponents in block zero only.
    ac3TestAppendBits(ref frame, ref bits, 0, 5)      // Converter strategy.
    ac3TestAppendBits(ref frame, ref bits, 15, 6)     // Zero bit-allocation SNR offset.
    ac3TestAppendBits(ref frame, ref bits, 0, 4)      // Fine SNR.
    ac3TestAppendBits(ref frame, ref bits, 0, 1)      // No block start information.

    for block in 6
    {
        ac3TestAppendBits(ref frame, ref bits, 0, 1)     // No block switching.
        ac3TestAppendBits(ref frame, ref bits, 0, 1)     // No dither.
        ac3TestAppendBits(ref frame, ref bits, 0, 1)     // No dynamic range word.
        ac3TestAppendBits(ref frame, ref bits, 0, 1)     // Keep spectral extension off.
        if not block
        {
            ac3TestAppendBits(ref frame, ref bits, bandwidth, 6)
            ac3TestAppendBits(ref frame, ref bits, 24, 4)     // Minimize mantissas if validation is missing.
            let end    = 37 + 3 * cast(s32, (bandwidth + 12))
            let groups = cast(u32, ((end + 1) / 3))
            for _ in groups
            {
                ac3TestAppendBits(ref frame, ref bits, 62, 7)
            }     // Keep each exponent unchanged.
            ac3TestAppendBits(ref frame, ref bits, 0, 2)     // Gain range.
        }

        ac3TestAppendBits(ref frame, ref bits, 0, 1)     // No block start information.
        if invalidDelta
        {
            ac3TestAppendBits(ref frame, ref bits, block == 0 ? 1 : 0, 1)
            if not block
            {
                ac3TestAppendBits(ref frame, ref bits, 1, 2)     // New delta allocation.
                ac3TestAppendBits(ref frame, ref bits, 1, 3)     // Two segments.
                ac3TestAppendBits(ref frame, ref bits, 31, 5)
                ac3TestAppendBits(ref frame, ref bits, 15, 4)
                ac3TestAppendBits(ref frame, ref bits, 0, 3)
                ac3TestAppendBits(ref frame, ref bits, 31, 5)
                ac3TestAppendBits(ref frame, ref bits, 1, 4)
                ac3TestAppendBits(ref frame, ref bits, 0, 3)
            }
        }
    }

    while frame.count < 512
    {
        frame.add(0)
    }

    return frame
}

// A first AC-3 block cannot reuse channel exponents before any packet state exists.
#test
{
    let path = audioTempPath("dolby-first-exponent-reuse", "ac3")
    defer discard catch File.delete(path)
    let frame = ac3TestFrameWithBandwidth(0, 0, false)
    dolbyRequireDecodeFormatError(path,
                                  .Ac3,
                                  1536,
                                  frame.toSlice(),
                                  "Dolby bit-allocation range is invalid")
}

// Delta segments that extend past the active band range fail before indexing the mask table.
#test
{
    let ac3Path = audioTempPath("dolby-delta-ac3", "ac3")
    defer discard catch File.delete(ac3Path)
    let ac3Frame = ac3TestFrameWithBandwidth(0, 1, true)
    dolbyRequireDecodeFormatError(ac3Path,
                                  .Ac3,
                                  1536,
                                  ac3Frame.toSlice(),
                                  "Dolby delta allocation segment exceeds the channel bands")

    let eac3Path = audioTempPath("dolby-delta-eac3", "eac3")
    defer discard catch File.delete(eac3Path)
    let eac3Frame = eac3TestChannelBandwidthFrame(0, true)
    dolbyRequireDecodeFormatError(eac3Path,
                                  .Eac3,
                                  1536,
                                  eac3Frame.toSlice(),
                                  "Dolby delta allocation segment exceeds the channel bands")
}

// Loads `whole` followed by the start of another frame, which is left out of the sound.
private func dolbyRequireCutTail(path: String, whole, tail: [..] const u8)
{
    expect File.writeAllBytes(path, whole)
    let reference = expect SoundFile.load(path)

    var bytes: Array!{u8}
    bytes.add(whole)
    bytes.add(tail)
    expect File.writeAllBytes(path, bytes.toSlice())
    let sound = expect SoundFile.load(path)
    Swag.require(sound.isIncomplete() and not reference.isIncomplete())
    Swag.require(sound.packetCount() == reference.packetCount())
}

// Elementary stream indexing leaves a cut frame out and rejects midstream shape changes for both codecs.
#test
{
    let sourcePath = audioGetTestFixturePath("ac3-5.1-48000.ac3")
    let testPath   = audioTempPath("dolby-truncated-ac3", "ac3")
    defer discard catch File.delete(testPath)
    let fixture = expect File.readAllBytes(sourcePath)

    let frame = ac3TestFrameWithBandwidth(0, 1, false)
    dolbyRequireCutTail(testPath, fixture.toSlice(), [0x0B_u8, 0x77, 0])
    dolbyRequireCutTail(testPath, fixture.toSlice(), Swag.makeSlice(ref frame[0], 8))

    var changedShape = fixture
    let packets      = expect ac3TestPackets(sourcePath)
    changedShape[packets[1].sourceOffset + 6] = 0x20
    dolbyRequireInvalidFile(testPath, changedShape.toSlice())
}

#test
{
    let sourcePath = audioGetTestFixturePath("eac3-5.1-48000.eac3")
    let testPath   = audioTempPath("dolby-truncated-eac3", "eac3")
    defer discard catch File.delete(testPath)
    let fixture = expect File.readAllBytes(sourcePath)

    let frame = eac3TestChannelBandwidthFrame(0, false)
    dolbyRequireCutTail(testPath, fixture.toSlice(), [0x0B_u8, 0x77, 0])
    dolbyRequireCutTail(testPath, fixture.toSlice(), Swag.makeSlice(ref frame[0], 8))

    var changedShape = fixture
    let packets      = expect eac3TestPackets(sourcePath)
    let secondHeader = packets[1].sourceOffset + 4
    changedShape[secondHeader] = (changedShape[secondHeader] & 0xF1) | 0x02
    dolbyRequireInvalidFile(testPath, changedShape.toSlice())
}

// Dolby 2/1 audio uses the back-center speaker position rather than front-center.
#test
{
    var ac3Frame: [128] u8
    ac3Frame[0] = 0x0B
    ac3Frame[1] = 0x77
    ac3Frame[6] = 0x80     // acmod 4 (2/1), without LFE.
    let ac3Path = audioTempPath("dolby-acmod4", "ac3")
    defer discard catch File.delete(ac3Path)
    discard expect File.writeAllBytes(ac3Path, ac3Frame)

    var ac3 = expect SoundFile.load(ac3Path)
    Swag.require(ac3.numChannels() == 3 and ac3.speakerChannelMask() == 0x0103)

    var eac3Frame: [128] u8
    eac3Frame[0] = 0x0B
    eac3Frame[1] = 0x77
    eac3Frame[3] = 63
    eac3Frame[4] = 0x08     // acmod 4 (2/1), without LFE.
    eac3Frame[5] = 0x80     // E-AC-3 bit-stream id.
    let eac3Path = audioTempPath("dolby-acmod4", "eac3")
    defer discard catch File.delete(eac3Path)
    discard expect File.writeAllBytes(eac3Path, eac3Frame)

    var eac3 = expect SoundFile.load(eac3Path)
    Swag.require(eac3.numChannels() == 3 and eac3.speakerChannelMask() == 0x0103)
}

// E-AC-3 rejects frames too short to contain the seven-byte mandatory BSI header.
#test
{
    for frameSizeCode in [0_u8, 2]     // Declare two bytes, then six bytes.
    {
        var frame: [8] u8
        frame[0] = 0x0B
        frame[1] = 0x77
        frame[3] = frameSizeCode
        frame[5] = 0x80     // E-AC-3 bit-stream id.

        let path = audioTempPath("dolby-short-eac3", "eac3")
        defer discard catch File.delete(path)
        discard expect File.writeAllBytes(path, frame)

        requireError(try SoundFile.load(path.toString()), InvalidFormatError)
    }
}

// The reserved reduced E-AC-3 sample-rate index is rejected by the reader.
#test
{
    var frame: [8] u8
    frame[0] = 0x0B
    frame[1] = 0x77
    frame[3] = 3        // Eight-byte frame, enough to reach the sampling-rate fields.
    frame[4] = 0xF0     // fscod 3, reserved fscod2 3.
    frame[5] = 0x80     // E-AC-3 bit-stream id.

    let path = audioTempPath("dolby-eac3-rate", "eac3")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, frame)

    requireError(try SoundFile.load(path.toString()), InvalidFormatError)
}

// Reduced-rate E-AC-3 maps each accepted rate to its corresponding core allocation row.
#test
{
    const ReducedRates: [3] u32 = [24_000, 22_050, 16_000]
    for reduced in ReducedRates.count
    {
        var packet: [8] u8
        packet[0] = 0x0B
        packet[1] = 0x77
        packet[3] = 3     // Eight-byte sync frame.
        packet[4] = cast(u8, 0xC4 | (reduced << 4))     // fscod 3 and fscod2.

        let header = Swag.makeSlice(ref packet[0], packet.count)
        let info   = expect Dolby.eac3FrameInfo(header)
        let fscod  = cast(u32, packet[4] >> 6)
        let fscod2 = cast(u32, (packet[4] >> 4) & 3)
        Swag.require(info.sampleRate == ReducedRates[reduced])
        Swag.require(Dolby.eac3BitAllocationFscod(fscod, fscod2) == reduced)
    }
}

// E-AC-3 channel bandwidth codes above 60 are rejected before exponent arrays are filled.
#test
{
    let path = audioTempPath("dolby-bandwidth-eac3", "eac3")
    defer discard catch File.delete(path)

    for bandwidth in [61_u32, 62, 63]
    {
        let frame = eac3TestChannelBandwidthFrame(bandwidth, false)
        discard expect File.writeAllBytes(path, frame.toSlice())

        var packets: [1] SoundPacket = [SoundPacket{0, cast(u32, frame.count), 1536}]
        var config:  Array!{u8}
        var sound = expect SoundFile.openPacketStream(path.toString(),
                                                      .Eac3,
                                                      48_000,
                                                      1,
                                                      1536,
                                                      Swag.makeSlice(ref packets[0], packets.count),
                                                      config.toSlice())
        requireError(try sound.decodePcm16(func(_)->bool => true), InvalidFormatError, "E-AC-3 channel bandwidth code is reserved")
    }
}

// Reserved AC-3 bandwidth codes must fail before their exponent groups exceed the 256-bin arrays.
#test
{
    let path = audioTempPath("dolby-bandwidth", "ac3")
    defer discard catch File.delete(path.toString())

    for bandwidth in [62_u32, 63]
    {
        let bytes = ac3TestFrameWithBandwidth(bandwidth, 1, false)
        expect File.writeAllBytes(path.toString(), bytes.toSlice())
        var packets: Array!{SoundPacket}
        packets.add(SoundPacket{0, 128, 1536})
        var config: Array!{u8}
        var sound = expect SoundFile.openPacketStream(path.toString(), .Ac3, 48_000, 1, 1536, packets.toSlice(), config.toSlice())
        requireError(try sound.decodePcm16(func(_)->bool => true), InvalidFormatError)
    }
}

// The exponent-group decoder rejects reserved fields and out-of-range cumulative exponents.
#test
{
    let path = audioTempPath("dolby-exponent", "ac3")
    defer discard catch File.delete(path.toString())

    for code in 125 until 128
    {
        let bytes = ac3TestFrameWithBandwidth(0, 1, false, 12, cast(u32, code))
        dolbyRequireDecodeFormatError(path.toString(), .Ac3, 1536, bytes.toSlice(), "AC-3 exponent group has a reserved code")
    }

    // The first two offsets are zero, and only the third takes the exponent below zero.
    let underflow = ac3TestFrameWithBandwidth(0, 1, false, 0, 60)
    dolbyRequireDecodeFormatError(path.toString(), .Ac3, 1536, underflow.toSlice(), "AC-3 exponent is outside its valid range")

    // Repeated +2 offsets cross the upper limit in the second group.
    let overflow = ac3TestFrameWithBandwidth(0, 1, false, 15, 124)
    dolbyRequireDecodeFormatError(path.toString(), .Ac3, 1536, overflow.toSlice(), "AC-3 exponent is outside its valid range")
}

// The native AC-3 path decodes complete sync frames, preserves all 5.1 channels, and reorders
// AC-3's L,C,R,Ls,Rs,LFE bit-stream layout to the WAVE L,R,C,LFE,BL,BR speaker order.
#test
{
    let path    = audioGetTestFixturePath("ac3-5.1-48000.ac3")
    let packets = expect ac3TestPackets(path)
    var config: Array!{u8}
    var sound   = expect SoundFile.openPacketStream(path,
                                                    .Ac3,
                                                    48_000,
                                                    6,
                                                    packets.count * 1536,
                                                    packets.toSlice(),
                                                    config.toSlice())
    Swag.require(sound.packetCount() == 16 and sound.speakerChannelMask() == 0x3F)

    discard expect createNoSoundEngine()
    defer destroyEngine()
    let voice = expect audioCreatePcm16Voice(ref sound)
    defer voice.destroy()
    let decoded = expect voice.readBuffer()

    // The streaming buffer targets 100 ms. Three complete 32 ms AC-3 sync frames fit.
    Swag.require(decoded.size == 3 * 1536 * 6 * #sizeof(s16))
    let samples = cast([*] const s16, unwrap decoded.buffer)
    const Frequencies: [6] f64 = [300, 400, 500, 600, 700, 800]
    for channel in 6
    {
        let wanted = audioTonePower(samples, 2048, 2048, 6, channel, Frequencies[channel])
        let other  = audioTonePower(samples, 2048, 2048, 6, channel, Frequencies[(channel + 1) % 6])
        Swag.require(wanted > 8.0 * other)
    }
}

// Stereo E-AC-3 exercises standard coupling, phase flags, and rematrixing. Those fields are
// absent from the 5.1 tone fixture but common in two-channel film tracks.
#test
{
    let path    = audioGetTestFixturePath("eac3-stereo-48000.eac3")
    let packets = expect eac3TestPackets(path)
    var config: Array!{u8}
    var sound   = expect SoundFile.openPacketStream(path,
                                                    .Eac3,
                                                    48_000,
                                                    2,
                                                    packets.count * 1536,
                                                    packets.toSlice(),
                                                    config.toSlice())

    discard expect createNoSoundEngine()
    defer destroyEngine()
    let voice = expect audioCreatePcm16Voice(ref sound)
    defer voice.destroy()
    let decoded = expect voice.readBuffer()
    Swag.require(decoded.size == 3 * 1536 * 2 * #sizeof(s16))
    let samples = cast([*] const s16, unwrap decoded.buffer)
    Swag.require(audioTonePower(samples, 2048, 2048, 2, 0, 440) > 8.0 * audioTonePower(samples, 2048, 2048, 2, 0, 660))
    Swag.require(audioTonePower(samples, 2048, 2048, 2, 1, 660) > 8.0 * audioTonePower(samples, 2048, 2048, 2, 1, 440))
}

private func decodeDolbyFixture(fixture: string, encoding: SoundFileEncoding, rate, channels: u32, packets = 3_u64)->Array!{s16}
{
    let sound = expect SoundFile.load(audioGetTestFixturePath(fixture).toString(), preloadData: false)
    Swag.require(sound.sampleEncoding() == encoding and sound.numChannels() == channels)
    Swag.require(sound.sampleRateHz() == rate and sound.packetCount() == packets)
    Swag.require(sound.sampleFrameCount() == packets * 1536)
    var samples: #returntype
    expect sound.decodePcm16(func|ref samples|(part)
    {
        samples.add(part)
        return true
    })
    Swag.require(samples.count == sound.sampleFrameCount() * channels)
    return samples
}

private func requireDolbyPcmRms(samples: [..] const s16, fixture: string, tolerance: f64)
{
    let reference = expect File.readAllBytes(audioGetTestFixturePath(fixture).toString())
    Swag.require(reference.count == samples.count * #sizeof(s16))
    let wanted = cast([*] const s16, reference.storage())
    var energy = 0.0_f64
    for index in samples.count
    {
        let difference = cast(f64, samples[index]) - cast(f64, wanted[index])
        energy += difference * difference
    }

    // The reference decoder uses a different zero-mantissa dither sequence, which an
    // attack at a low rate makes audible: 3.0 and quad open on one.
    Swag.require(Math.sqrt(energy / cast(f64, samples.count)) < tolerance * 32_768.0)
}

// AC-3 and E-AC-3 5.0 exercise layout-dependent paired synthesis and the odd final channel.
#test
{
    let ac3  = decodeDolbyFixture("ac3-5.0-48000.ac3", .Ac3, 48_000, 5)
    let eac3 = decodeDolbyFixture("eac3-5.0-48000.eac3", .Eac3, 48_000, 5)
    requireDolbyPcmRms(ac3.toSlice(), "ac3-5.0-48000.pcm", 0.0002)
    requireDolbyPcmRms(eac3.toSlice(), "eac3-5.0-48000.pcm", 0.0001)

    const Frequencies: [5] f64 = [167, 199, 241, 313, 337]
    for channel in 5
    {
        let wanted = audioTonePower(ac3.storage(), 512, 2048, 5, channel, Frequencies[channel])
        let other  = audioTonePower(ac3.storage(), 512, 2048, 5, channel, Frequencies[(channel + 1) % 5])
        Swag.require(wanted > 8.0 * other)

        let eac3Wanted = audioTonePower(eac3.storage(), 512, 2048, 5, channel, Frequencies[channel])
        let eac3Other  = audioTonePower(eac3.storage(), 512, 2048, 5, channel, Frequencies[(channel + 1) % 5])
        Swag.require(eac3Wanted > 8.0 * eac3Other)
    }
}

// AC-3 3.0 and quad cover the remaining center/surround channel-mode routes with
// independent tones in each WAVE channel, checked against FFmpeg's PCM reference.
#test
{
    let threeSound    = expect SoundFile.load(audioGetTestFixturePath("ac3-3.0-48000.ac3").toString(), preloadData: false)
    let quadSound     = expect SoundFile.load(audioGetTestFixturePath("ac3-quad-48000.ac3").toString(), preloadData: false)
    let threeOneSound = expect SoundFile.load(audioGetTestFixturePath("ac3-3.1-48000.ac3").toString(), preloadData: false)
    Swag.require(threeSound.sampleEncoding() == .Ac3 and
                 threeSound.numChannels() == 3 and
                 threeSound.speakerChannelMask() == 0x7)
    Swag.require(quadSound.sampleEncoding() == .Ac3 and
                 quadSound.numChannels() == 4 and
                 quadSound.speakerChannelMask() == 0x0603)
    Swag.require(threeOneSound.sampleEncoding() == .Ac3 and
                 threeOneSound.numChannels() == 4 and
                 threeOneSound.speakerChannelMask() == 0x0107)

    let three    = decodeDolbyFixture("ac3-3.0-48000.ac3", .Ac3, 48_000, 3)
    let quad     = decodeDolbyFixture("ac3-quad-48000.ac3", .Ac3, 48_000, 4)
    let threeOne = decodeDolbyFixture("ac3-3.1-48000.ac3", .Ac3, 48_000, 4)
    requireDolbyPcmRms(three.toSlice(), "ac3-3.0-48000.pcm", 0.002)
    requireDolbyPcmRms(quad.toSlice(), "ac3-quad-48000.pcm", 0.005)
    requireDolbyPcmRms(threeOne.toSlice(), "ac3-3.1-48000.pcm", 0.0001)

    const ThreeFrequencies: [3] f64 = [167, 199, 241]     // FL, FR, FC.
    for channel in ThreeFrequencies.count
    {
        let wanted = audioTonePower(three.storage(), 512, 2048, 3, channel, ThreeFrequencies[channel])
        for other in ThreeFrequencies.count where other != channel
        {
            let unrelated = audioTonePower(three.storage(), 512, 2048, 3, channel, ThreeFrequencies[other])
            Swag.require(wanted > 8.0 * unrelated)
        }
    }

    const QuadFrequencies: [4] f64 = [167, 199, 241, 51]     // FL, FR, SL, SR.
    for channel in QuadFrequencies.count
    {
        let wanted = audioTonePower(quad.storage(), 512, 2048, 4, channel, QuadFrequencies[channel])
        for other in QuadFrequencies.count where other != channel
        {
            let unrelated = audioTonePower(quad.storage(), 512, 2048, 4, channel, QuadFrequencies[other])
            Swag.require(wanted > 8.0 * unrelated)
        }
    }

    const ThreeOneFrequencies: [4] f64 = [167, 199, 241, 337]     // FL, FR, FC, BC.
    for channel in ThreeOneFrequencies.count
    {
        let wanted = audioTonePower(threeOne.storage(), 512, 2048, 4, channel, ThreeOneFrequencies[channel])
        for other in ThreeOneFrequencies.count where other != channel
        {
            let unrelated = audioTonePower(threeOne.storage(), 512, 2048, 4, channel, ThreeOneFrequencies[other])
            Swag.require(wanted > 8.0 * unrelated)
        }
    }
}

// AC-3 bitstream identifiers 9 and 10 use half and quarter rates. Both the
// packet duration and bit allocation have to follow the declared rate.
#test
{
    for rate in [12_000_u32, 22_050, 24_000]
    {
        let channels  = rate == 22_050 ? 2_u32 : 1
        let layout    = channels == 2 ? "stereo" : "mono"
        let fixture   = Format.toString("ac3-%-%", layout, rate)
        let stream    = Format.toString("%.ac3", fixture.toString())
        let reference = Format.toString("%.pcm", fixture.toString())
        let samples   = decodeDolbyFixture(stream.toString(), .Ac3, rate, channels, 4)
        requireDolbyPcmRms(samples.toSlice(), reference.toString(), 0.0003)
    }
}

// Independent mono frames exercise the 32 kHz bit allocation table and overlap across packets.
#test
{
    let samples = decodeDolbyFixture("eac3-mono-32000.eac3", .Eac3, 32_000, 1)
    requireDolbyPcmRms(samples.toSlice(), "eac3-mono-32000.pcm", 0.0001)
}

// E-AC-3 sync frames may carry one, two, three, or six audio blocks. Exercise every
// duration in one continuous decode so the overlap from each frame reaches its successor.
#test
{
    const BlockCounts: [5] u32 = [6, 1, 2, 3, 6]
    const SamplesPerBlock      = 256
    let path  = audioGetTestFixturePath("eac3-mixed-blocks-48000.eac3")
    let sound = expect SoundFile.load(path.toString(), preloadData: false)
    Swag.require(sound.sampleEncoding() == .Eac3 and sound.sampleRateHz() == 48_000 and sound.numChannels() == 1)
    Swag.require(sound.packetCount() == BlockCounts.count)

    var expectedFrames = 0_u64
    for index in BlockCounts.count
    {
        let packet       = expect sound.packet(index)
        let packetFrames = cast(u64, BlockCounts[index]) * SamplesPerBlock
        Swag.require(packet.sampleFrameCount == packetFrames)
        expectedFrames += packetFrames
    }

    Swag.require(expectedFrames == 18 * SamplesPerBlock and sound.sampleFrameCount() == expectedFrames)
    var decoded: Array!{s16}
    expect sound.decodePcm16(func|ref decoded|(part: [..] const s16)->bool
    {
        decoded.add(part)
        return true
    })
    Swag.require(decoded.count == expectedFrames)
    requireDolbyPcmRms(decoded.toSlice(), "eac3-mixed-blocks-48000.pcm", 0.0001)

    // Check neighborhoods on both sides of each duration change against the continuous
    // FFmpeg decode; a frame-count-only check would miss a lost or stale IMDCT overlap.
    let reference = expect File.readAllBytes(audioGetTestFixturePath("eac3-mixed-blocks-48000.pcm").toString())
    Swag.require(reference.count == expectedFrames * #sizeof(s16))
    let wanted   = cast([*] const s16, reference.storage())
    var boundary = cast(u64, BlockCounts[0]) * SamplesPerBlock
    for index in 1 until BlockCounts.count
    {
        let first  = boundary - 64
        let end    = boundary + 64
        var energy = 0.0_f64
        for sample in first until end
        {
            let difference = cast(f64, decoded[sample]) - cast(f64, wanted[sample])
            energy += difference * difference
        }

        Swag.require(Math.sqrt(energy / 128.0) < 0.02 * 32_768.0)
        boundary += cast(u64, BlockCounts[index]) * SamplesPerBlock
    }
}

// Reduced-rate E-AC-3 uses six blocks per frame and selects the rate through fscod2.
#test
{
    let samples   = decodeDolbyFixture("eac3-mono-24000.eac3", .Eac3, 24_000, 1)
    let tone      = audioTonePower(samples.storage(), 512, 2048, 1, 0, 168.5, 24_000.0)
    let unrelated = audioTonePower(samples.storage(), 512, 2048, 1, 0, 275.0, 24_000.0)
    Swag.require(tone > 8.0 * unrelated and tone > 1_000_000.0)
}

// The independent E-AC-3 path decodes the common six-block, standard-coupling profile and
// preserves the same 5.1 WAVE channel order as the AC-3 path.
#test
{
    let path    = audioGetTestFixturePath("eac3-5.1-48000.eac3")
    let packets = expect eac3TestPackets(path)
    var config: Array!{u8}
    var sound   = expect SoundFile.openPacketStream(path,
                                                    .Eac3,
                                                    48_000,
                                                    6,
                                                    packets.count * 1536,
                                                    packets.toSlice(),
                                                    config.toSlice())
    Swag.require(sound.packetCount() == 16 and sound.speakerChannelMask() == 0x3F)

    discard expect createNoSoundEngine()
    defer destroyEngine()
    let voice = expect audioCreatePcm16Voice(ref sound)
    defer voice.destroy()
    let decoded = expect voice.readBuffer()
    Swag.require(decoded.size == 3 * 1536 * 6 * #sizeof(s16))
    let samples = cast([*] const s16, unwrap decoded.buffer)
    const Frequencies: [6] f64 = [300, 400, 500, 600, 700, 800]
    for channel in 6
    {
        let wanted = audioTonePower(samples, 2048, 2048, 6, channel, Frequencies[channel])
        let other  = audioTonePower(samples, 2048, 2048, 6, channel, Frequencies[(channel + 1) % 6])
        Swag.require(wanted > 8.0 * other)
    }
}

// Three synthetic frames each, decoded by FFmpeg. The first AC-3 one opens on short windows in both
// channels, and the second couples them with phase flags and rematrixing in its first block. The E-AC-3
// ones carry mixing metadata and the hybrid transform, with coupling or with an attenuated spectral
// extension that blends no noise.
#test
{
    for name in ["ac3-switched-48000", "ac3-phase-48000", "eac3-hybrid-48000", "eac3-spectral-48000"]
    {
        let enhanced  = name[0] == 'e'
        let fixture   = Format.toString(enhanced ? "%.eac3" : "%.ac3", name)
        let reference = Format.toString("%.pcm", name)
        let samples   = decodeDolbyFixture(fixture.toString(), enhanced ? .Eac3 : .Ac3, 48_000, 2)
        requireDolbyPcmRms(samples.toSlice(), reference.toString(), 0.0001)
    }
}

// A stream that needs enhanced coupling is refused when it opens, with the name of the tool.
#test
{
    let path = audioTempPath("dolby-enhanced-coupling", "eac3")
    defer discard catch File.delete(path)
    let frame = eac3TestEnhancedCouplingFrame()
    expect File.writeAllBytes(path, frame.toSlice())
    requireError(try SoundFile.load(path), UnsupportedFormatError, "E-AC-3 enhanced coupling is not supported")
}

// A recording can start inside a frame: the sound opens on the first complete one.
#test
{
    for extension in ["ac3", "eac3"]
    {
        let source = audioGetTestFixturePath(Format.toString("%-5.1-48000.%", extension, extension).toString())
        let bytes  = expect File.readAllBytes(source)
        let whole  = expect SoundFile.load(source)
        let first  = expect whole.packet(0)
        let path   = audioTempPath("dolby-late-start", extension)
        defer discard catch File.delete(path)
        expect File.writeAllBytes(path, bytes.toSlice()[first.byteSize / 3 until])

        let sound  = expect SoundFile.load(path)
        let packet = expect sound.packet(0)
        Swag.require(sound.packetCount() == whole.packetCount() - 1)
        Swag.require(packet.sourceOffset == first.byteSize - first.byteSize / 3)
    }
}

// A dependent substream without a place in the sound of its core, and the substreams of other programs, stay
// out of the sound. The core can be AC-3 even in an `.eac3` file.
#test
{
    let coreBytes   = expect File.readAllBytes(audioGetTestFixturePath("ac3-switched-48000.ac3"))
    let core        = expect SoundFile.load(audioGetTestFixturePath("ac3-switched-48000.ac3"))
    let secondBytes = expect File.readAllBytes(audioGetTestFixturePath("eac3-hybrid-48000.eac3"))
    let second      = expect SoundFile.load(audioGetTestFixturePath("eac3-hybrid-48000.eac3"))
    let path        = audioTempPath("dolby-substreams", "eac3")
    defer discard catch File.delete(path)

    for substream in [0x40_u8, 0x08]     // Dependent, then the second program.
    {
        var bytes: Array!{u8}
        for index in core.packetCount()
        {
            let main = expect core.packet(index)
            let side = expect second.packet(index)
            bytes.add(coreBytes.toSlice()[main.sourceOffset until main.sourceOffset + main.byteSize])
            let at = bytes.count
            bytes.add(secondBytes.toSlice()[side.sourceOffset until side.sourceOffset + side.byteSize])
            bytes[at + 2] |= substream
            bytes[at + 4] = (bytes[at + 4] & 0x3F) | (substream == 0x40 ? 0x80_u8 : 0)     // Another rate.
        }

        expect File.writeAllBytes(path, bytes.toSlice())
        let sound = expect SoundFile.load(path)
        Swag.require(sound.sampleEncoding() == .Ac3 and sound.packetCount() == core.packetCount())
        Swag.require(sound.numChannels() == 2 and not sound.isIncomplete())
    }
}

// Dolby Digital Plus 7.1: a dependent quad substream replaces the surround channels of an AC-3 5.1 core and
// adds the back ones. A packet whose substream is damaged or missing keeps the sound of the core.
#test
{
    const FrameValues = 1536 * 8
    let samples = decodeDolbyFixture("eac3-7.1-48000.eac3", .Eac3, 48_000, 8)
    requireDolbyPcmRms(samples.toSlice(), "eac3-7.1-48000.pcm", 0.0002)

    let whole = expect SoundFile.load(audioGetTestFixturePath("eac3-7.1-48000.eac3"))
    let bytes = expect File.readAllBytes(audioGetTestFixturePath("eac3-7.1-48000.eac3"))
    let path  = audioTempPath("dolby-layers", "eac3")
    defer discard catch File.delete(path)
    Swag.require((expect whole.packet(1)).byteSize == 1536 + 768)
    for isCut in [false, true]
    {
        const LayerAt = 1536 + 768 + 1536
        var changed: Array!{u8}
        changed.add(bytes.toSlice())
        if isCut
        {
            changed.remove(LayerAt, 768)
        }
        else
        {
            Memory.set(changed.storage() + LayerAt + 9, 0xFF, 768 - 9)
        }

        expect File.writeAllBytes(path, changed.toSlice())
        let sound = expect SoundFile.load(path)
        Swag.require(sound.numChannels() == 8 and sound.packetCount() == 3)
        var actual: Array!{s16}
        actual.resize(3 * FrameValues)
        expect sound.decodePcm16(0, actual.toSlice())
        Swag.require(Slice.equals(actual.toSlice()[until FrameValues], samples.toSlice()[until FrameValues]))
        for frame in 1536 until 2 * 1536
        {
            for channel in 8
            {
                let value = actual[frame * 8 + channel]
                if channel == 4 or channel == 5
                {
                    Swag.require(not value)
                }
                else if channel < 4
                {
                    Swag.require(value == samples[frame * 8 + channel])
                }
            }
        }

        // The surround channels of the core, at 550 and 660 Hz.
        for channel in 2
        {
            let side   = 6 + channel
            let wanted = audioTonePower(actual.storage(), 2048, 1024, 8, side, 550.0 + 110.0 * cast(f64, channel))
            let other  = audioTonePower(actual.storage(), 2048, 1024, 8, side, 1100.0 + 220.0 * cast(f64, channel))
            Swag.require(wanted > 8.0 * other)
        }
    }

    // A container can count channels that its packets do not have, or not count the ones they add.
    let packets = whole.packets.toSlice()
    let named   = expect SoundFile.openPacketStream(audioGetTestFixturePath("eac3-7.1-48000.eac3"), .Eac3, 48_000, 6, 3 * 1536, packets, [])
    Swag.require(named.numChannels() == 8 and named.waveSpeakerMask == whole.waveSpeakerMask)
    let core = expect SoundFile.openPacketStream(audioGetTestFixturePath("eac3-5.1-48000.eac3"), .Eac3, 48_000, 8, 1536, [SoundPacket{0, 1536, 1536}], [])
    Swag.require(core.numChannels() == 6)
}

// An `.ac3` file opens on its own, and the index it builds is the one this suite builds by hand.
#test
{
    let path   = audioGetTestFixturePath("ac3-5.1-48000.ac3")
    let wanted = expect ac3TestPackets(path)
    var sound  = expect SoundFile.load(path.toString())

    Swag.require(sound.sampleEncoding() == .Ac3)
    Swag.require(sound.sampleRateHz() == 48_000 and sound.numChannels() == 6)
    Swag.require(sound.packetCount() == wanted.count)
    for index in wanted.count
    {
        let got = expect sound.packet(index)
        Swag.require(got.sourceOffset == wanted[index].sourceOffset)
        Swag.require(got.byteSize == wanted[index].byteSize)
        Swag.require(got.sampleFrameCount == wanted[index].sampleFrameCount)
    }
}

// The same for `.eac3`, whose frames state their own length and block count.
#test
{
    let path   = audioGetTestFixturePath("eac3-5.1-48000.eac3")
    let wanted = expect eac3TestPackets(path)
    var sound  = expect SoundFile.load(path.toString())

    Swag.require(sound.sampleEncoding() == .Eac3)
    Swag.require(sound.sampleRateHz() == 48_000 and sound.numChannels() == 6)
    Swag.require(sound.packetCount() == wanted.count)
    for index in wanted.count
    {
        let got = expect sound.packet(index)
        Swag.require(got.sourceOffset == wanted[index].sourceOffset)
        Swag.require(got.byteSize == wanted[index].byteSize)
        Swag.require(got.sampleFrameCount == wanted[index].sampleFrameCount)
    }

    var stereo = expect SoundFile.load(audioGetTestFixturePath("eac3-stereo-48000.eac3").toString())
    Swag.require(stereo.numChannels() == 2 and stereo.sampleRateHz() == 48_000)
}

// Mixed window sequences preserve the overlap when switching synthesis precision.
#test
{
    for fused in [false, true]
    {
        var baseline, mixed:  [6] Dolby.Imdct
        var stereo:           Dolby.StereoImdct
        var spectrum:         [6] Dolby.Spectrum
        var expected, actual: [512] s16

        for block in 8
        {
            let shortBlock = block == 2 or block == 3 or block == 6
            for channel in 2
            {
                for bin in 256
                {
                    let centered = cast(s32, ((bin * 13 + channel * 53 + block * 17) & 63)) - 32
                    spectrum[channel][bin] = cast(f64, centered) / 16_384.0
                }

                baseline[channel].process(spectrum[channel], shortBlock, expected[channel to], 2)
            }

            if shortBlock
            {
                stereo.restore(ref mixed)
                for channel in 2
                {
                    mixed[channel].process(spectrum[channel], true, actual[channel to], 2)
                }
            }
            else
            {
                if fused
                {
                    stereo.processFused(ref mixed, spectrum, actual)
                }
                else
                {
                    stereo.process(ref mixed, spectrum, actual)
                }
            }

            for sample in actual.count
            {
                Swag.require(Math.abs(cast(s32, expected[sample]) - cast(s32, actual[sample])) <= 1)
            }
        }
    }
}

// Paired 5.1 synthesis writes PCM in speaker order and retains independent window history.
#test
{
    const StreamChannel: [6] u32 = [0, 2, 1, 5, 3, 4]
    var baseline, mixed:  [6] Dolby.Imdct
    var surround:         Dolby.SurroundImdct
    var spectrum:         [6] Dolby.Spectrum
    var expected, actual: [6 * 256] s16

    for block in 8
    {
        var shortWindow: [5] bool
        for output in 6
        {
            let source   = StreamChannel[output]
            let useShort = source < shortWindow.count and (source + block * 2) % 7 == 5
            if source < shortWindow.count
            {
                shortWindow[source] = useShort
            }

            for bin in 256
            {
                let centered = cast(s32, ((bin * 13 + source * 53 + block * 17) & 63)) - 32
                spectrum[source][bin] = cast(f64, centered) / 16_384.0
            }

            baseline[source].process(spectrum[source], useShort, expected[output to], 6)
        }

        surround.process(ref mixed, spectrum, ref shortWindow, actual)

        for sample in actual.count
        {
            Swag.require(Math.abs(cast(s32, expected[sample]) - cast(s32, actual[sample])) <= 1)
        }
    }
}

// Guarded Dolby reads zero-pad partial fields and report the physical end of the packet.
#test
{
    var bytes: [7] u8 = [0xB5, 0x29, 0xF0, 0x16, 0x43, 0x87, 0xFE]
    for size in 8
    {
        let end = size * 8
        for start in end + 9
        {
            for width in 17
            {
                var unsigned = Dolby.BitReader.create(bytes, size)
                var signed   = Dolby.BitReader.create(bytes, size)
                unsigned.skip(start)
                signed.skip(start)

                var wanted = 0_u32
                for bit in width
                {
                    let position = start + bit
                    wanted <<= 1
                    if position < end
                    {
                        wanted |= (cast(u32, bytes[position >> 3]) >> cast(u32, 7 - (position & 7))) & 1
                    }
                }

                var wantedSigned = cast(s32, wanted)
                if width and (wanted & (1_u32 << cast(u32, width - 1)))
                {
                    wantedSigned -= cast(s32, 1_u32 << cast(u32, width))
                }

                Swag.require(unsigned.read(cast(u32, width)) == wanted)
                Swag.require(signed.readSigned(cast(u32, width)) == wantedSigned)
                Swag.require(unsigned.overrun == (start + width > end))
                Swag.require(signed.overrun == (start + width > end))

                if width == 1
                {
                    var flag = Dolby.BitReader.create(bytes, size)
                    flag.skip(start)
                    Swag.require(flag.readBit() == wanted)
                    Swag.require(flag.overrun == (start >= end))
                }
            }
        }
    }
}

// A mantissa that has bits can have the value zero, which is no place for dither. Only the last bin of
// this coupling subband has no bits.
#test
{
    var bytes: [32] u8 = [0x6B, 0x5A, 0xD0]     // Four groups of three zeros on three levels.
    var reader         = Dolby.BitReader.create(bytes, bytes.count)
    var block: Dolby.Ac3Block
    var gains: Dolby.PreparedMantissaGains
    block.coupling            = true
    block.channelCoupled[0]   = true
    block.dither[0]           = true
    block.couplingStart       = 37
    block.couplingSubbands    = 1
    block.couplingCoord[0, 0] = 1
    for bin in 12
    {
        block.couplingBap[bin] = bin < 11 ? 1 : 0
        gains.coupling[bin]    = 1
    }

    var noise = Dolby.DitherGenerator{1}
    var coefficients: [1] Dolby.Spectrum
    Dolby.readPreparedMantissas!{true, true}(ref reader, ref block, 1, false, coefficients, ref gains, ref noise)
    for bin in 37 until 48
    {
        Swag.require(coefficients[0][bin] == 0)
    }

    Swag.require(coefficients[0][48] != 0)
}

// The hybrid transform makes the dither of its coefficients louder: at exponent zero, a uniform value
// between -0.707 and 0.707 has an energy of 1/6, and each block gets the energy of six of them.
#test
{
    var bytes:      [16] u8
    var reader = Dolby.BitReader.create(bytes, bytes.count)
    var allocation: [Dolby.SamplesPerBlock] s32
    var gains:      [Dolby.SamplesPerBlock] f64
    for bin in gains.count
    {
        gains[bin] = Dolby.PreparedMantissaGain[0]
    }

    var noise = Dolby.DitherGenerator{1}
    var spectra: Dolby.HybridSpectra
    Dolby.readHybridSpectra(ref reader, allocation, gains, gains.count, ref noise, ref spectra)
    for block in 6
    {
        var energy = 0.0_f64
        for bin in gains.count
        {
            energy += spectra[block, bin] * spectra[block, bin]
        }

        energy /= cast(f64, gains.count)
        Swag.require(energy > 0.8 and energy < 1.2)
    }
}

// A coupling range that ends before it begins is refused.
#test
{
    var frame: Array!{u8}
    var bits = 0_u64
    ac3TestAppendBits(ref frame, ref bits, 0x0B77, 16)     // Sync word.
    ac3TestAppendBits(ref frame, ref bits, 0, 24)          // CRC, 48 kHz and a 128-byte frame.
    ac3TestAppendBits(ref frame, ref bits, 8, 5)           // AC-3 bit-stream id.
    ac3TestAppendBits(ref frame, ref bits, 0, 3)           // Bit-stream mode.
    ac3TestAppendBits(ref frame, ref bits, 2, 3)           // Stereo.
    ac3TestAppendBits(ref frame, ref bits, 0, 16)          // The other fields of the header, all absent.
    ac3TestAppendBits(ref frame, ref bits, 0, 5)           // Block switching, dither, and no dynamic range word.
    ac3TestAppendBits(ref frame, ref bits, 0b11, 2)        // A coupling strategy that couples.
    ac3TestAppendBits(ref frame, ref bits, 0b110, 3)       // Both channels, without phase flags.
    ac3TestAppendBits(ref frame, ref bits, 15, 4)          // First coupled subband.
    ac3TestAppendBits(ref frame, ref bits, 3, 4)           // Last coupled subband.
    while frame.count < 128
    {
        frame.add(0)
    }

    let path = audioTempPath("dolby-coupling-range", "ac3")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, frame.toSlice())
    let sound = expect SoundFile.load(path)
    requireError(try sound.decodePcm16(func(_: [..] const s16)->bool => true), InvalidFormatError, "AC-3 coupling range is invalid")
}
