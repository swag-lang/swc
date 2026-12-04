#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Errors

func ivfPacket(bytes: const [..] u8, packetIndex: u64)->const [..] u8 fail
{
    var offset = 32_u64
    for packetIndex
    {
        if offset + 12 > bytes.count
        {
            fail InvalidFormatError{"truncated IVF packet header"}
        }

        let length = cast(u64, bytes[offset]) |
                     (cast(u64, bytes[offset + 1]) << 8) |
                     (cast(u64, bytes[offset + 2]) << 16) |
                     (cast(u64, bytes[offset + 3]) << 24)
        if length > bytes.count - offset - 12
        {
            fail InvalidFormatError{"truncated IVF packet"}
        }

        offset += 12 + length
    }

    if offset + 12 > bytes.count
    {
        fail InvalidFormatError{"truncated IVF packet header"}
    }

    let length = cast(u64, bytes[offset]) |
                 (cast(u64, bytes[offset + 1]) << 8) |
                 (cast(u64, bytes[offset + 2]) << 16) |
                 (cast(u64, bytes[offset + 3]) << 24)
    if length > bytes.count - offset - 12
    {
        fail InvalidFormatError{"truncated IVF packet"}
    }

    return bytes[offset + 12 until offset + 12 + length]
}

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
        {name: "vp9-profile1-422.ivf",    profile: 1_u8, depth: 8_u8,  x: true,  y: false, rgb: false},
        {name: "vp9-profile1-444.ivf",    profile: 1_u8, depth: 8_u8,  x: false, y: false, rgb: false},
        {name: "vp9-profile1-rgb.ivf",    profile: 1_u8, depth: 8_u8,  x: false, y: false, rgb: true},
        {name: "vp9-profile2-420-10.ivf", profile: 2_u8, depth: 10_u8, x: true,  y: true,  rgb: false},
        {name: "vp9-profile2-420-12.ivf", profile: 2_u8, depth: 12_u8, x: true,  y: true,  rgb: false},
        {name: "vp9-profile3-422-10.ivf", profile: 3_u8, depth: 10_u8, x: true,  y: false, rgb: false},
        {name: "vp9-profile3-444-10.ivf", profile: 3_u8, depth: 10_u8, x: false, y: false, rgb: false},
        {name: "vp9-profile3-422-12.ivf", profile: 3_u8, depth: 12_u8, x: true,  y: false, rgb: false},
        {name: "vp9-profile3-444-12.ivf", profile: 3_u8, depth: 12_u8, x: false, y: false, rgb: false},
        {name: "vp9-profile3-rgb-10.ivf", profile: 3_u8, depth: 10_u8, x: false, y: false, rgb: true},
        {name: "vp9-profile3-rgb-12.ivf", profile: 3_u8, depth: 12_u8, x: false, y: false, rgb: true}]

    for fixture in Fixtures
    {
        checkFixture(fixture.name, fixture.profile, fixture.depth, fixture.x, fixture.y, fixture.rgb)
    }
}

// Libvpx emits hidden alt-reference pictures inside IVF superframes; the frame header retains
// reference slots and display metadata without resolving or reconstructing those references.
#test
{
    let bytes        = expect File.readAllBytes(videoFixturePath("vp9-profile0-altref.ivf"))
    let hiddenPacket = expect ivfPacket(bytes.toSlice(), 1)
    let hidden       = expect Vp9.parseFrameHeader(hiddenPacket)
    Swag.require(hidden.kind == .Inter and not hidden.showFrame)
    Swag.require(not hidden.errorResilient and hidden.refreshFrameFlags == 4)
    Swag.require(hidden.lastReference == 0 and hidden.goldenReference == 1 and hidden.altReference == 2)
    Swag.require(not hidden.lastSignBias and not hidden.goldenSignBias and not hidden.altSignBias)
    Swag.require(hidden.sizeFromReference and hidden.sizeReferenceIndex == 0)
    Swag.require(not hidden.renderSizeExplicit and hidden.width == 0 and hidden.height == 0)

    let shownPacket = expect ivfPacket(bytes.toSlice(), 2)
    let shown       = expect Vp9.parseFrameHeader(shownPacket)
    Swag.require(shown.kind == .Inter and shown.showFrame)
    Swag.require(shown.refreshFrameFlags == 1 and shown.sizeFromReference)
    Swag.require(shown.sizeReferenceIndex == 0 and not shown.renderSizeExplicit)

    var outcome: Swag.Error
    discard catch Vp9.parseKeyFrameHeader(hiddenPacket) as outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
}

// FFmpeg decodes the synthesized show-existing packet as a second presentation of reference slot 0.
#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("vp9-show-existing-synthetic.ivf"))
    let packet = expect ivfPacket(bytes.toSlice(), 1)
    let header = expect Vp9.parseFrameHeader(packet)
    Swag.require(header.kind == .ShowExisting and header.showFrame)
    Swag.require(header.showExistingIndex == 0 and header.refreshFrameFlags == 0)
    Swag.require(header.width == 0 and header.height == 0)

    var outcome: Swag.Error
    discard catch Vp9.parseKeyFrameHeader(packet) as outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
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
