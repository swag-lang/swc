#global private

using Core, Core.Errors

// The reference windows hold 8192 frames of FFmpeg's decode, from the first frame of the ninth packet.
const WindowStart = 16_384_u64
const Tolerance   = 2

func reference(name: string)->Array!{s16}
{
    let bytes = expect File.readAllBytes(audioGetTestFixturePath(name))
    var result: Array!{s16}
    result.add(cast([*] const s16, unwrap bytes.buffer)[until bytes.count / #sizeof(s16)])
    return result
}

func requireReference(fileName, referenceName: string, encoding: SoundFileEncoding, sampleRate: u32)
{
    let sound = expect SoundFile.load(audioGetTestFixturePath(fileName))
    Swag.require(sound.encoding == encoding and sound.numChannels() == 2)
    Swag.require(sound.sampleRateHz() == sampleRate and sound.sampleFrameCount() == 24 * 2048)

    let window = reference(referenceName)
    let whole  = expect audioDecodeSoundPcm16(ref sound)
    for sample, index in window
    {
        Swag.require(Math.abs(cast(s32, whole[WindowStart * 2 + index]) - cast(s32, sample)) <= Tolerance)
    }

    // A seek starts at an earlier packet that describes the ones after it. The noise that the
    // decoder adds is not the one of a decode from the start, which leaves a small difference.
    for first in [WindowStart, 20_000_u64, 22_000]
    {
        var played: Array!{s16}
        played.resize(4096)
        expect sound.decodePcm16(first, played.toSlice())
        var error, power: f64
        for sample, index in played
        {
            let expected = cast(f64, window[(first - WindowStart) * 2 + index])
            error += (sample - expected) * (sample - expected)
            power += expected * expected
        }

        Swag.require(error < power / 400)
    }
}

// Band replication of two channels, and parametric stereo in both of its band layouts.
#test
{
    requireReference("he-aac-v1-stereo-44100.aac", "he-aac-v1-stereo-44100.pcm", .AacLc, 44_100)
    requireReference("he-aac-v2-20-32000.aac", "he-aac-v2-20-32000.pcm", .AacLc, 32_000)
    requireReference("he-aac-v2-34-48000.aac", "he-aac-v2-34-48000.pcm", .AacLc, 48_000)
    requireReference("he-aac-v2-20-32000.latm", "he-aac-v2-20-32000.pcm", .AacLatm, 32_000)
}

func requireFormat(config: [..] const u8, expected: AacFormat)
{
    var unread: ByteSource
    let format = expect aacFormat(config, ref unread, [])
    Swag.require(format.coreSampleRate == expected.coreSampleRate and format.coreChannels == expected.coreChannels)
    Swag.require(format.sampleRate == expected.sampleRate and format.channels == expected.channels)
    Swag.require(format.packetFrames == expected.packetFrames)
    Swag.require(format.usesBandReplication == expected.usesBandReplication)
}

// A configuration states the tools in front of the core one, behind it, or says they are absent.
#test
{
    requireFormat([0x13, 0x90], {22_050, 2, 22_050, 2, 1024, false})
    requireFormat([0x2B, 0x92, 0x08, 0x00], {22_050, 2, 44_100, 2, 2048, true})
    requireFormat([0x29, 0x91, 0x88, 0x00], {48_000, 2, 48_000, 2, 1024, true})
    requireFormat([0xEC, 0x0A, 0x88, 0x00], {16_000, 1, 32_000, 2, 2048, true})
    requireFormat([0x14, 0x08, 0x56, 0xE5, 0xAD, 0x48, 0x80], {16_000, 1, 32_000, 2, 2048, true})
    requireFormat([0x14, 0x08, 0x56, 0xE5, 0x00], {16_000, 1, 16_000, 1, 1024, false})
}

// Damaged parameters fail or decode to something, and never leave the decoder's memory.
#test
{
    const HeaderBytes = 7_u64
    for name in ["he-aac-v1-stereo-44100.aac", "he-aac-v2-34-48000.aac"]
    {
        let source = expect File.readAllBytes(audioGetTestFixturePath(name))
        for pass in 24_u32
        {
            var bytes: Array!{u8}
            bytes.add(source.toSlice())
            var state = 0x9E37_79B9_u32 * #wrap (pass + 1)
            var at    = 0_u64
            while at + HeaderBytes < bytes.count
            {
                let size = cast(u64, bytes[at + 3] & 3) << 11 |
                           cast(u64, bytes[at + 4]) << 3 |
                           bytes[at + 5] >> 5
                state = state * #wrap 1_664_525 + #wrap 1_013_904_223

                // The parameters are in the second half of the packet.
                let place = size / 2 + (state >> 16) % (size - size / 2)
                if place >= HeaderBytes
                {
                    bytes[at + place] ^= cast(u8, 1 << ((state >> 8) & 7))
                }

                at += size
            }

            let path = audioTempPath("heaac-damaged", "aac")
            defer discard catch File.delete(path)
            expect File.writeAllBytes(path, bytes.toSlice())
            let sound = catch SoundFile.load(path) orelse {}
            if sound.sampleFrameCount()
            {
                discard catch audioDecodeSoundPcm16(ref sound)
            }
        }
    }
}
