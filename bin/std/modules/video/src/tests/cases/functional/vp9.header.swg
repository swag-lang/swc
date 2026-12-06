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

// Libvpx emits hidden alt-reference pictures before displayed pictures in IVF superframes.
#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("vp9-profile0-altref.ivf"))
    let packet = expect ivfPacket(bytes.toSlice(), 1)
    let index  = expect Vp9.indexPacket(packet)
    Swag.require(index.frameCount == 2 and index.frameSizes[0] == 1180 and index.frameSizes[1] == 178)

    let hiddenPacket = packet[until index.frameSizes[0]]
    let hidden       = expect Vp9.parseFrameHeader(hiddenPacket)
    Swag.require(hidden.kind == .Inter and not hidden.showFrame)
    Swag.require(not hidden.errorResilient and hidden.refreshFrameFlags == 4)
    Swag.require(hidden.lastReference == 0 and hidden.goldenReference == 1 and hidden.altReference == 2)
    Swag.require(not hidden.lastSignBias and not hidden.goldenSignBias and not hidden.altSignBias)
    Swag.require(hidden.sizeFromReference and hidden.sizeReferenceIndex == 0)
    Swag.require(not hidden.renderSizeExplicit and hidden.width == 0 and hidden.height == 0)

    let shownPacket = packet[index.frameSizes[0] until index.frameSizes[0] + index.frameSizes[1]]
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

// A selected reference is immediately followed by the render size, even if it is the first reference.
#test
{
    const LastSize     = [134_u8, 1, 41, 59, 0, 191, 0, 107]
    const GoldenSize   = [134_u8, 1, 41, 57, 128, 95, 128, 53, 128]
    const AltSize      = [134_u8, 1, 41, 56, 192, 47, 192, 26, 192]
    const ExplicitSize = [134_u8, 1, 41, 56, 0, 119, 128, 67, 192, 47, 192, 26, 192]

    func checkReference(bytes: const [..] u8, slot: u8)
    {
        let header = expect Vp9.parseFrameHeader(bytes)
        Swag.require(header.sizeFromReference and header.sizeReferenceIndex == slot)
        Swag.require(header.renderSizeExplicit and header.renderWidth == 192 and header.renderHeight == 108)
    }

    checkReference(LastSize, 5)
    checkReference(GoldenSize, 2)
    checkReference(AltSize, 7)

    let explicit = expect Vp9.parseFrameHeader(ExplicitSize)
    Swag.require(not explicit.sizeFromReference and explicit.width == 240 and explicit.height == 136)
    Swag.require(explicit.renderSizeExplicit and explicit.renderWidth == 192 and explicit.renderHeight == 108)

    var outcome: Swag.Error
    discard catch Vp9.parseFrameHeader(LastSize[until 7]) as outcome
    Swag.require(outcome.value() is InvalidFormatError)
}

// FFmpeg's vp9_superframe_split reports these packet sizes. FFprobe reports 24 displayed pictures.
#test
{
    const Sizes = [1863_u64, 1180, 178, 234, 222, 265, 244, 268, 167, 214, 235, 136, 192,
                   17, 1153, 141, 295, 262, 260, 283, 254, 290, 255, 229, 212, 17]
    let bytes = expect File.readAllBytes(videoFixturePath("vp9-profile0-altref.ivf"))
    var slots:     Vp9.ReferenceSlots
    var decoded:   u64
    var displayed: u32
    for packetIndex in 24_u64
    {
        let packet = expect ivfPacket(bytes.toSlice(), packetIndex)
        let index  = expect Vp9.indexPacket(packet)
        var offset: u64
        for frame in index.frameCount
        {
            let size = index.frameSizes[frame]
            Swag.require(decoded < Sizes.count and size == Sizes[decoded])
            let header  = expect Vp9.parseFrameHeader(packet[offset until offset + size])
            let picture = expect slots.resolve(&header, decoded)
            Swag.require(picture.decodeIndex == decoded and picture.width == 96 and picture.height == 64)
            Swag.require(picture.renderWidth == 96 and picture.renderHeight == 64)
            slots.refresh(header.refreshFrameFlags, &picture)
            if header.showFrame
            {
                displayed += 1
            }

            offset  += size
            decoded += 1
        }
    }

    Swag.require(decoded == Sizes.count and displayed == 24)
}

// A show-existing picture presents a retained identity and size without refreshing any references.
#test
{
    let bytes        = expect File.readAllBytes(videoFixturePath("vp9-show-existing-synthetic.ivf"))
    let keyPacket    = expect ivfPacket(bytes.toSlice(), 0)
    let repeatPacket = expect ivfPacket(bytes.toSlice(), 1)
    let key          = expect Vp9.parseFrameHeader(keyPacket)
    let repeat       = expect Vp9.parseFrameHeader(repeatPacket)
    var slots:   Vp9.ReferenceSlots
    var outcome: Swag.Error
    discard catch slots.resolve(&repeat, 1) as outcome
    Swag.require(outcome.value() is InvalidFormatError)

    let picture = expect slots.resolve(&key, 0)
    slots.refresh(key.refreshFrameFlags, &picture)
    let shown = expect slots.resolve(&repeat, 1)
    Swag.require(shown.decodeIndex == 0 and shown.width == 96 and shown.height == 64)
    Swag.require(shown.renderWidth == 96 and shown.renderHeight == 64)
}

// A new picture inherits coded dimensions but defaults its render size independently.
#test
{
    var slots: Vp9.ReferenceSlots
    let original = Vp9.ReferencePicture{decodeIndex: 7, width: 96, height: 64, renderWidth: 104, renderHeight: 72}
    slots.refresh(0x20, &original)

    var header = Vp9.ParsedFrameHeader{kind: .Inter, lastReference: 5, goldenReference: 5, altReference: 1,
                                       sizeFromReference: true, sizeReferenceIndex: 5}
    var outcome: Swag.Error
    discard catch slots.resolve(&header, 8) as outcome
    Swag.require(outcome.value() is InvalidFormatError)

    header.altReference = 5
    let current = expect slots.resolve(&header, 8)
    Swag.require(current.decodeIndex == 8 and current.width == 96 and current.height == 64)
    Swag.require(current.renderWidth == 96 and current.renderHeight == 64)

    let repeat = Vp9.ParsedFrameHeader{kind: .ShowExisting, showExistingIndex: 5}
    let shown  = expect slots.resolve(&repeat, 9)
    Swag.require(shown.decodeIndex == 7 and shown.renderWidth == 104 and shown.renderHeight == 72)
}

// A confirmed index describes positive in-bounds frame sizes and leaves padding outside the frames.
#test
{
    const NoStartMarker = [0x82_u8, 0xC0, 1, 0xC1]
    const EmptyFrame    = [0x82_u8, 0xC0, 0, 0xC0]
    const PastPayload   = [0x82_u8, 0xC0, 2, 0xC0]
    const PaddedFrame   = [0x82_u8, 0, 0xC0, 1, 0xC0]
    const LargeFrame    = [0x82_u8, 0xD8, 0, 0, 0, 0x80, 0xD8]
    const AllSlots      = [0x82_u8, 0x82, 0x82, 0x82, 0x82, 0x82, 0x82, 0x82,
                           0xC7, 1, 1, 1, 1, 1, 1, 1, 1, 0xC7]

    let single = expect Vp9.indexPacket(NoStartMarker)
    Swag.require(single.frameCount == 1 and single.frameSizes[0] == NoStartMarker.count)
    let padded = expect Vp9.indexPacket(PaddedFrame)
    Swag.require(padded.frameCount == 1 and padded.frameSizes[0] == 1)
    let full = expect Vp9.indexPacket(AllSlots)
    Swag.require(full.frameCount == 8)
    for size in full.frameSizes
    {
        Swag.require(size == 1)
    }

    func reject(bytes: const [..] u8)
    {
        var outcome: Swag.Error
        discard catch Vp9.indexPacket(bytes) as outcome
        Swag.require(outcome.value() is InvalidFormatError)
    }

    reject(NoStartMarker[until 0])
    reject(EmptyFrame)
    reject(PastPayload)
    reject(LargeFrame)
}

// Extraction preserves the value and cursor for every field width at every byte alignment.
#test
{
    const Bytes    = [0xA7_u8, 0xC5, 0xF0, 0x19, 0x87]
    const BitCount = cast(u64, Bytes.count) * 8
    for start in BitCount + 1
    {
        var expected: u32
        for width in Math.min(32_u64, BitCount - start) + 1
        {
            if width
            {
                let bit = start + width - 1
                expected = (expected << 1) | ((cast(u32, Bytes[bit / 8]) >> (7 - (bit & 7))) & 1)
            }

            var reader = Vp9.BitReader{bytes: Bytes, position: start}
            let value  = expect reader.read(cast(u32, width))
            Swag.require(value == expected and reader.position == start + width)
        }
    }

    var reader = Vp9.BitReader{bytes: Bytes, position: BitCount - 1}
    var outcome: Swag.Error
    discard catch reader.read(2) as outcome
    Swag.require(outcome.value() is InvalidFormatError and reader.position == BitCount - 1)
}
