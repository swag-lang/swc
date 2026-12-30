#global #[Swag.StrictSafety]

#global private

using Core, Core.Errors

// Decodes every packet of an IVF fixture and compares each shown picture with the reference decoders.
func checkStream(name: string, workers = 4_u32)
{
    let savedWorkers = Swag.workerCount()
    defer Swag.setWorkerCount(savedWorkers)
    Swag.setWorkerCount(workers)
    let bytes   = expect File.readAllBytes(videoFixturePath(name))
    let digests = av1Digests(name)
    let decoder = Memory.new!{Av1.Decoder}()
    defer Memory.delete(decoder)

    var shown:  u64
    var packed: Array!{u8}
    for index in ivfPacketCount(bytes.toSlice())
    {
        let surface = unwrap expect decoder.decodePacket(expect ivfPacket(bytes.toSlice(), index))
        packed.clear()
        packAv1Picture(surface, ref packed)
        Swag.require(av1Digest(packed.toSlice()) == digests[shown])
        shown += 1
    }

    Swag.require(shown == digests.count)
}

func ivfPacketCount(bytes: [..] const u8)->u64
{
    var count: u64
    var offset = 32_u64
    while offset < bytes.count
    {
        offset += 12 + Math.make32(bytes[offset + 3], bytes[offset + 2], bytes[offset + 1], bytes[offset])
        count  += 1
    }

    return count
}

// Returns the message of the first failure while decoding, or an empty string.
func decodeFailure(decoder: *Av1.Decoder, packet: [..] const u8)->String
{
    var outcome: Swag.Error
    discard catch decoder.decodePacket(packet) into outcome
    return av1Failure(ref outcome)
}

// Frames smaller than a superblock, and past one by a few samples.
#test
{
    checkStream("av1-aom-size-16x18.ivf")
    checkStream("av1-aom-size-34x64.ivf")
    checkStream("av1-aom-size-66x66.ivf")
}

// Symbol tables that adapt or not, and motion projected from the references.
#test
{
    checkStream("av1-aom-cdf-update.ivf")
    checkStream("av1-aom-motion-field.ivf")
}

// Grain covers the shown pictures and leaves the references as they are.
#test
{
    checkStream("av1-aom-film-grain-8bit.ivf")
    checkStream("av1-aom-film-grain-10bit.ivf")
}

// The last spatial layer of a packet is the one it shows.
#test
{
    checkStream("av1-aom-spatial-layers.ivf")
    checkStream("av1-aom-temporal-layers.ivf")
}

// Palettes, copies inside of a frame, and chroma sampling other than 4:2:0.
#test
{
    checkStream("av1-screen-420.ivf")
    checkStream("av1-screen-444.ivf")
}

#test
{
    checkStream("av1-aom-monochrome-10bit.ivf")
    checkStream("av1-422-12bit.ivf")
    checkStream("av1-444-10bit.ivf")
}

// Frames coded at another size than their references, or widened after decoding.
#test
{
    checkStream("av1-resize.ivf")
    checkStream("av1-superres.ivf")
}

#test
{
    checkStream("av1-lossless.ivf")
    checkStream("av1-segments.ivf")
    checkStream("av1-cyclic.ivf")
    checkStream("av1-deltas.ivf")
    checkStream("av1-switch.ivf")
}

// Tiles in several groups give the same pictures on one worker and on several.
#test
{
    checkStream("av1-tiles.ivf", workers: 1)
    checkStream("av1-tiles.ivf", workers: 4)
}

// A packet that misses its end fails, and leaves the pictures before it available.
#test
{
    let bytes   = expect File.readAllBytes(videoFixturePath("av1-tiles.ivf"))
    let digests = av1Digests("av1-tiles.ivf")
    let decoder = Memory.new!{Av1.Decoder}()
    defer Memory.delete(decoder)
    let key  = expect ivfPacket(bytes.toSlice(), 0)
    let next = expect ivfPacket(bytes.toSlice(), 1)
    Swag.require(decodeFailure(decoder, next) == "AV1 frame comes before its sequence")
    Swag.require((expect decoder.decodePacket(key)) != null)
    for cut in 1_u64 until next.count
    {
        // The hidden frame before the picture may remain whole, but never the picture itself.
        var outcome: Swag.Error
        let picture = catch decoder.decodePacket(next[until next.count - cut]) into outcome orelse null
        Swag.require(picture == null)
    }

    discard expect decoder.decodePacket(key)
    var packed: Array!{u8}
    packAv1Picture(unwrap expect decoder.decodePacket(next), ref packed)
    Swag.require(av1Digest(packed.toSlice()) == digests[1])

    // After a reset the same packet has no sequence to belong to.
    decoder.reset()
    Swag.require(decodeFailure(decoder, next) == "AV1 frame comes before its sequence")
}

// Changed bytes fail or decode to other samples, and the next key picture is exact again.
#test
{
    let bytes   = expect File.readAllBytes(videoFixturePath("av1-aom-size-66x66.ivf"))
    let digests = av1Digests("av1-aom-size-66x66.ivf")
    let decoder = Memory.new!{Av1.Decoder}()
    defer Memory.delete(decoder)
    let key  = expect ivfPacket(bytes.toSlice(), 0)
    let next = expect ivfPacket(bytes.toSlice(), 1)
    var damaged: Array!{u8}
    for index in key.count + next.count
    {
        discard decodeFailure(decoder, key)
        let source = index < key.count ? key : next
        let at     = index < key.count ? index : index - key.count
        damaged.clear()
        damaged.add(source)
        damaged[at] ^= cast(u8, 1_u32 << cast(u32, index % 8))
        discard decodeFailure(decoder, damaged.toSlice())
    }

    var packed: Array!{u8}
    packAv1Picture(unwrap expect decoder.decodePacket(key), ref packed)
    Swag.require(av1Digest(packed.toSlice()) == digests[0])
}

// A changed bit gives a block a segment past those of the frame, whatever segment its neighbors predict.
#test
{
    let bytes   = expect File.readAllBytes(videoFixturePath("av1-cyclic.ivf"))
    let decoder = Memory.new!{Av1.Decoder}()
    defer Memory.delete(decoder)
    discard expect decoder.decodePacket(expect ivfPacket(bytes.toSlice(), 0))
    var damaged: Array!{u8}
    for bit in [33_u32, 91]
    {
        damaged.clear()
        damaged.add(expect ivfPacket(bytes.toSlice(), 1))
        damaged[bit / 8] ^= cast(u8, 1_u32 << (bit % 8))
        Swag.require(decodeFailure(decoder, damaged.toSlice()) == "AV1 block has a segment out of range")
    }
}
