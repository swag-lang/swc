#global private

using Core, Core.Errors

func fixtureBytes(name: string)->Array!{u8} => expect File.readAllBytes(videoFixturePath(name))

// Fills `damaged` with `bytes` of which `count` have another value from `first` on.
func damage(damaged: *Array!{u8}, bytes: [..] const u8, random: *Random.Generator!{Random.MersenneTwister64}, first, count: u64)
{
    damaged.clear()
    damaged.add(bytes)
    for _ in count
    {
        damaged[first + random.nextU64() % (bytes.count - first)] = cast(u8, random.nextU64() & 255)
    }
}

// Simple and main profile, and the progressive pictures, fields and interlaced frames of the
// advanced one: intra, predicted, bidirectional and skipped pictures with every tool of the format.
#test
{
    const Samples = [
        {kind: "simple",      count: 0_u32, codec: "Windows Media Video 9"},
        {kind: "main",        count: 3,     codec: "Windows Media Video 9"},
        {kind: "progressive", count: 4,     codec: "VC-1"},
        {kind: "fields",      count: 4,     codec: "VC-1"},
        {kind: "frames",      count: 4,     codec: "VC-1"}]
    for sample in Samples
    {
        for number in Math.max(sample.count, 1)
        {
            let name   = sample.count ? Format.toString("generated-vc1-%-%", sample.kind, number + 1) : Format.toString("generated-vc1-%", sample.kind)
            let bytes  = fixtureBytes(Format.toString("%.mkv", name))
            let onDisk = expect Reader.open(videoFixturePath(Format.toString("%.mkv", name)))
            Swag.require(onDisk.streamInfo().codecName == sample.codec, name)
            var reader = expect Reader.openMemory("clip.mkv", bytes.toSlice())
            videoRequirePictures(ref reader, name)
        }
    }
}

// Pictures coded at half the width, half the height, and both.
#test
{
    for name in ["generated-wmv9-narrow", "generated-wmv9-short", "generated-wmv9-halved"]
    {
        let bytes  = fixtureBytes(Format.toString("%.mkv", name))
        var reader = expect Reader.openMemory("clip.mkv", bytes.toSlice())
        videoRequirePictures(ref reader, name)
    }
}

// Groups of pictures in every container that carries the format. Pictures are not shown in the
// order they are stored, and a seek starts at the group of its picture.
#test
{
    for fixture in ["generated-vc1-groups.mkv", "generated-vc1-groups.mp4", "generated-vc1-groups.ts", "generated-wmv9-groups.mkv", "generated-wmv9-groups.avi"]
    {
        let bytes  = fixtureBytes(fixture)
        var reader = expect Reader.openMemory(fixture, bytes.toSlice())
        Swag.require(reader.frameCount() == 12, fixture)
        for index in reader.frameCount()
        {
            Swag.require(Math.abs(reader.frameTimestamp(index) - cast(f64, index) / 25) < 0.0011, fixture)
            Swag.require(reader.syncFrameAt(index) == (index + 3) / 4 * 4, fixture)
        }

        videoRequirePictures(ref reader, unwrap Path.fileNameWithoutExtension(fixture))
    }
}

// A picture that lost its data takes along those that refer to it, and the next group is whole.
#test
{
    const Name = "generated-vc1-groups.mkv"
    var bytes = fixtureBytes(Name)
    var whole = expect Reader.openMemory(Name, bytes.toSlice())

    // The second group starts with its second sequence header.
    const SequenceCode = "\x00\x00\x01\x0F"
    var starts: Array!{u64}
    for index in bytes.count - 4 where Slice.equals(bytes.toSlice()[index until index + 4], cast([..] const u8, SequenceCode))
    {
        starts.add(index)
    }

    // The first one is in the setup of the track.
    Swag.require(starts.count == 4)
    for index in starts[2] + 40 until starts[2] + 52
    {
        bytes[index] = 0
    }

    var reader = expect Reader.openMemory(Name, bytes.toSlice())
    var picture, original: PlanarFrame
    requireError(try reader.decodeFramePlanesInto(ref picture, 4), InvalidFormatError)
    Swag.require(reader.missingFramesAt(4).first == 4 and reader.missingFramesAt(4).end == 8)
    for index in 12_u64 where index < 4 or index >= 8
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        expect whole.decodeFramePlanesInto(ref original, index)
        Swag.require(Slice.equals(picture.luma.toSlice(), original.luma.toSlice()))
        Swag.require(Slice.equals(picture.chromaB.toSlice(), original.chromaB.toSlice()))
        Swag.require(Slice.equals(picture.chromaR.toSlice(), original.chromaR.toSlice()))
    }
}

// Damage anywhere is an error or another picture.
#test
{
    for name in [
        "generated-vc1-main-2.mkv",
        "generated-vc1-progressive-1.mkv",
        "generated-vc1-fields-1.mkv",
        "generated-vc1-frames-4.mkv",
        "generated-vc1-groups.ts",
        "generated-vc1-groups.mp4",
        "generated-wmv9-groups.avi"]
    {
        let bytes = fixtureBytes(name)
        var random: Random.Generator!{Random.MersenneTwister64}
        random.seedU64(53)
        for turn in 150_u64
        {
            var damaged: Array!{u8}
            damage(ref damaged, bytes.toSlice(), ref random, 0, 1 + turn % 6)
            var rejected: Swag.Error
            var reader = catch Reader.openMemory(name, damaged.toSlice()) into rejected orelse {}
            if not rejected.isEmpty()
            {
                continue
            }

            var picture: PlanarFrame
            for index in Math.min(reader.frameCount(), 4)
            {
                catch reader.decodeFramePlanesInto(ref picture, index)
            }
        }
    }
}
