#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Errors

// FFmpeg/libvpx produced this 96x64, profile-zero key picture as one IVF packet.
#test
{
    let bytes = expect File.readAllBytes(videoFixturePath("vp9-profile0.ivf"))
    Swag.require(bytes.count >= 44)

    let packetSize = cast(u64, bytes[32]) |
                     (cast(u64, bytes[33]) << 8) |
                     (cast(u64, bytes[34]) << 16) |
                     (cast(u64, bytes[35]) << 24)
    Swag.require(packetSize + 44 == bytes.count)

    let packet = bytes.toSlice()[44 until bytes.count]
    let header = expect Vp9.parseKeyFrameHeader(packet)
    Swag.require(header.width == 96 and header.height == 64)
    Swag.require(header.profile == 0 and header.bitDepth == 8)
    Swag.require(header.colorSpace == 0 and not header.fullRange)
    Swag.require(header.subsamplingX and header.subsamplingY and header.showFrame)
}

// A keyframe parser rejects truncated syntax, bad markers, and valid interframe headers distinctly.
#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("vp9-profile0.ivf"))
    let packet = bytes.toSlice()[44 until bytes.count]
    var outcome: Swag.Error

    for count in [0_u64, 1, 5, 8]
    {
        discard catch Vp9.parseKeyFrameHeader(packet[until count]) as outcome
        Swag.require(outcome.value() is InvalidFormatError)
    }

    var malformed: Array!{u8}
    malformed.add(packet)
    malformed[0] &= 0x3F
    discard catch Vp9.parseKeyFrameHeader(malformed.toSlice()) as outcome
    Swag.require(outcome.value() is InvalidFormatError)

    malformed.clear()
    malformed.add(packet)
    malformed[1] ^= 0x80
    discard catch Vp9.parseKeyFrameHeader(malformed.toSlice()) as outcome
    Swag.require(outcome.value() is InvalidFormatError)

    malformed.clear()
    malformed.add(packet)
    malformed[0] ^= 0x04
    discard catch Vp9.parseKeyFrameHeader(malformed.toSlice()) as outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
}
