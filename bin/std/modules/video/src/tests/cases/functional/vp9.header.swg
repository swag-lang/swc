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

// High-bit-depth, non-4:2:0, and RGB profiles retain their keyframe color configuration.
#test
{
    func checkFixture(name: string, profile, bitDepth: u8, subsamplingX, subsamplingY, rgb: bool)
    {
        let bytes = expect File.readAllBytes(videoFixturePath(name))
        Swag.require(bytes.count >= 44)

        let packetSize = cast(u64, bytes[32]) |
                         (cast(u64, bytes[33]) << 8) |
                         (cast(u64, bytes[34]) << 16) |
                         (cast(u64, bytes[35]) << 24)
        Swag.require(packetSize + 44 == bytes.count)

        let packet = bytes.toSlice()[44 until bytes.count]
        let header = expect Vp9.parseKeyFrameHeader(packet)
        Swag.require(header.width == 96 and header.height == 64)
        Swag.require(header.profile == profile and header.bitDepth == bitDepth)
        Swag.require(header.subsamplingX == subsamplingX and header.subsamplingY == subsamplingY)
        Swag.require(header.fullRange == rgb and (header.colorSpace == 7) == rgb)
        Swag.require(header.showFrame)
    }

    const Fixtures = [
        {name: "vp9-profile1-422.ivf", profile: 1_u8, depth: 8_u8, x: true, y: false, rgb: false},
        {name: "vp9-profile1-444.ivf", profile: 1_u8, depth: 8_u8, x: false, y: false, rgb: false},
        {name: "vp9-profile1-rgb.ivf", profile: 1_u8, depth: 8_u8, x: false, y: false, rgb: true},
        {name: "vp9-profile2-420-10.ivf", profile: 2_u8, depth: 10_u8, x: true, y: true, rgb: false},
        {name: "vp9-profile2-420-12.ivf", profile: 2_u8, depth: 12_u8, x: true, y: true, rgb: false},
        {name: "vp9-profile3-422-10.ivf", profile: 3_u8, depth: 10_u8, x: true, y: false, rgb: false},
        {name: "vp9-profile3-444-10.ivf", profile: 3_u8, depth: 10_u8, x: false, y: false, rgb: false},
        {name: "vp9-profile3-422-12.ivf", profile: 3_u8, depth: 12_u8, x: true, y: false, rgb: false},
        {name: "vp9-profile3-444-12.ivf", profile: 3_u8, depth: 12_u8, x: false, y: false, rgb: false},
        {name: "vp9-profile3-rgb-10.ivf", profile: 3_u8, depth: 10_u8, x: false, y: false, rgb: true},
        {name: "vp9-profile3-rgb-12.ivf", profile: 3_u8, depth: 12_u8, x: false, y: false, rgb: true}]

    for fixture in Fixtures
    {
        checkFixture(fixture.name, fixture.profile, fixture.depth,
                     fixture.x, fixture.y, fixture.rgb)
    }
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
