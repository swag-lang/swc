#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Errors

func ivfPacket(bytes: [..] const u8, packetIndex: u64)->[..] const u8 fail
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

        let layout     = expect Vp9.parseKeyFrameLayout(packet)
        let compressed = packet[layout.compressedOffset until layout.compressedOffset + layout.compressedSize]
        discard expect Vp9.readKeyProbabilityUpdates(compressed, layout.quantization.lossless)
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
    discard catch Vp9.parseKeyFrameHeader(hiddenPacket) into outcome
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
    discard catch Vp9.parseKeyFrameHeader(packet) into outcome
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
        discard catch Vp9.parseKeyFrameHeader(packet[until count]) into outcome
        Swag.require(outcome.value() is InvalidFormatError)
    }

    var malformed: Array!{u8}
    malformed.add(packet)
    malformed[0] &= 0x3F
    discard catch Vp9.parseKeyFrameHeader(malformed.toSlice()) into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    malformed.clear()
    malformed.add(packet)
    malformed[1] ^= 0x80
    discard catch Vp9.parseKeyFrameHeader(malformed.toSlice()) into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    malformed.clear()
    malformed.add(packet)
    malformed[0] ^= 0x04
    discard catch Vp9.parseKeyFrameHeader(malformed.toSlice()) into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
}

// A selected reference is immediately followed by the render size, even if it is the first reference.
#test
{
    const LastSize     = [134_u8, 1, 41, 59, 0, 191, 0, 107]
    const GoldenSize   = [134_u8, 1, 41, 57, 128, 95, 128, 53, 128]
    const AltSize      = [134_u8, 1, 41, 56, 192, 47, 192, 26, 192]
    const ExplicitSize = [134_u8, 1, 41, 56, 0, 119, 128, 67, 192, 47, 192, 26, 192]

    func checkReference(bytes: [..] const u8, slot: u8)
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
    discard catch Vp9.parseFrameHeader(LastSize[until 7]) into outcome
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
            let picture = expect slots.resolve(ref header, decoded)
            Swag.require(picture.decodeIndex == decoded and picture.width == 96 and picture.height == 64)
            Swag.require(picture.renderWidth == 96 and picture.renderHeight == 64)
            slots.refresh(header.refreshFrameFlags, ref picture)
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
    discard catch slots.resolve(ref repeat, 1) into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    let picture = expect slots.resolve(ref key, 0)
    slots.refresh(key.refreshFrameFlags, ref picture)
    let shown = expect slots.resolve(ref repeat, 1)
    Swag.require(shown.decodeIndex == 0 and shown.width == 96 and shown.height == 64)
    Swag.require(shown.renderWidth == 96 and shown.renderHeight == 64)
}

// A new picture inherits coded dimensions but defaults its render size independently.
#test
{
    var slots: Vp9.ReferenceSlots
    let original = Vp9.ReferencePicture{decodeIndex: 7, width: 96, height: 64, renderWidth: 104, renderHeight: 72}
    slots.refresh(0x20, ref original)

    var header = Vp9.ParsedFrameHeader{kind: .Inter, lastReference: 5, goldenReference: 5, altReference: 1,
                                       sizeFromReference: true, sizeReferenceIndex: 5}
    var outcome: Swag.Error
    discard catch slots.resolve(ref header, 8) into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    header.altReference = 5
    let current = expect slots.resolve(ref header, 8)
    Swag.require(current.decodeIndex == 8 and current.width == 96 and current.height == 64)
    Swag.require(current.renderWidth == 96 and current.renderHeight == 64)

    let repeat = Vp9.ParsedFrameHeader{kind: .ShowExisting, showExistingIndex: 5}
    let shown  = expect slots.resolve(ref repeat, 9)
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

    func reject(bytes: [..] const u8)
    {
        var outcome: Swag.Error
        discard catch Vp9.indexPacket(bytes) into outcome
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
    discard catch reader.read(2) into outcome
    Swag.require(outcome.value() is InvalidFormatError and reader.position == BitCount - 1)
}

// FFmpeg traces the lossless key layout through its 112-byte compressed header.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 0)
    let layout = expect Vp9.parseKeyFrameLayout(packet)
    Swag.require(layout.header.width == 96 and layout.header.height == 64)
    Swag.require(layout.refreshFrameContext and layout.frameParallel and layout.frameContextIndex == 0)
    Swag.require(layout.loopFilter.level == 0 and
                 layout.loopFilter.sharpness == 0 and
                 layout.loopFilter.deltaEnabled)
    Swag.require(layout.loopFilter.refDeltas == [1_s8, 0, -1, -1])
    Swag.require(layout.quantization.lossless and not layout.segmentation.enabled)
    Swag.require(layout.tileColumns == 1 and layout.tileRows == 1)
    Swag.require(layout.compressedOffset == 18 and layout.compressedSize == 112)

    let updates      = expect Vp9.readKeyProbabilityUpdates(packet[18 until 130], lossless: true)
    let coefficients = Swag.makeSlice(cast([*] const u8, updates.coefficient.buffer), #sizeof(updates.coefficient))
    Swag.require(updates.transformMode == 0 and updates.skip == [0_u8, 0, 0])
    Swag.require(Hash.Crc32.compute(coefficients) == 0x46E31013)

    var cursor = layout.tileCursor()
    let tile   = expect cursor.next(packet)
    Swag.require(tile.offset == 130 and tile.size == 2375 and cursor.remaining == 0)
    Swag.require(Hash.Crc32.compute(packet[tile.offset until tile.offset + tile.size]) == 0xEEC13875)
}

// A lossy key picture exercises probability changes, segmentation and a 2x2 tile grid.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-four-tiles.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 0)
    let layout = expect Vp9.parseKeyFrameLayout(packet)
    Swag.require(layout.header.width == 512 and layout.header.height == 192)
    Swag.require(layout.loopFilter.level == 2 and
                 layout.quantization.baseIndex == 43 and
                 not layout.quantization.lossless)
    Swag.require(layout.segmentation.enabled and layout.segmentation.updateData and layout.segmentation.updateMap)
    Swag.require(not layout.segmentation.absolute and not layout.segmentation.temporalUpdate)
    Swag.require(layout.segmentation.treeProbs == [92_u8, 163, 255, 218, 108, 255, 128])
    for value, segment in [-30_s16, -25, -16, 0, 17, 0, 0, 0]
    {
        let feature = layout.segmentation.features[segment, 0]
        Swag.require(feature.enabled == (value != 0) and feature.value == value)
    }

    Swag.require(layout.tileColumns == 2 and layout.tileRows == 2)
    Swag.require(layout.compressedOffset == 33 and layout.compressedSize == 161)
    let updates      = expect Vp9.readKeyProbabilityUpdates(packet[33 until 194], lossless: false)
    let transform    = Swag.makeSlice(cast([*] const u8, updates.transform.buffer), #sizeof(updates.transform))
    let coefficients = Swag.makeSlice(cast([*] const u8, updates.coefficient.buffer), #sizeof(updates.coefficient))
    Swag.require(updates.transformMode == 4 and updates.skip == [0_u8, 0, 5])
    Swag.require(Hash.Crc32.compute(transform) == 0x25CDB22C)
    Swag.require(Hash.Crc32.compute(coefficients) == 0xF8B17CD8)
    Swag.require(Vp9.applyProbabilityUpdate(64, updates.skip[2]) == 34)
    Swag.require(Vp9.applyProbabilityUpdate(192, 5) == 222)
    Swag.require(Vp9.applyProbabilityUpdate(1, 255) == 254)
    Swag.require(Vp9.applyProbabilityUpdate(255, 255) == 2)
    Swag.require(Vp9.applyProbabilityUpdate(128, 0) == 128)

    const Offsets = [198_u64, 2208, 2752, 2843]
    const Sizes   = [2006_u64, 540, 91, 3095]
    const Crcs    = [0x54E4B4AE_u32, 0x60775089, 0x33680C75, 0x444E3370]
    var cursor = layout.tileCursor()
    for index in Offsets.count
    {
        let tile = expect cursor.next(packet)
        Swag.require(tile.offset == Offsets[index] and tile.size == Sizes[index])
        let payload = packet[tile.offset until tile.offset + tile.size]
        Swag.require(Hash.Crc32.compute(payload) == Crcs[index])
        discard expect Vp9.startRangeReader(payload)
    }

    Swag.require(cursor.remaining == 0 and cursor.offset == packet.count)
}

// Bad partition bounds and markers fail before reaching a neighboring partition.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 0)
    var outcome: Swag.Error
    for count in [0_u64, 17, 18, 129, 130]
    {
        discard catch Vp9.parseKeyFrameLayout(packet[until count]) into outcome
        Swag.require(outcome.value() is InvalidFormatError)
    }

    var changed: Array!{u8}
    changed.add(packet)
    changed[17] |= 1
    discard catch Vp9.parseKeyFrameLayout(changed.toSlice()) into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    discard catch Vp9.readKeyProbabilityUpdates(packet[18 until 19], lossless: true) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
    discard catch Vp9.startRangeReader([0x80_u8]) into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    var cursor = Vp9.TileCursor{remaining: 2}
    discard catch cursor.next([0xFF_u8, 0xFF, 0xFF, 0xFF]) into outcome
    Swag.require(outcome.value() is InvalidFormatError and cursor.offset == 0 and cursor.remaining == 2)
    discard catch cursor.next([0_u8, 0, 1]) into outcome
    Swag.require(outcome.value() is InvalidFormatError and cursor.offset == 0 and cursor.remaining == 2)
}

// Find the first leaf of a tile. Its top and left probability contexts start empty.
func firstKeyBlock(packet: [..] const u8, path: [..] const Vp9.Partition)->Vp9.KeyBlockModes
{
    let layout  = expect Vp9.parseKeyFrameLayout(packet)
    let updates = expect Vp9.readKeyProbabilityUpdates(packet[layout.compressedOffset until layout.compressedOffset + layout.compressedSize],
                                                       layout.quantization.lossless)
    var cursor     = layout.tileCursor()
    let tile       = expect cursor.next(packet)
    var reader     = expect Vp9.startRangeReader(packet[tile.offset until tile.offset + tile.size])
    let tileWidth  = ((layout.header.width + 63) / 64) / layout.tileColumns * 64
    let tileHeight = ((layout.header.height + 63) / 64) / layout.tileRows * 64
    let columns    = (Math.min(tileWidth, layout.header.width) + 7) / 8
    let rows       = (Math.min(tileHeight, layout.header.height) + 7) / 8
    var size       = 6_u32
    for expected in path
    {
        let half      = 1_u32 << (size - 1)
        let partition = expect Vp9.readKeyPartition(ref reader,
                                                    size,
                                                    aboveSplit: false,
                                                    leftSplit: false,
                                                    hasRight: columns * 8 > half,
                                                    hasBottom: rows * 8 > half)
        Swag.require(partition == expected)
        if partition == .Split and size > 3
        {
            size -= 1
            continue
        }

        let width  = size - cast(u32, partition == .Vertical or partition == .Split)
        let height = size - cast(u32, partition == .Horizontal or partition == .Split)
        var neighbors: Vp9.KeyBlockNeighbors
        return expect Vp9.readKeyBlockModes(ref reader, width, height, ref layout, ref updates, ref neighbors)
    }

    Swag.require(false, "partition path must reach a leaf")
    return {}
}

// Read a whole skipped DC block and reconstruct its visible YUV planes like FFmpeg.
#test
{
    let bytes = expect File.readAllBytes(videoFixturePath("vp9-profile0-neutral-8x8.ivf"))
    let block = firstKeyBlock(expect ivfPacket(bytes.toSlice(), 0), [Vp9.Partition.Split, .Split, .Split, .None])
    Swag.require(block.skip and block.segment == 0 and block.transformSize == 0 and block.uvMode == .Dc)
    Swag.require(block.yModes == [[Vp9.IntraMode.Dc, .Dc], [.Dc, .Dc]])

    var packed: [96] u8
    let edges = bytes.toSlice()[until 0]
    Vp9.predictIntraDc8(packed.buffer, 8, 8, 8, edges, edges)
    Vp9.predictIntraDc8(packed.buffer + 64, 4, 4, 4, edges, edges)
    Vp9.predictIntraDc8(packed.buffer + 80, 4, 4, 4, edges, edges)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed)) == "817DBF600CACED6F1556C6690595F08F")
}

// The first textured block exercises key true-motion and the lossy segmented sub-8x8 mode contexts.
#test
{
    let lossless = expect File.readAllBytes(videoFixturePath("vp9-profile0.ivf"))
    let block    = firstKeyBlock(expect ivfPacket(lossless.toSlice(), 0), [Vp9.Partition.Split, .Split, .Split, .None])
    Swag.require(not block.skip and block.segment == 0 and block.transformSize == 0 and block.uvMode == .Dc)
    Swag.require(block.yModes == [[Vp9.IntraMode.TrueMotion, .TrueMotion], [.TrueMotion, .TrueMotion]])

    let lossy = expect File.readAllBytes(videoFixturePath("vp9-profile0-four-tiles.ivf"))
    let split = firstKeyBlock(expect ivfPacket(lossy.toSlice(), 0), [Vp9.Partition.Split, .Split, .Split, .Split])
    Swag.require(not split.skip and split.segment == 4 and split.transformSize == 0 and split.uvMode == .Dc)
    Swag.require(split.yModes == [[Vp9.IntraMode.Dc, .Horizontal], [.Vertical, .Vertical]])
}

// DC prediction rounds the mean of the available edge samples and respects the destination stride.
#test
{
    var pixels: [24] u8
    const Above = [31_u8, 34, 35, 36]
    const Left  = [18_u8, 20, 19, 21]
    Vp9.predictIntraDc8(pixels.buffer, 6, 4, 4, Above, Left)
    for row in 4_u64
    {
        Swag.require(pixels[row * 6 until row * 6 + 4] == [27_u8, 27, 27, 27])
        Swag.require(pixels[row * 6 + 4] == 0 and pixels[row * 6 + 5] == 0)
    }
}

private func packedVp9Frame(frame: *const PlanarFrame)->Array!{u8}
{
    let width  = cast(u64, frame.width)
    let height = cast(u64, frame.height)
    var packed: Array!{u8}
    for row in height
    {
        let at = row * frame.strideLuma
        packed.add(frame.luma.toSlice()[at until at + width])
    }

    for plane in [frame.chromaB.toSlice(), frame.chromaR.toSlice()]
    {
        for row in (height + 1) / 2
        {
            let at = row * frame.strideChroma
            packed.add(plane[at until at + (width + 1) / 2])
        }
    }

    return #move packed
}

// Read every block across multiple superblocks and crop the stored 4:2:0 planes to odd dimensions.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-neutral-crop.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 0)
    let frame  = expect Vp9.decodeKeyPicture(packet)
    Swag.require(frame.isValid() and frame.width == 137 and frame.height == 73)
    Swag.require(frame.strideLuma == 144 and frame.strideChroma == 72)

    let packed = packedVp9Frame(ref frame)
    Swag.require(packed.count == 15107)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == "B2A90A0A8965D89388F8BFB527926082")
}

// A textured picture exercises signed coefficients, inverse transforms and intra prediction.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 0)
    let frame  = expect Vp9.decodeKeyPicture(packet)
    Swag.require(frame.isValid() and frame.width == 96 and frame.height == 64)
    let packed = packedVp9Frame(ref frame)
    Swag.require(packed.count == 9216)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == "C6ED0146CBD6E0B0DBC525AF6B76E407")
}

// Independent luma and chroma patterns cross superblock edges and crop all three planes.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-lossless-odd.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 0)
    let frame  = expect Vp9.decodeKeyPicture(packet)
    Swag.require(frame.isValid() and frame.width == 137 and frame.height == 73)
    let packed = packedVp9Frame(ref frame)
    Swag.require(packed.count == 15107)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == "DC1CB4B959F404A2FEF1446CE2410345")
}

// A single tile spans sixty superblocks and retains exact samples throughout the planes.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-lossless-640.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 0)
    let frame  = expect Vp9.decodeKeyPicture(packet)
    Swag.require(frame.isValid() and frame.width == 640 and frame.height == 360)
    let packed = packedVp9Frame(ref frame)
    Swag.require(packed.count == 345600)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == "4A00A383B2F92D153FE427660C80BAEA")
}

// A skipped block using luma TrueMotion and chroma DC uses different defaults for the top-left block.
#test
{
    let neutral       = expect File.readAllBytes(videoFixturePath("vp9-profile0-neutral-8x8.ivf"))
    let neutralPacket = expect ivfPacket(neutral.toSlice(), 0)
    var trueMotion: Array!{u8}
    trueMotion.add(neutralPacket[until 20])
    trueMotion.add([0x45_u8, 0xC0, 0])
    let frame  = expect Vp9.decodeKeyPicture(trueMotion.toSlice())
    let packed = packedVp9Frame(ref frame)
    Swag.require(packed.count == 96)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == "5B3795C320E8CCC8503161BB5ED3C33D")
}

// Segment quantizers reconstruct the real four-tile fixture with active filtering.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-four-tiles.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 0)
    let frame  = expect Vp9.decodeKeyPicture(packet)
    Swag.require(frame.isValid() and frame.width == 512 and frame.height == 192)
    let packed = packedVp9Frame(ref frame)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == "5E2C805FE22660B3C3D54DF792C4F2A2")
}

// Invalid input is rejected before the truncated tiles are reconstructed.
#test
{
    var outcome: Swag.Error

    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 0)
    discard catch Vp9.decodeKeyPicture(packet[until 130]) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
    discard catch Vp9.decodeKeyPicture(packet[until packet.count / 2]) into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    let cropped    = expect File.readAllBytes(videoFixturePath("vp9-profile0-neutral-crop.ivf"))
    let cropPacket = expect ivfPacket(cropped.toSlice(), 0)
    discard catch Vp9.decodeKeyPicture(cropPacket[until 21]) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
}

// Chroma uses DCT and the four luma transforms use all four combinations of DCT and ADST.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-lossy-tx4.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 0)
    let frame  = expect Vp9.decodeKeyPicture(packet)
    Swag.require(frame.isValid() and frame.width == 8 and frame.height == 8)
    let packed = packedVp9Frame(ref frame)
    Swag.require(packed.count == 96)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == "20D8BEF1967A3B622CACC08908975996")
}

// A picture spanning multiple superblocks exercises compressed probability updates and mode contexts.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-lossy-tx4-texture.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 0)
    let frame  = expect Vp9.decodeKeyPicture(packet)
    Swag.require(frame.isValid() and frame.width == 96 and frame.height == 64)
    let packed = packedVp9Frame(ref frame)
    Swag.require(packed.count == 9216)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == "CB9C5450A7FB61DF3E8B8D75A9744551")
}

// Lossy pictures mix transform sizes and crop visible planes after edge reconstruction.
#test
{
    const Names         = ["vp9-profile0-lossy-tx8.ivf", "vp9-profile0-lossy-tx8-texture.ivf", "vp9-profile0-lossy-tx8-odd.ivf", "vp9-profile0-lossy-tx8-chroma-clip.ivf"]
    const Widths        = [8_s32, 32, 97, 65]
    const Heights       = [8_s32, 24, 65, 24]
    const Strides       = [16_u32, 32, 112, 80]
    const PaddedHeights = [16_u32, 32, 80, 32]
    const Md5           = ["649390048B4C5DC0F8D57126E5E0A40C", "61CCC2C47E34630E11851986A15402DE", "A1589748A7A4E8BA2057177B77905AAC", "F3857106089BF142600FCA58AB114EEE"]
    for i in 4_u32
    {
        let source = expect File.readAllBytes(videoFixturePath(Names[i]))
        let packet = expect ivfPacket(source.toSlice(), 0)
        let frame  = expect Vp9.decodeKeyPicture(packet)
        Swag.require(frame.isValid() and frame.width == Widths[i] and frame.height == Heights[i])
        let paddedSamples = Strides[i] * PaddedHeights[i]
        Swag.require(frame.strideLuma == Strides[i] and frame.strideChroma == Strides[i] / 2)
        Swag.require(frame.luma.count == paddedSamples and
                     frame.chromaB.count == paddedSamples / 4 and
                     frame.chromaR.count == paddedSamples / 4)
        let packed = packedVp9Frame(ref frame)
        let hash   = Hash.Md5.toString(Hash.Md5.compute(packed.toSlice()))
        Swag.require(hash == Md5[i])
    }
}

// Change only the six filter-level bits in a textured key picture that uses 4x4 transforms.
#test
{
    const Levels = [24_u8, 32]
    const Hashes = ["14069EA97677EAA528995E2E397B70F0", "F774AB4F102F7374E2C9169695F3495D"]
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-lossy-tx4-texture.ivf"))
    var packet: Array!{u8}
    packet.add(expect ivfPacket(source.toSlice(), 0))
    for i in 2_u32
    {
        packet[9] = (packet[9] & 0x81) | (Levels[i] << 1)
        let layout = expect Vp9.parseKeyFrameLayout(packet.toSlice())
        Swag.require(layout.loopFilter.level == Levels[i])
        let frame  = expect Vp9.decodeKeyPicture(packet.toSlice())
        let packed = packedVp9Frame(ref frame)
        Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == Hashes[i])
    }
}

// A flat edge at column 32 uses the wider filter and adjusts three samples on each side.
#test
{
    var frame: PlanarFrame
    frame.resize(64, 8)
    for row in 8_u64
    {
        let pixels = frame.luma.storage() + row * frame.strideLuma
        Memory.set(pixels, 100, 32)
        Memory.set(pixels + 32, 108, 32)
    }

    let filter = Vp9.LoopFilter{level: 24}
    Vp9.filterKeyPicture(ref frame, 8, 1, ref filter)
    const Expected = [100_u8, 101, 102, 103, 105, 106, 107, 108]
    for row in 8_u64
    {
        let at      = row * frame.strideLuma + 28
        let decoded = cast([..] const u8, frame.luma.toSlice()[at until at + 8])
        Swag.require(decoded == Expected)
    }
}

// A flat 16x16 transform edge filters seven samples on each side.
#test
{
    var frame: PlanarFrame
    frame.resize(32, 8)
    for row in 8_u64
    {
        let pixels = frame.luma.storage() + row * frame.strideLuma
        Memory.set(pixels, 100, 16)
        Memory.set(pixels + 16, 116, 16)
    }

    var masks: Vp9.KeyLoopMasks
    masks.luma.resize(8, 2)
    masks.chroma.resize(4, 1)
    masks.luma.recordBlock!{false}(0, 0, 8, 2, 2, false)
    let filter = Vp9.LoopFilter{level: 24}
    Vp9.filterKeyPicture(ref frame, 4, 1, ref filter, ref masks)
    const Expected = [100_u8, 101, 102, 103, 104, 105, 106, 107, 109, 110, 111, 112, 113, 114, 115, 116]
    for row in 8_u64
    {
        let at      = row * frame.strideLuma + 8
        let decoded = cast([..] const u8, frame.luma.toSlice()[at until at + Expected.count])
        Swag.require(decoded == Expected)
    }
}

// A narrow horizontal group preserves rejected and sharp side samples independently.
#test
{
    const Samples: [8, 8] u8 = [[100, 112, 108, 30, 200, 4, 254, 0],
                                [100, 112, 106, 30, 100, 4, 254, 0],
                                [100, 112, 108, 30, 100, 0, 255, 24],
                                [100, 112, 100, 30, 100, 4, 255, 0],
                                [112, 100, 112, 230, 112, 0, 250, 0],
                                [112, 100, 112, 230, 112, 0, 250, 0],
                                [112, 100, 116, 230, 112, 0, 255, 0],
                                [112, 100, 112, 230, 112, 0, 250, 0]]
    const Expected: [8, 8] u8 = [[100, 112, 108, 30, 200, 4, 254, 0],
                                 [100, 112, 106, 30, 100, 4, 254, 0],
                                 [103, 110, 108, 30, 100, 0, 254, 24],
                                 [104, 107, 104, 30, 100, 2, 253, 3],
                                 [107, 104, 108, 230, 112, 1, 252, 0],
                                 [109, 102, 112, 230, 112, 0, 251, 0],
                                 [112, 100, 116, 230, 112, 0, 255, 0],
                                 [112, 100, 112, 230, 112, 0, 250, 0]]
    var frame: PlanarFrame
    frame.resize(8, 8)
    for row in 8_u64
    {
        for column in 8_u64
        {
            frame.luma[row * frame.strideLuma + column] = Samples[row, column]
        }
    }

    var masks: Vp9.KeyLoopMasks
    masks.luma.resize(2, 2)
    masks.chroma.resize(1, 1)
    masks.luma.horizontal[2] = cast(u8, Vp9.LoopWidth.Four)
    masks.luma.horizontal[3] = cast(u8, Vp9.LoopWidth.Four)
    let filter = Vp9.LoopFilter{level: 24}
    Vp9.filterKeyPicture(ref frame, 1, 1, ref filter, ref masks)
    for row in 8_u64
    {
        for column in 8_u64
        {
            Swag.require(frame.luma[row * frame.strideLuma + column] == Expected[row, column])
        }
    }
}

// A clipped chroma edge filters four rows without changing inactive lanes or padding.
#test
{
    const Samples: [4, 8] u8 = [[100, 100, 100, 100, 112, 112, 112, 112],
                                [108, 106, 108, 100, 112, 112, 116, 112],
                                [30, 30, 30, 30, 230, 230, 230, 230],
                                [0, 0, 24, 0, 0, 0, 0, 0]]
    const Expected: [4, 8] u8 = [[100, 100, 103, 104, 107, 109, 112, 112],
                                 [108, 106, 108, 104, 108, 112, 116, 112],
                                 [30, 30, 30, 30, 230, 230, 230, 230],
                                 [0, 0, 24, 3, 0, 0, 0, 0]]
    const Padding = 104_u8
    var frame: PlanarFrame
    frame.resize(32, 16)
    Memory.set(frame.chromaB.storage(), Padding, frame.chromaB.count)
    Memory.set(frame.chromaR.storage(), 73, frame.chromaR.count)
    for row in 4_u64
    {
        for column in 8_u64
        {
            frame.chromaB[row * frame.strideChroma + column + 4] = Samples[row, column]
        }
    }

    var masks: Vp9.KeyLoopMasks
    masks.luma.resize(6, 2)
    masks.chroma.resize(3, 1)
    masks.chroma.vertical[2] = cast(u8, Vp9.LoopWidth.Four)
    let filter = Vp9.LoopFilter{level: 24}
    Vp9.filterKeyPicture(ref frame, 3, 1, ref filter, ref masks)
    for sample in frame.chromaB.count
    {
        let row    = sample / frame.strideChroma
        let column = sample % frame.strideChroma
        let value  = row < 4 and column >= 4 and column < 12 ? Expected[row, column - 4] : Padding
        Swag.require(frame.chromaB[sample] == value and frame.chromaR[sample] == 73)
    }
}

// Sharpness limits protect local contrast near a transform edge.
#test
{
    const Samples = [100_u8, 100, 104, 104, 108, 108, 108, 108]
    var frame: PlanarFrame
    frame.resize(64, 8)
    for row in 8_u64
    {
        let pixels = frame.luma.storage() + row * frame.strideLuma
        Memory.set(pixels, 100, 32)
        Memory.set(pixels + 32, 108, 32)
        Memory.copy(pixels + 28, Samples.buffer, Samples.count)
    }

    let filter = Vp9.LoopFilter{level: 24, sharpness: 7}
    Vp9.filterKeyPicture(ref frame, 8, 1, ref filter)
    for row in 8_u64
    {
        let at      = row * frame.strideLuma + 28
        let decoded = cast([..] const u8, frame.luma.toSlice()[at until at + Samples.count])
        Swag.require(decoded == Samples)
    }
}

// A 32x32 transform uses the 16-sample filter on luma and chroma edges.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-lossy-tx32-filtered-tile.ivf"))
    let bytes  = expect ivfPacket(source.toSlice(), 0)
    let frame  = expect Vp9.decodeKeyPicture(bytes)
    Swag.require(frame.isValid() and frame.width == 97 and frame.height == 97)
    Swag.require(frame.strideLuma == 128 and frame.strideChroma == 64)
    let packed = packedVp9Frame(ref frame)
    Swag.require(packed.count == 14211)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == "F72540093B1E165A21830D0042AF324E")

    var original: Array!{u8}
    original.add(bytes)
    original[9] &= 0x81
    let unfiltered = expect Vp9.decodeKeyPicture(original.toSlice())
    let control    = packedVp9Frame(ref unfiltered)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(control.toSlice())) == "9766F955FA90EC86A1E8513F5CD8446A")
}

// A selected 8x8 transform changes the next leaf's transform probability from 100 to 66.
#test
{
    // Synthetic 16x8 profile-0 key packet with two unskipped DC leaves. The second
    // selector crosses the threshold only with the left leaf's recorded size.
    const Packet = [
        0x82_u8, 0x49, 0x83, 0x42, 0x20, 0x00, 0xF0, 0x00, 0x72, 0x00, 0x1F, 0xE0, 0x00, 0x04,
        0x70, 0x00, 0x00, 0x00,
        0x2C, 0xD2, 0x38, 0x00, 0x00, 0x00]
    let frame = expect Vp9.decodeKeyPicture(Packet)
    Swag.require(frame.isValid() and frame.width == 16 and frame.height == 8)
    let packed = packedVp9Frame(ref frame)
    Swag.require(packed.count == 192)

    // FFmpeg 9.1 software decode yields luma 149 then 128 on each row, and neutral chroma.
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == "13522CC92F793CDD3C273CA78B4C88BD")
}

// Profile-zero key pictures exercise 16x16 transform scans, hybrid kernels and clipped chroma.
#test
{
    const Names = ["vp9-profile0-lossy-tx16-modes.ivf", "vp9-profile0-lossy-tx16-odd.ivf"]
    const Sizes = [49_s32, 33]
    const Md5   = ["0A9BC0D73A5EEF4C71AC639D801A35B6", "58207FCAEA706D2DFBCDB010E2178D1A"]
    for i in 2_u32
    {
        let source = expect File.readAllBytes(videoFixturePath(Names[i]))
        let packet = expect ivfPacket(source.toSlice(), 0)
        let frame  = expect Vp9.decodeKeyPicture(packet)
        Swag.require(frame.isValid() and frame.width == Sizes[i] and frame.height == Sizes[i])
        Swag.require(frame.strideLuma == 64 and frame.strideChroma == 32)
        let packed = packedVp9Frame(ref frame)
        let hash   = Hash.Md5.toString(Hash.Md5.compute(packed.toSlice()))
        Swag.require(hash == Md5[i])
    }
}

// A truncated 16x16 tile fails before reconstruction completes.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-lossy-tx16-odd.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 0)
    var outcome: Swag.Error
    discard catch Vp9.decodeKeyPicture(packet[until packet.count / 2]) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
}

// Check the first unavailable decision as each possible short byte tail is reached.
#test
{
    const Payload = [0x31_u8, 0xC3, 0x25, 0x50, 0x8D, 0x30, 0x99, 0xEA, 0x12, 0x72, 0xBB, 0x7D, 0x46, 0x0D, 0x1C, 0x9F, 0x5B]
    const Counts  = [1_u32, 13, 20, 36, 41, 52, 62, 76, 90, 104, 116, 131, 136, 153, 163, 178, 191]
    const Digests = [0x00000013_u32, 0x856A5C0C, 0x6B63263F, 0x39632F27, 0x4C2E5925, 0x54051EAC, 0x28518119, 0xEB697F91, 0xF4DC52D4, 0x4CB89FA3, 0x0B57DF7D, 0xAA83867C, 0xF07CF756, 0xD45DC386, 0x3F535B0B, 0xF6846D1E, 0x138C614B]
    for size in Payload.count
    {
        var reader = expect Vp9.startRangeReader(Payload[until size + 1])
        var digest: u32
        for index in Counts[size]
        {
            let bit = expect reader.read(cast(u8, (73 * index + 19) & 255))
            digest = ((digest << 5) | (digest >> 27)) ^ cast(u32, index + 19 * cast(u32, bit))
        }

        Swag.require(digest == Digests[size])
        var outcome: Swag.Error
        discard catch reader.read(cast(u8, (73 * Counts[size] + 19) & 255)) into outcome
        Swag.require(outcome.value() is InvalidFormatError)
    }
}

// A clipped 4:2:0 chroma group keeps its inner horizontal edge unfiltered.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-lossy-tx4-filtered-odd.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 0)
    let frame  = expect Vp9.decodeKeyPicture(packet)
    Swag.require(frame.isValid() and frame.width == 65 and frame.height == 24)
    let packed = packedVp9Frame(ref frame)
    Swag.require(packed.count == 2352)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == "0760E82331589A7826EE8D82076E0BB8")

    var original: Array!{u8}
    original.add(packet)
    original[9] &= 0x81
    let unfiltered = expect Vp9.decodeKeyPicture(original.toSlice())
    let control    = packedVp9Frame(ref unfiltered)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(control.toSlice())) == "BC8A12C9E591FE7A43B58B2BE43FD161")
}

// Piecewise-constant frames exercise positive and negative DC-only DCT residuals.
#test
{
    const Names = ["vp9-profile0-lossy-dc-grid4.ivf", "vp9-profile0-lossy-dc-grid8.ivf"]
    const Md5   = ["7E8A2201F8895A981C0122C5C4400D64", "E8137847159F7A79FCD5400A4A9405B3"]
    for index in Names.count
    {
        let source = expect File.readAllBytes(videoFixturePath(Names[index]))
        let packet = expect ivfPacket(source.toSlice(), 0)
        let frame  = expect Vp9.decodeKeyPicture(packet)
        Swag.require(frame.isValid() and frame.width == 320 and frame.height == 192)
        let packed = packedVp9Frame(ref frame)
        Swag.require(packed.count == 92160)
        Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == Md5[index])
    }
}

// A profile-zero intra-only header implies BT.601 limited-range 4:2:0 and carries its own refresh mask.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-intra-only.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 1)
    let index  = expect Vp9.indexPacket(packet)
    Swag.require(index.frameCount == 2 and index.frameSizes[0] == 908 and index.frameSizes[1] == 1)
    let hidden = packet[until index.frameSizes[0]]
    let header = expect Vp9.parseFrameHeader(hidden)
    Swag.require(header.kind == .IntraOnly and not header.showFrame and not header.errorResilient)
    Swag.require(header.refreshFrameFlags == 0x24 and header.resetFrameContext == 3)
    Swag.require(header.width == 32 and
                 header.height == 24 and
                 header.renderWidth == 32 and
                 header.renderHeight == 24)
    Swag.require(header.profile == 0 and
                 header.bitDepth == 8 and
                 header.colorSpace == 1 and
                 header.hasColorConfig)
    Swag.require(header.subsamplingX and header.subsamplingY and not header.fullRange)

    var corrupt: Array!{u8}
    corrupt.add(hidden)
    corrupt[1] ^= 0x10
    var outcome: Swag.Error
    discard catch Vp9.parseFrameHeader(corrupt.toSlice()) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
}

// The hidden picture refreshes slots 2 and 5 before the next subframe replays slot 2.
#test
{
    const Width    = [96_s32, 32, 96, 32, 8, 8]
    const Height   = [64_s32, 24, 64, 24, 8, 8]
    const Identity = [0_u64, 1, 0, 1, 2, 2]
    const Md5      = ["C6ED0146CBD6E0B0DBC525AF6B76E407", "61CCC2C47E34630E11851986A15402DE",
                      "C6ED0146CBD6E0B0DBC525AF6B76E407", "61CCC2C47E34630E11851986A15402DE",
                      "20D8BEF1967A3B622CACC08908975996", "20D8BEF1967A3B622CACC08908975996"]
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-intra-only.ivf"))
    var decoder:   Vp9.Decoder
    var displayed: u64
    for packetIndex in 6_u64
    {
        let packet = expect ivfPacket(source.toSlice(), packetIndex)
        let index  = expect Vp9.indexPacket(packet)
        var offset: u64
        for subframe in index.frameCount
        {
            let end    = offset + index.frameSizes[subframe]
            let result = expect decoder.decodeFrame(packet[offset until end])
            offset = end
            if packetIndex == 1 and subframe == 0
            {
                Swag.require(not result)
                continue
            }

            Swag.require(displayed < Width.count and result)
            let picture = result
            Swag.require(picture.info.decodeIndex == Identity[displayed])
            Swag.require(picture.frame().isValid() and
                         picture.frame().width == Width[displayed] and
                         picture.frame().height == Height[displayed])
            Swag.require(picture.info.renderWidth == cast(u32, Width[displayed]) and picture.info.renderHeight == cast(u32, Height[displayed]))
            let packed = packedVp9Frame(picture.frame())
            Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == Md5[displayed])
            displayed += 1
        }
    }

    Swag.require(displayed == Width.count)
}

// All eight slots can retain distinct surfaces while a failed decode leaves them intact.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-intra-only.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 1)
    let index  = expect Vp9.indexPacket(packet)
    var hidden: Array!{u8}
    hidden.add(packet[until index.frameSizes[0]])
    var decoder: Vp9.Decoder
    discard expect decoder.decodeFrame(expect ivfPacket(source.toSlice(), 0))
    for slot in 8_u32
    {
        let flags = 1_u8 << slot
        hidden[4] = (hidden[4] & 0xE0) | (flags >> 3)
        hidden[5] = (hidden[5] & 0x1F) | (flags << 5)
        Swag.require(not (expect decoder.decodeFrame(hidden.toSlice())))
    }

    var outcome: Swag.Error
    discard catch decoder.decodeFrame(hidden.toSlice()[until 22]) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
    let interSource = expect File.readAllBytes(videoFixturePath("vp9-profile0-altref.ivf"))
    let interPacket = expect ivfPacket(interSource.toSlice(), 1)
    let interIndex  = expect Vp9.indexPacket(interPacket)
    discard catch decoder.decodeFrame(interPacket[until interIndex.frameSizes[0]]) into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)

    hidden[4] &= 0xE0
    hidden[5] &= 0x1F
    Swag.require(not (expect decoder.decodeFrame(hidden.toSlice())))
    for slot in 8_u8
    {
        let show    = [0x88_u8 | slot]
        let picture = unwrap (expect decoder.decodeFrame(show))
        Swag.require(picture.info.decodeIndex == cast(u64, slot) + 1 and picture.frame().width == 32)
    }

    decoder.reset()
    discard catch decoder.decodeFrame([0x88_u8]) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
}

// A corrupt second frame leaves the successful first refresh in the same superframe available.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-intra-only.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 1)
    let index  = expect Vp9.indexPacket(packet)
    let hidden = packet[until index.frameSizes[0]]
    var superframe: Array!{u8}
    superframe.add(hidden)
    superframe.add(hidden[until 22])
    superframe.add([0xC9_u8, 0x8C, 0x03, 22, 0, 0xC9])
    let spans = expect Vp9.indexPacket(superframe.toSlice())
    Swag.require(spans.frameCount == 2 and spans.frameSizes[0] == 908 and spans.frameSizes[1] == 22)
    let split = spans.frameSizes[0]

    var decoder: Vp9.Decoder
    discard expect decoder.decodeFrame(expect ivfPacket(source.toSlice(), 0))
    Swag.require(not (expect decoder.decodeFrame(superframe.toSlice()[until split])))
    var outcome: Swag.Error
    discard catch decoder.decodeFrame(superframe.toSlice()[split until split + spans.frameSizes[1]]) into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    let first = unwrap (expect decoder.decodeFrame([0x8A_u8]))
    Swag.require(first.info.decodeIndex == 1 and first.frame().width == 32)
    let firstStorage = first.frame().luma.storage()
    let other        = unwrap (expect decoder.decodeFrame([0x8D_u8]))
    Swag.require(other.info.decodeIndex == 1 and other.frame().luma.storage() == firstStorage)
    let old = unwrap (expect decoder.decodeFrame([0x88_u8]))
    Swag.require(old.info.decodeIndex == 0 and old.frame().width == 96)
}

// Filter only the decoded 4x4 and 8x8 transform edges, including at a cropped chroma edge.
#test
{
    const Names  = ["vp9-profile0-lossy-tx8-texture.ivf", "vp9-profile0-lossy-tx8-odd.ivf"]
    const Hashes = ["72D5707FBF253AF727BCBDF7BB67FC48", "0F5866F1E5701F25589D30F4F59A04B4"]
    const Counts = [1152_u64, 9539]
    for i in 2_u32
    {
        let source = expect File.readAllBytes(videoFixturePath(Names[i]))
        var packet: Array!{u8}
        packet.add(expect ivfPacket(source.toSlice(), 0))
        packet[9] = (packet[9] & 0x81) | (24 << 1)
        let frame  = expect Vp9.decodeKeyPicture(packet.toSlice())
        let packed = packedVp9Frame(ref frame)
        Swag.require(packed.count == Counts[i])
        Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == Hashes[i])
    }
}

// Filter 16x16 luma and chroma transforms, including a clipped chroma edge.
#test
{
    const Names  = ["vp9-profile0-lossy-tx16-modes.ivf", "vp9-profile0-lossy-tx16-odd.ivf"]
    const Levels = [24_u8, 32]
    const Hashes = ["9A231355EE3F10E1A6EEA73049380C7C", "1B0689140CD7B202DFC61696AA7C3B74",
                    "6502743CB63DFD75CA6108E676FDB4FA", "E677F65F1FB28AA164BFA18D42F3717F"]
    const Counts = [3651_u64, 1667]
    for i in Names.count
    {
        let source = expect File.readAllBytes(videoFixturePath(Names[i]))
        var packet: Array!{u8}
        packet.add(expect ivfPacket(source.toSlice(), 0))
        for levelIndex in Levels.count
        {
            packet[9] = (packet[9] & 0x81) | (Levels[levelIndex] << 1)
            let frame  = expect Vp9.decodeKeyPicture(packet.toSlice())
            let packed = packedVp9Frame(ref frame)
            Swag.require(packed.count == Counts[i])
            Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == Hashes[i * Levels.count + levelIndex])
        }
    }
}

// Native libvpx inter packets and a mixed stationary-mode packet replay one owned surface.
#test
{
    const Fixtures = [{name: "vp9-profile0-stationary.ivf", width: 128_s32, height: 96_s32,
                       md5: "F9DB7BBAF792B693D4C88D3039A68D75", identities: [0_u64, 1, 2, 3]},
                      {name: "vp9-profile0-stationary-modes.ivf", width: 16_s32, height: 8_s32,
                       md5: "13522CC92F793CDD3C273CA78B4C88BD", identities: [0_u64, 1, 1, 1]}]
    for fixture in Fixtures
    {
        let source = expect File.readAllBytes(videoFixturePath(fixture.name))
        var decoder: Vp9.Decoder
        let key    = unwrap (expect decoder.decodeFrame(expect ivfPacket(source.toSlice(), 0)))
        let luma   = key.frame().luma.storage()
        let cb     = key.frame().chromaB.storage()
        let cr     = key.frame().chromaR.storage()
        for packetIndex in 1_u64 until 4
        {
            let packet  = expect ivfPacket(source.toSlice(), packetIndex)
            let picture = unwrap (expect decoder.decodeFrame(packet))
            Swag.require(picture.info.decodeIndex == fixture.identities[packetIndex])
            Swag.require(picture.frame().width == fixture.width and picture.frame().height == fixture.height)
            let packed = packedVp9Frame(picture.frame())
            Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == fixture.md5)
            Swag.require(picture.frame().luma.storage() == luma and
                         picture.frame().chromaB.storage() == cb and
                         picture.frame().chromaR.storage() == cr)
        }

        let stillRetained = unwrap (expect decoder.decodeFrame([0x89_u8]))
        Swag.require(stillRetained.info.decodeIndex == 0 and stillRetained.frame().luma.storage() == luma)
    }
}

// A damaged or unsupported inter picture cannot replace its selected reference slots.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-stationary.ivf"))
    let key    = expect ivfPacket(source.toSlice(), 0)
    let inter  = expect ivfPacket(source.toSlice(), 1)
    var decoder: Vp9.Decoder
    var outcome: Swag.Error
    discard catch decoder.decodeFrame(inter) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
    let original = unwrap (expect decoder.decodeFrame(key))
    let luma     = original.frame().luma.storage()
    let cb       = original.frame().chromaB.storage()
    let cr       = original.frame().chromaR.storage()

    discard catch decoder.decodeFrame(inter[until 16]) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
    var rejected: Array!{u8}
    rejected.add(inter)
    rejected[1] = 0xFF
    rejected[4] |= 8     // Nonzero loop filter level.
    discard catch decoder.decodeFrame(rejected.toSlice()) into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
    const ExplicitMotion = [0x87_u8, 0x24, 0x02, 0x48, 0x40, 0x00, 0x00, 0x00,
                            0x00, 0xE0, 0x3F, 0x01, 0xFC, 0x00, 0x00, 0x00,
                            0x00, 0x7F, 0x5C, 0xBC, 0x1E, 0x00, 0x00, 0x00]
    let mixed = expect File.readAllBytes(videoFixturePath("vp9-profile0-stationary-modes.ivf"))
    var mixedDecoder: Vp9.Decoder
    discard expect mixedDecoder.decodeFrame(expect ivfPacket(mixed.toSlice(), 0))
    discard catch mixedDecoder.decodeFrame(ExplicitMotion) into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
    let stillKey = unwrap (expect mixedDecoder.decodeFrame([0x8A_u8]))
    Swag.require(stillKey.info.decodeIndex == 0 and stillKey.frame().width == 16)

    let picture = unwrap (expect decoder.decodeFrame(inter))
    Swag.require(picture.info.decodeIndex == 1 and picture.frame().luma.storage() == luma)
    Swag.require(picture.frame().chromaB.storage() == cb and picture.frame().chromaR.storage() == cr)
    let saved = unwrap (expect decoder.decodeFrame([0x89_u8]))
    Swag.require(saved.info.decodeIndex == 0 and saved.frame().luma.storage() == luma)
    let shown = unwrap (expect decoder.decodeFrame([0x88_u8]))
    Swag.require(shown.info.decodeIndex == 1 and shown.frame().luma.storage() == luma)
}

// Equiprobable decisions preserve the complete arithmetic state after normalization.
#test
{
    for interval in 128_u32 until 256
    {
        for highByte in interval
        {
            let code = (cast(u64, highByte) << 56) | 0x005D392C6157BEEF
            var half = Vp9.RangeReader{bytes: [], code: code, range: interval, extraBits: 56, offset: 0}
            var base = half
            let bit  = expect half.readHalf()
            Swag.require(bit == (expect base.read(128)))
            Swag.require(half.code == base.code and half.range == base.range and half.extraBits == base.extraBits)
        }
    }
}

// Equiprobable decisions exhaust one-byte and packed input refills at the same bit.
#test
{
    const Payload = [0x31_u8, 0xC3, 0x25, 0x50, 0x8D, 0x30, 0x37, 0xEA, 0x12, 0x72, 0xBB, 0x7D, 0x46, 0x0D, 0x1C, 0x9F, 0x5B]
    for size in Payload.count
    {
        var half = expect Vp9.startRangeReader(Payload[until size + 1])
        var base = half
        for size * 8 + 1
        {
            let bit = expect half.readHalf()
            Swag.require(bit == (expect base.read(128)))
            Swag.require(half.code == base.code and
                         half.range == base.range and
                         half.offset == base.offset and
                         half.extraBits == base.extraBits)
        }

        var outcome: Swag.Error
        discard catch half.readHalf() into outcome
        Swag.require(outcome.value() is InvalidFormatError)
        discard catch base.read(128) into outcome
        Swag.require(outcome.value() is InvalidFormatError)
    }
}

// Real streams exercise both the packed and wide 8x8 DCT with an odd crop.
#test
{
    const Names  = ["vp9-profile0-lossy-tx8-bench-512.ivf", "vp9-profile0-lossy-tx8-bench-odd.ivf"]
    const Width  = [512_s32, 319]
    const Height = [288_s32, 193]
    const Md5    = ["3D35652873084C13871EF260F4C0554C", "861EA39CD50D9CA8304E201A7AD9EC50"]
    for ordinal in Names.count
    {
        let source = expect File.readAllBytes(videoFixturePath(Names[ordinal]))
        let frame  = expect Vp9.decodeKeyPicture(expect ivfPacket(source.toSlice(), 0))
        Swag.require(frame.isValid() and frame.width == Width[ordinal] and frame.height == Height[ordinal])
        let packed = packedVp9Frame(ref frame)
        Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == Md5[ordinal])
    }
}

// 32x32 inverse DCT applies to all planes, including a non-DC luma predictor and clipped chroma.
#test
{
    const Names   = ["vp9-profile0-lossy-tx32.ivf", "vp9-profile0-lossy-tx32-odd.ivf"]
    const Heights = [33_s32, 49]
    const Md5     = ["C67B40CF211AF9669D773DA9F40DCBC1", "A1AFA1C2AB3204DD7A0A8BA5DEC419A0"]
    for i in 2_u32
    {
        let source = expect File.readAllBytes(videoFixturePath(Names[i]))
        let packet = expect ivfPacket(source.toSlice(), 0)
        let frame  = expect Vp9.decodeKeyPicture(packet)
        Swag.require(frame.isValid() and frame.width == 33 and frame.height == Heights[i])
        Swag.require(frame.strideLuma == 64 and frame.strideChroma == 32)
        let packed = packedVp9Frame(ref frame)
        let hash   = Hash.Md5.toString(Hash.Md5.compute(packed.toSlice()))
        Swag.require(hash == Md5[i])
    }
}

// An ordinary libvpx frame-parallel clip keeps publishing one decoded surface.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-stationary-parallel.ivf"))
    var decoder: Vp9.Decoder
    let key    = unwrap (expect decoder.decodeFrame(expect ivfPacket(source.toSlice(), 0)))
    let luma   = key.frame().luma.storage()
    let cb     = key.frame().chromaB.storage()
    let cr     = key.frame().chromaR.storage()

    var packed: Array!{u8}
    packed.add(packedVp9Frame(key.frame()).toSlice())
    for packetIndex in 1_u64 until 4
    {
        let picture = unwrap (expect decoder.decodeFrame(expect ivfPacket(source.toSlice(), packetIndex)))
        Swag.require(picture.info.decodeIndex == packetIndex)
        Swag.require(picture.frame().width == 128 and picture.frame().height == 96)
        Swag.require(picture.frame().luma.storage() == luma and
                     picture.frame().chromaB.storage() == cb and
                     picture.frame().chromaR.storage() == cr)
        packed.add(packedVp9Frame(picture.frame()).toSlice())
    }

    Swag.require(packed.count == 73728)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == "3E450E7E08953612EEE6F85C52660B61")
}

// Forward entropy can be refreshed, left unchanged, rejected, or reset independently of surfaces.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-stationary-contexts.ivf"))
    var decoder: Vp9.Decoder
    var packed:  Array!{u8}
    for packetIndex in 8_u64
    {
        if packetIndex == 3
        {
            // This picture requests context 2 and all eight references, then runs out of tile bits.
            const TruncatedRefresh = [0x86_u8, 0x3F, 0xC0, 0x02, 0x1E, 0x00, 0x00, 0x00, 0x00,
                                      0x10, 0x3F, 0xE1, 0xAA, 0xB4, 0x90, 0x00, 0x00, 0x00, 0x5F]
            var outcome: Swag.Error
            discard catch decoder.decodeFrame(TruncatedRefresh) into outcome
            Swag.require(outcome.value() is InvalidFormatError)
            let current = unwrap (expect decoder.decodeFrame([0x88_u8]))
            Swag.require(current.info.decodeIndex == 2)
            let old = unwrap (expect decoder.decodeFrame([0x89_u8]))
            Swag.require(old.info.decodeIndex == 0)
        }

        let picture = unwrap (expect decoder.decodeFrame(expect ivfPacket(source.toSlice(), packetIndex)))
        Swag.require(picture.info.decodeIndex == packetIndex)
        Swag.require(picture.frame().width == 16 and picture.frame().height == 8)
        packed.add(packedVp9Frame(picture.frame()).toSlice())
    }

    Swag.require(packed.count == 1536)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == "B8A24B9E33B5B90ED627A72133CB9D74")
}

// A compact lossless header retains the selected probabilities after a nondefault refresh.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-stationary-contexts.ivf"))
    var decoder: Vp9.Decoder
    for packetIndex in 4_u64
    {
        discard expect decoder.decodeFrame(expect ivfPacket(source.toSlice(), packetIndex))
    }

    let original = expect ivfPacket(source.toSlice(), 4)
    var compact: Array!{u8}
    compact.add(original[until 12])
    compact.add(original[14 until original.count])
    compact[9] = 4     // Two compressed bytes and one header padding bit.

    var outcome: Swag.Error
    let retained = unwrap (expect decoder.decodeFrame([0x88_u8]))
    let storage  = retained.frame().luma.storage()
    Swag.require(retained.info.decodeIndex == 3)
    discard catch decoder.decodeFrame(compact.toSlice()[until 12]) into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    var shortHeader: Array!{u8}
    shortHeader.add(compact.toSlice()[until 11])
    shortHeader.add(compact.toSlice()[12 until compact.count])
    shortHeader[9] = 2     // Only one compressed byte.
    discard catch decoder.decodeFrame(shortHeader.toSlice()) into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    compact[7] |= 0x40     // Nonzero base quantizer adds two transform-mode bits.
    discard catch decoder.decodeFrame(compact.toSlice()) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
    compact[7] &= 0xBF

    let stillRetained = unwrap (expect decoder.decodeFrame([0x88_u8]))
    Swag.require(stillRetained.info.decodeIndex == 3 and stillRetained.frame().luma.storage() == storage)
    let carried = unwrap (expect decoder.decodeFrame(compact.toSlice()))
    Swag.require(carried.info.decodeIndex == 4 and carried.frame().luma.storage() == storage)
    let packed = packedVp9Frame(carried.frame())
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == "13AFC8046ED090F34F68C8502ECF3812")

    var lossy: Array!{u8}
    lossy.add(original)
    lossy[7] |= 0x40     // Four compressed bytes still carry the ordinary lossy syntax.
    let longer = unwrap (expect decoder.decodeFrame(lossy.toSlice()))
    Swag.require(longer.info.decodeIndex == 5 and longer.frame().luma.storage() == storage)
}

// DC-only 16x16 residuals saturate every row in the same way as the full inverse DCT.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-lossy-dc-grid16.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 0)
    let frame  = expect Vp9.decodeKeyPicture(packet)
    Swag.require(frame.isValid() and frame.width == 448 and frame.height == 320)
    let packed = packedVp9Frame(ref frame)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == "3CBE3AF4B988BE4F5934AD3267A7A368")
}

// Reconstruct two columns and rows, including above prediction across the tile-row seam.
#test
{
    const Names   = ["vp9-profile0-key-multitile-lossless.ivf", "vp9-profile0-key-multitile-lossy.ivf"]
    const Width   = [512_s32, 513]
    const Digests = ["BEFC6D19F6130A7153CD42FF8C113D19", "41F6A5D5324FC9153E18800341361627", "27E5B88D2DA213786565D6F9D9CE17BF"]
    for index in Names.count
    {
        let bytes = expect File.readAllBytes(videoFixturePath(Names[index]))
        var packet: Array!{u8}
        packet.add(expect ivfPacket(bytes.toSlice(), 0))
        let layout = expect Vp9.parseKeyFrameLayout(packet.toSlice())
        Swag.require(layout.tileColumns == 2 and layout.tileRows == 2 and not layout.segmentation.enabled)
        let frame  = expect Vp9.decodeKeyPicture(packet.toSlice())
        let packed = packedVp9Frame(ref frame)
        Swag.require(frame.width == Width[index] and frame.height == 193)
        Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == Digests[index])

        if index
        {
            packet[9] = (packet[9] & 0x81) | (24 << 1)
            let filtered = expect Vp9.decodeKeyPicture(packet.toSlice())
            let visible  = packedVp9Frame(ref filtered)
            Swag.require(Hash.Md5.toString(Hash.Md5.compute(visible.toSlice())) == Digests[2])
        }
    }
}

// A missing final tile leaves the previously displayed picture available.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-key-multitile-lossless.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 0)
    let layout = expect Vp9.parseKeyFrameLayout(packet)
    var cursor = layout.tileCursor()
    for 3
    {
        discard expect cursor.next(packet)
    }

    let last     = expect cursor.next(packet)
    let key      = expect File.readAllBytes(videoFixturePath("vp9-profile0.ivf"))
    var decoder: Vp9.Decoder
    let original = unwrap (expect decoder.decodeFrame(expect ivfPacket(key.toSlice(), 0)))
    let storage  = original.frame().luma.storage()
    var outcome: Swag.Error
    discard catch decoder.decodeFrame(packet[until last.offset]) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
    let retained = unwrap (expect decoder.decodeFrame([0x88_u8]))
    Swag.require(retained.info.decodeIndex == 0 and retained.frame().width == 96)
    Swag.require(retained.frame().luma.storage() == storage)
}

// Real sparse and dense 16x16 kernels reconstruct all visible planes exactly.
#test
{
    const Names = ["vp9-profile0-lossy-tx16-sparse.ivf", "vp9-profile0-lossy-tx16-dense.ivf"]
    const Md5   = ["FE113A10E6627EC0703285BEB3C41B7B", "DA0A209708881B2EBE72F7581CAE39C8"]
    for ordinal in Names.count
    {
        let source = expect File.readAllBytes(videoFixturePath(Names[ordinal]))
        let frame  = expect Vp9.decodeKeyPicture(expect ivfPacket(source.toSlice(), 0))
        Swag.require(frame.isValid() and frame.width == 448 and frame.height == 320)
        let packed = packedVp9Frame(ref frame)
        Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == Md5[ordinal])
    }
}

// An ordinary four-tile clip continues to use one decoded surface across rounded picture edges.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-stationary-multitile.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 1)
    var bits   = Vp9.BitReader{bytes: packet}
    let header = expect Vp9.readFrameHeader(ref bits)
    let inter  = expect Vp9.readInterFrameLayout(ref bits, ref header, 513)
    Swag.require(header.kind == .Inter and
                 header.showFrame and
                 not header.errorResilient and
                 not header.hasColorConfig)
    Swag.require(header.refreshFrameFlags == 1 and inter.tiles.refreshFrameContext and inter.tiles.frameParallel)
    Swag.require(inter.tiles.tileColumns == 2 and inter.tiles.tileRows == 2)

    var cursor     = inter.tiles.tileCursor()
    let first      = expect cursor.next(packet)
    let sizeOffset = first.offset + first.size
    discard expect cursor.next(packet)
    discard expect cursor.next(packet)
    let last = expect cursor.next(packet)

    var decoder: Vp9.Decoder
    let key    = unwrap (expect decoder.decodeFrame(expect ivfPacket(source.toSlice(), 0)))
    let luma   = key.frame().luma.storage()
    let cb     = key.frame().chromaB.storage()
    let cr     = key.frame().chromaR.storage()
    let matrix = key.frame().matrix
    let studio = key.frame().studioRange
    var visible: Array!{u8}
    visible.add(packedVp9Frame(key.frame()).toSlice())

    var rejected: Array!{u8}
    rejected.add(packet)
    rejected[1] |= 0x3F     // Refresh every reference if this coded frame succeeds.
    rejected[2] |= 0xC0
    var outcome: Swag.Error
    discard catch decoder.decodeFrame(rejected.toSlice()[until last.offset]) into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    for byte in sizeOffset until sizeOffset + 4
    {
        rejected[byte] = 0     // Declare a zero-length second tile.
    }

    discard catch decoder.decodeFrame(rejected.toSlice()) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
    let retained = unwrap (expect decoder.decodeFrame([0x88_u8]))
    Swag.require(retained.info.decodeIndex == 0 and retained.frame().luma.storage() == luma)
    let other = unwrap (expect decoder.decodeFrame([0x89_u8]))
    Swag.require(other.info.decodeIndex == 0 and other.frame().luma.storage() == luma)

    // The full first P picture publishes three updates used again by the compact later frames.
    for index in 1_u64 until 4
    {
        let picture = unwrap (expect decoder.decodeFrame(expect ivfPacket(source.toSlice(), index)))
        Swag.require(picture.info.decodeIndex == index)
        Swag.require(picture.frame().width == 513 and picture.frame().height == 193)
        Swag.require(picture.frame().matrix == matrix and picture.frame().studioRange == studio)
        Swag.require(picture.frame().luma.storage() == luma and
                     picture.frame().chromaB.storage() == cb and
                     picture.frame().chromaR.storage() == cr)
        visible.add(packedVp9Frame(picture.frame()).toSlice())
    }

    let shown = unwrap (expect decoder.decodeFrame([0x88_u8]))
    Swag.require(shown.info.decodeIndex == 3 and shown.frame().luma.storage() == luma)
    let old = unwrap (expect decoder.decodeFrame([0x89_u8]))
    Swag.require(old.info.decodeIndex == 0 and old.frame().luma.storage() == luma)
    Swag.require(visible.count == 595468)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(visible.toSlice())) == "05E4CABBEF03F4FC4C6E9538D3E7FFFF")
}

// A colorless inter picture cannot reuse a LAST surface with a stale color range.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-stationary-multitile.ivf"))
    var fullRange: Array!{u8}
    fullRange.add(expect ivfPacket(source.toSlice(), 0))
    fullRange[4] |= 0x10     // Profile 0 key color_range bit.
    let header = expect Vp9.parseFrameHeader(fullRange.toSlice())
    Swag.require(header.fullRange)

    var decoder: Vp9.Decoder
    let key  = unwrap (expect decoder.decodeFrame(fullRange.toSlice()))
    let luma = key.frame().luma.storage()
    Swag.require(not key.frame().studioRange)

    let intraSource = expect File.readAllBytes(videoFixturePath("vp9-profile0-intra-only.ivf"))
    let packet      = expect ivfPacket(intraSource.toSlice(), 1)
    let split       = expect Vp9.indexPacket(packet)
    Swag.require(not (expect decoder.decodeFrame(packet[until split.frameSizes[0]])))
    let hidden = unwrap (expect decoder.decodeFrame([0x8A_u8]))
    Swag.require(hidden.info.decodeIndex == 1 and hidden.frame().studioRange)

    var outcome: Swag.Error
    let inter = expect ivfPacket(source.toSlice(), 1)
    discard catch decoder.decodeFrame(inter) into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
    let retained = unwrap (expect decoder.decodeFrame([0x88_u8]))
    Swag.require(retained.info.decodeIndex == 0 and not retained.frame().studioRange)
    Swag.require(retained.frame().luma.storage() == luma)
}

// Absolute quantization and skip are selected independently by the block segment.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-segmented-absolute-skip.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 0)
    let layout = expect Vp9.parseKeyFrameLayout(packet)
    Swag.require(layout.segmentation.absolute and layout.segmentation.features[0, 0].value == 147)
    Swag.require(layout.segmentation.features[1, 3].enabled)
    let frame  = expect Vp9.decodeKeyPicture(packet)
    let packed = packedVp9Frame(ref frame)
    Swag.require(packed.count == 6144)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == "796165C405665D92D1D86222D7E61FCE")

    let filtered  = expect File.readAllBytes(videoFixturePath("vp9-profile0-segmented-absolute-filter.ivf"))
    let altFrame  = expect Vp9.decodeKeyPicture(expect ivfPacket(filtered.toSlice(), 0))
    let altPacked = packedVp9Frame(ref altFrame)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(altPacked.toSlice())) == "796165C405665D92D1D86222D7E61FCE")
}

// A chroma filter edge uses the positive-side segment, including at the odd crop.
#test
{
    const Names = ["vp9-profile0-segmented-filter-absolute-odd.ivf", "vp9-profile0-segmented-filter-absolute-zero-edge.ivf",
                   "vp9-profile0-segmented-filter-delta-odd.ivf"]
    const Md5 = ["0760E82331589A7826EE8D82076E0BB8", "BC8A12C9E591FE7A43B58B2BE43FD161", "0760E82331589A7826EE8D82076E0BB8"]
    const Expected: [3, 3] u8 = [[0, 24, 24], [24, 0, 24], [1, 44, 32]]
    for index in Names.count
    {
        let source = expect File.readAllBytes(videoFixturePath(Names[index]))
        let packet = expect ivfPacket(source.toSlice(), 0)
        let layout = expect Vp9.parseKeyFrameLayout(packet)
        let levels = Vp9.keySegmentFilterLevels(ref layout.loopFilter, ref layout.segmentation)
        for segment in 3_u32
        {
            Swag.require(levels[segment] == Expected[index, segment])
        }

        let frame  = expect Vp9.decodeKeyPicture(packet)
        let packed = packedVp9Frame(ref frame)
        Swag.require(frame.width == 65 and frame.height == 24 and packed.count == 2352)
        Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == Md5[index])

        if index == 2
        {
            var segmentation = layout.segmentation
            segmentation.features[0, 1].value = -40
            segmentation.features[2, 1]       = Vp9.SegmentFeature{true, 50}
            let raised = Vp9.keySegmentFilterLevels(ref layout.loopFilter, ref segmentation)
            Swag.require(raised[0] == 1 and raised[2] == 63)
            var filter = layout.loopFilter
            filter.refDeltas[0] = -3
            let lowered = Vp9.keySegmentFilterLevels(ref filter, ref segmentation)
            Swag.require(lowered[0] == 0 and lowered[1] == 40 and lowered[2] == 60)
        }
    }
}

// A fixed segment level also applies across both seams of the odd four-tile picture.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-segmented-filter-multitile.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 0)
    let layout = expect Vp9.parseKeyFrameLayout(packet)
    Swag.require(layout.tileColumns == 2 and
                 layout.tileRows == 2 and
                 layout.segmentation.enabled and
                 not layout.segmentation.updateMap)
    let frame  = expect Vp9.decodeKeyPicture(packet)
    let packed = packedVp9Frame(ref frame)
    Swag.require(frame.width == 513 and frame.height == 193 and packed.count == 148867)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == "37DFA652B614D32CAEF538E674D839D5")
}

// Switchable filters affect the syntax and saved context of stationary pictures.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-stationary-switchable.ivf"))
    var decoder: Vp9.Decoder
    let key    = unwrap (expect decoder.decodeFrame(expect ivfPacket(source.toSlice(), 0)))
    let luma   = key.frame().luma.storage()
    let cb     = key.frame().chromaB.storage()
    let cr     = key.frame().chromaR.storage()
    var visible: Array!{u8}
    visible.add(packedVp9Frame(key.frame()).toSlice())

    for index in 1_u64 until 9
    {
        if index == 3
        {
            // A failed refresh must retain the filter probabilities and the reference slots.
            const Rejected = [0x86_u8, 0x3F, 0xC0, 0x92, 0x78, 0x00, 0x00, 0x00, 0x00, 0xA8,
                              0x29, 0xFD, 0xBF, 0xFF, 0x1B, 0xFF, 0x4B, 0xFF, 0xAB, 0xFF,
                              0xC8, 0x7F, 0xF7, 0xBF, 0xF5, 0x7F, 0xFB, 0xB0, 0x00, 0x00,
                              0x00, 0x7F]
            var outcome: Swag.Error
            discard catch decoder.decodeFrame(Rejected) into outcome
            Swag.require(outcome.value() is InvalidFormatError)
            let current = unwrap (expect decoder.decodeFrame([0x88_u8]))
            Swag.require(current.info.decodeIndex == 2 and current.frame().luma.storage() == luma)
            let old = unwrap (expect decoder.decodeFrame([0x89_u8]))
            Swag.require(old.info.decodeIndex == 0 and old.frame().luma.storage() == luma)
        }

        let packet = expect ivfPacket(source.toSlice(), index)
        var bits   = Vp9.BitReader{bytes: packet}
        let header = expect Vp9.readFrameHeader(ref bits)
        let layout = expect Vp9.readInterFrameLayout(ref bits, ref header, 24)
        Swag.require(layout.switchableInterpolation == (index != 2) and header.errorResilient == (index == 7))
        Swag.require(layout.tiles.quantization.lossless == (index != 5))
        if index == 4
        {
            Swag.require(layout.highPrecisionMotion and layout.tiles.compressedSize == 2)
        }

        if index == 5
        {
            // The lossless shortcut must not accept a truncated lossy header.
            let prefix = layout.tiles.compressedOffset
            var truncated: Array!{u8}
            truncated.add(packet[until prefix + 2])
            truncated.add(packet[prefix + layout.tiles.compressedSize until packet.count])
            truncated[prefix - 1] = 2 << 3
            var outcome: Swag.Error
            discard catch decoder.decodeFrame(truncated.toSlice()) into outcome
            Swag.require(outcome.value() is InvalidFormatError)
        }

        let picture = unwrap (expect decoder.decodeFrame(packet))
        Swag.require(picture.info.decodeIndex == index)
        Swag.require(picture.frame().width == 24 and picture.frame().height == 24)
        Swag.require(picture.frame().luma.storage() == luma and
                     picture.frame().chromaB.storage() == cb and
                     picture.frame().chromaR.storage() == cr)
        visible.add(packedVp9Frame(picture.frame()).toSlice())
    }

    Swag.require(visible.count == 7776)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(visible.toSlice())) == "F9160D5FFD0E43D84B19D5135FA5D866")
}

// The four-tile AQ map selects different strengths across odd visible edges.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-segmented-filter-multitile-map.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 0)
    let layout = expect Vp9.parseKeyFrameLayout(packet)
    Swag.require(layout.tileColumns == 2 and layout.tileRows == 2 and layout.segmentation.updateMap)
    let frame  = expect Vp9.decodeKeyPicture(packet)
    let packed = packedVp9Frame(ref frame)
    Swag.require(frame.width == 511 and frame.height == 191 and packed.count == 146753)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == "069C6B93D5CE2E0B8AA64BCC5C18018E")
}

// Stock libvpx can predict later stationary frames from backward-adapted probabilities.
#test
{
    const Names   = ["vp9-profile0-stationary-nonparallel.ivf", "vp9-profile0-stationary-nonparallel-multitile.ivf"]
    const Width   = [128_s32, 513]
    const Height  = [96_s32, 193]
    const Digests = ["3E450E7E08953612EEE6F85C52660B61", "05E4CABBEF03F4FC4C6E9538D3E7FFFF"]

    for fixture in Names.count
    {
        let source = expect File.readAllBytes(videoFixturePath(Names[fixture]))
        var decoder: Vp9.Decoder
        var visible: Array!{u8}
        let key    = unwrap (expect decoder.decodeFrame(expect ivfPacket(source.toSlice(), 0)))
        let luma   = key.frame().luma.storage()
        let cb     = key.frame().chromaB.storage()
        let cr     = key.frame().chromaR.storage()
        visible.add(packedVp9Frame(key.frame()).toSlice())

        for index in 1_u64 until 4
        {
            let packet = expect ivfPacket(source.toSlice(), index)
            var bits   = Vp9.BitReader{bytes: packet}
            let header = expect Vp9.readFrameHeader(ref bits)
            let layout = expect Vp9.readInterFrameLayout(ref bits, ref header, cast(u32, Width[fixture]))
            Swag.require(layout.tiles.refreshFrameContext and not layout.tiles.frameParallel)
            Swag.require(layout.tiles.tileColumns == 1 + fixture and layout.tiles.tileRows == 1 + fixture)
            let picture = unwrap (expect decoder.decodeFrame(packet))
            Swag.require(picture.info.decodeIndex == index)
            Swag.require(picture.frame().width == Width[fixture] and picture.frame().height == Height[fixture])
            Swag.require(picture.frame().luma.storage() == luma and
                         picture.frame().chromaB.storage() == cb and
                         picture.frame().chromaR.storage() == cr)
            visible.add(packedVp9Frame(picture.frame()).toSlice())
        }

        Swag.require(Hash.Md5.toString(Hash.Md5.compute(visible.toSlice())) == Digests[fixture])
    }
}

// Backward updates begin at the saved context and publish only after the tile succeeds.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-stationary-adaptation.ivf"))
    var decoder: Vp9.Decoder
    var visible: Array!{u8}
    let key    = unwrap (expect decoder.decodeFrame(expect ivfPacket(source.toSlice(), 0)))
    let luma   = key.frame().luma.storage()
    visible.add(packedVp9Frame(key.frame()).toSlice())

    for index in 1_u64 until 9
    {
        if index == 3
        {
            const Rejected = [0x86_u8, 0x3F, 0xC0, 0x92, 0x68, 0x00, 0x00, 0x00, 0x00, 0x90,
                              0x29, 0xC9, 0xFF, 0xE3, 0x7D, 0xA7, 0xED, 0xFF, 0xA7, 0x7D,
                              0xEF, 0xFE, 0xAF, 0xE5, 0x00, 0x00, 0x00, 0x00, 0x7F]
            var outcome: Swag.Error
            discard catch decoder.decodeFrame(Rejected) into outcome
            Swag.require(outcome.value() is InvalidFormatError)
            let retained = unwrap (expect decoder.decodeFrame([0x88_u8]))
            Swag.require(retained.info.decodeIndex == 2 and retained.frame().luma.storage() == luma)
            let old = unwrap (expect decoder.decodeFrame([0x89_u8]))
            Swag.require(old.info.decodeIndex == 0 and old.frame().luma.storage() == luma)
        }

        let packet = expect ivfPacket(source.toSlice(), index)
        var bits   = Vp9.BitReader{bytes: packet}
        let header = expect Vp9.readFrameHeader(ref bits)
        let layout = expect Vp9.readInterFrameLayout(ref bits, ref header, 24)
        Swag.require(layout.tiles.frameParallel == (index == 5 or index == 7))
        Swag.require(layout.tiles.refreshFrameContext == (index != 3 and index != 6 and index != 7))
        Swag.require(layout.switchableInterpolation == (index != 2))

        let picture = unwrap (expect decoder.decodeFrame(packet))
        Swag.require(picture.info.decodeIndex == index)
        Swag.require(picture.frame().luma.storage() == luma)
        visible.add(packedVp9Frame(picture.frame()).toSlice())
    }

    Swag.require(visible.count == 7776)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(visible.toSlice())) == "F9160D5FFD0E43D84B19D5135FA5D866")
}

// Both late tile errors occur after span validation and leave reference slots untouched.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-key-multitile-lossy.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 0)
    let layout = expect Vp9.parseKeyFrameLayout(packet)
    Swag.require(layout.tileColumns == 2 and layout.tileRows == 2)
    var cursor = layout.tileCursor()
    discard expect cursor.next(packet)
    discard expect cursor.next(packet)
    let third = expect cursor.next(packet)
    let last  = expect cursor.next(packet)
    Swag.require(third.size > 1 and last.size > 1)

    // Keep the marker byte and all other tiles. The truncated entropy fails after
    // both the top row of this column and its final tile's marker have been read.
    var shortThird: Array!{u8}
    shortThird.add(packet[until third.offset - 4])
    shortThird.add([0_u8, 0, 0, 1])
    shortThird.add(packet[third.offset until third.offset + 1])
    shortThird.add(packet[last.offset until packet.count])
    assertVp9TileRetry(packet, shortThird.toSlice(), 2)

    let shortLast = packet[until last.offset + 1]
    assertVp9TileRetry(packet, shortLast, 3)
}

func assertVp9TileRetry(packet, truncated: [..] const u8, truncatedIndex: u32)
{
    let layout = expect Vp9.parseKeyFrameLayout(truncated)
    var cursor = layout.tileCursor()
    for index in 4_u32
    {
        let span = expect cursor.next(truncated)
        if index == truncatedIndex
        {
            Swag.require(span.size == 1)
            discard expect Vp9.startRangeReader(truncated[span.offset until span.offset + span.size])
        }
    }

    let source   = expect File.readAllBytes(videoFixturePath("vp9-profile0.ivf"))
    var decoder: Vp9.Decoder
    let original = unwrap (expect decoder.decodeFrame(expect ivfPacket(source.toSlice(), 0)))
    let luma     = original.frame().luma.storage()
    var outcome: Swag.Error
    discard catch decoder.decodeFrame(truncated) into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    let shown = unwrap (expect decoder.decodeFrame([0x88_u8]))
    Swag.require(shown.info.decodeIndex == 0 and shown.frame().luma.storage() == luma)
    let retry  = unwrap (expect decoder.decodeFrame(packet))
    let packed = packedVp9Frame(retry.frame())
    Swag.require(retry.info.decodeIndex == 1 and retry.frame().width == 513 and retry.frame().height == 193)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == "41F6A5D5324FC9153E18800341361627")
}

// An edited lossless P picture owns its residuals while unchanged repeats reuse LAST.
#test
{
    const Names   = ["vp9-profile0-lossless-inter-planes.ivf", "vp9-profile0-lossless-inter-one.ivf", "vp9-profile0-lossless-inter-directed-empty.ivf", "vp9-profile0-lossless-inter-ordinary.ivf"]
    const Width   = [128_s32, 128, 24, 128]
    const Height  = [96_s32, 96, 24, 96]
    const Digests = ["1B8CEF3FA93FF357A56C630101E605E5", "2A4C1FC2EDA90D3E193E09426EED4B59", "019EB2488A118327E511F2D29D0D954A", "1B8CEF3FA93FF357A56C630101E605E5"]
    for fixture in Names.count
    {
        let source          = expect File.readAllBytes(videoFixturePath(Names[fixture]))
        var decoder: Vp9.Decoder
        var visible: Array!{u8}
        let key             = unwrap (expect decoder.decodeFrame(expect ivfPacket(source.toSlice(), 0)))
        let keyPixels       = packedVp9Frame(key.frame())
        let keyStorage      = [key.frame().luma.storage(), key.frame().chromaB.storage(), key.frame().chromaR.storage()]
        let keyDigest       = Hash.Md5.toString(Hash.Md5.compute(keyPixels.toSlice()))
        let matrix          = key.frame().matrix
        let studio          = key.frame().studioRange
        var previousStorage = keyStorage
        visible.add(keyPixels.toSlice())

        if not fixture
        {
            var rejected: Array!{u8}
            rejected.add(expect ivfPacket(source.toSlice(), 1))
            rejected[1] = 0xFF     // A successful submission would refresh every slot.
            var outcome: Swag.Error
            discard catch decoder.decodeFrame(rejected.toSlice()[until 35]) into outcome
            Swag.require(outcome.value() is InvalidFormatError)
            let retained = unwrap (expect decoder.decodeFrame([0x88_u8]))
            Swag.require(retained.info.decodeIndex == 0 and retained.frame().luma.storage() == keyStorage[0])
            Swag.require(retained.frame().chromaB.storage() == keyStorage[1] and retained.frame().chromaR.storage() == keyStorage[2])
            let retainedPixels = packedVp9Frame(retained.frame())
            Swag.require(Hash.Md5.toString(Hash.Md5.compute(retainedPixels.toSlice())) == keyDigest)
        }

        for index in 1_u64 until 5
        {
            let frame = unwrap (expect decoder.decodeFrame(expect ivfPacket(source.toSlice(), index)))
            Swag.require(frame.info.decodeIndex == index)
            Swag.require(frame.frame().width == Width[fixture] and frame.frame().height == Height[fixture])
            Swag.require(frame.frame().matrix == matrix and frame.frame().studioRange == studio)
            let storage = [frame.frame().luma.storage(), frame.frame().chromaB.storage(), frame.frame().chromaR.storage()]
            for plane in 3_u32
            {
                Swag.require((storage[plane] != previousStorage[plane]) == ((index & 1) != 0))
            }

            previousStorage = storage
            visible.add(packedVp9Frame(frame.frame()).toSlice())
        }

        let old = unwrap (expect decoder.decodeFrame([0x89_u8]))
        Swag.require(old.info.decodeIndex == 0 and old.frame().luma.storage() == keyStorage[0])
        Swag.require(old.frame().chromaB.storage() == keyStorage[1] and old.frame().chromaR.storage() == keyStorage[2])
        let oldPixels = packedVp9Frame(old.frame())
        Swag.require(Hash.Md5.toString(Hash.Md5.compute(oldPixels.toSlice())) == keyDigest)
        Swag.require(Hash.Md5.toString(Hash.Md5.compute(visible.toSlice())) == Digests[fixture])
    }
}

// A clipped intra block in an otherwise stationary P picture remains unsupported.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-lossless-inter-crop.ivf"))
    var decoder: Vp9.Decoder
    let key    = unwrap (expect decoder.decodeFrame(expect ivfPacket(source.toSlice(), 0)))
    let luma   = key.frame().luma.storage()
    Swag.require(key.frame().width == 129 and key.frame().height == 97)
    let original = packedVp9Frame(key.frame())
    var outcome: Swag.Error
    discard catch decoder.decodeFrame(expect ivfPacket(source.toSlice(), 1)) into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
    let retained = unwrap (expect decoder.decodeFrame([0x88_u8]))
    Swag.require(retained.info.decodeIndex == 0 and retained.frame().luma.storage() == luma)
    let pixels = packedVp9Frame(retained.frame())
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(pixels.toSlice())) == Hash.Md5.toString(Hash.Md5.compute(original.toSlice())))
}

// A clipped 4:2:0 key with four tile columns and two tile rows keeps all seams exact.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0-key-four-columns.ivf"))
    let packet = expect ivfPacket(source.toSlice(), 0)
    let layout = expect Vp9.parseKeyFrameLayout(packet)
    Swag.require(layout.tileColumns == 4 and layout.tileRows == 2 and layout.loopFilter.level == 3)
    let frame  = expect Vp9.decodeKeyPicture(packet)
    let packed = packedVp9Frame(ref frame)
    Swag.require(frame.width == 1025 and frame.height == 193 and packed.count == 297347)
    Swag.require(Hash.Md5.toString(Hash.Md5.compute(packed.toSlice())) == "46A9DD55A0544342222B580DDC4F6190")
}

// Forward 4×4 inter probabilities persist only in the selected VP9 entropy context.
// The residual after frame seven uses context two as it stood before that all-skip frame.
#test
{
    const Truncated = [0x86_u8, 0x3F, 0xC0, 0x02, 0x1E, 0x00, 0x00, 0x00,
                       0x00, 0x14, 0x4A, 0x5F, 0x5E, 0x27, 0x30, 0xA0,
                       0x00, 0x00, 0x00, 0x00, 0x7C, 0xFA, 0xFC, 0x83]
    const Backward = [0x86_u8, 0x3F, 0xC0, 0x02, 0x1A, 0x00, 0x00, 0x00,
                      0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x7C, 0xC2,
                      0xAD, 0x24, 0x70, 0x25, 0x9A, 0xC0, 0x00, 0x00]
    const Repeated = [false, false, false, false, false, true, false, true, false, false, true, false]
    let source       = expect File.readAllBytes(videoFixturePath("vp9-profile0-lossless-inter-contexts.ivf"))
    var decoder: Vp9.Decoder
    var visible: Array!{u8}
    let key          = unwrap (expect decoder.decodeFrame(expect ivfPacket(source.toSlice(), 0)))
    let keyLuma      = key.frame().luma.storage()
    let keyBytes     = packedVp9Frame(key.frame())
    var previousLuma = keyLuma
    visible.add(keyBytes.toSlice())

    for index in 1_u64 until Repeated.count
    {
        if index == 9
        {
            // Both failed packets request a refresh of every reference slot.
            var badTile:     Swag.Error
            var unsupported: Swag.Error
            discard catch decoder.decodeFrame(Truncated) into badTile
            Swag.require(badTile.value() is InvalidFormatError)
            discard catch decoder.decodeFrame(Backward) into unsupported
            Swag.require(unsupported.value() is UnsupportedFormatError)

            let retained = unwrap (expect decoder.decodeFrame([0x88_u8]))
            Swag.require(retained.info.decodeIndex == index - 1 and retained.frame().luma.storage() == previousLuma)
            let other = unwrap (expect decoder.decodeFrame([0x89_u8]))
            Swag.require(other.info.decodeIndex == 0 and other.frame().luma.storage() == keyLuma)
            let original = packedVp9Frame(other.frame())
            Swag.require(Hash.Md5.toString(Hash.Md5.compute(original.toSlice())) == Hash.Md5.toString(Hash.Md5.compute(keyBytes.toSlice())))
        }

        let frame = unwrap (expect decoder.decodeFrame(expect ivfPacket(source.toSlice(), index)))
        Swag.require(frame.info.decodeIndex == index and frame.frame().width == 24 and frame.frame().height == 24)
        let luma = frame.frame().luma.storage()
        Swag.require((luma == previousLuma) == Repeated[index])
        previousLuma = luma
        visible.add(packedVp9Frame(frame.frame()).toSlice())
    }

    Swag.require(Hash.Md5.toString(Hash.Md5.compute(visible.toSlice())) == "E2A45AA15833EEA6802644481A423CA4")
}

// Four rows of a vertical eight-wide edge can be flat, narrow, or rejected independently.
// The two groups select distinct segment thresholds.
#test
{
    const Samples: [8, 8] u8 = [[100, 108, 108, 30, 99, 254, 200, 0],
                                [100, 108, 106, 30, 100, 254, 100, 0],
                                [100, 108, 108, 30, 101, 255, 100, 24],
                                [100, 108, 100, 30, 100, 255, 100, 0],
                                [108, 100, 112, 230, 112, 250, 112, 0],
                                [108, 100, 112, 230, 111, 250, 112, 0],
                                [108, 100, 116, 230, 113, 255, 112, 0],
                                [108, 100, 112, 230, 112, 250, 112, 0]]
    const Expected: [8, 8] u8 = [[100, 108, 108, 30, 99, 254, 200, 0],
                                 [101, 107, 106, 30, 100, 254, 100, 0],
                                 [102, 106, 108, 30, 101, 254, 100, 24],
                                 [103, 105, 104, 30, 100, 253, 100, 0],
                                 [105, 103, 108, 230, 112, 252, 112, 0],
                                 [106, 102, 112, 230, 111, 251, 112, 0],
                                 [107, 101, 116, 230, 113, 255, 112, 0],
                                 [108, 100, 112, 230, 112, 250, 112, 0]]
    const Padding = 101_u8
    var frame: PlanarFrame
    frame.resize(16, 16)
    Memory.set(frame.luma.storage(), Padding, frame.luma.count)
    for row in 8_u64
    {
        for column in 8_u64
        {
            frame.luma[column * frame.strideLuma + row + 4] = Samples[row, column]
        }
    }

    var masks: Vp9.KeyLoopMasks
    masks.luma.resize(4, 4)
    masks.chroma.resize(2, 2)
    masks.luma.vertical[2] = cast(u8, Vp9.LoopWidth.Eight)
    masks.luma.vertical[6] = cast(u8, Vp9.LoopWidth.Eight) | (1_u8 << Vp9.LoopSegmentShift)
    let levels: [8] u8 = [24, 8, 0, 0, 0, 0, 0, 0]
    Vp9.filterSegmentedKeyPicture(ref frame, 2, 2, 0, ref levels, ref masks)
    for sample in frame.luma.count
    {
        let row    = sample / frame.strideLuma
        let column = sample % frame.strideLuma
        let value  = column >= 4 and column < 12 and row < 8 ? Expected[column - 4, row] : Padding
        Swag.require(frame.luma[sample] == value)
    }
}
