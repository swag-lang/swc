#global private

using Core, Core.Errors, Core.File

// Requires the reader to show the same pictures as `alone`, whose first one is at `origin` here.
func requireSamePicture(reader, alone: *Reader, origin, index: u64)
{
    var actual, expected: PlanarFrame
    expect reader.decodeFramePlanesInto(ref actual, origin + index)
    expect alone.decodeFramePlanesInto(ref expected, index)
    Swag.require(actual.width == expected.width and actual.height == expected.height)
    Swag.require(actual.luma.toSlice() == expected.luma.toSlice())
    Swag.require(actual.chromaB.toSlice() == expected.chromaB.toSlice())
    Swag.require(actual.chromaR.toSlice() == expected.chromaR.toSlice())
}

// Three sequences share parameter-set identifiers but not their depth or their tools. Every
// picture is the one its own stream shows, whatever order the seeks cross the changes in.
#test
{
    let names = ["ffmpeg-hevc-annexb-main.hevc", "ffmpeg-hevc-annexb-main10.hevc", "x265-cu-lossless.hevc"]
    var bytes:   Array!{u8}
    var streams: [3] Array!{u8}
    var alone:   [3] Reader
    var origins: [4] u64
    for name, index in names
    {
        streams[index] = expect readAllBytes(videoFixturePath(name))
        bytes.add(streams[index].toSlice())
        alone[index]       = expect Reader.openMemory(name, streams[index].toSlice())
        origins[index + 1] = origins[index] + alone[index].frameCount()
    }

    var reader = expect Reader.openMemory("joined.hevc", bytes.toSlice())
    Swag.require(reader.frameCount() == origins[3])
    for stream in [0_u64, 1, 2, 0, 2, 1, 0]
    {
        for index in alone[stream].frameCount()
        {
            requireSamePicture(ref reader, ref alone[stream], origins[stream], index)
        }
    }

    for rank in [origins[3] - 1, 0, origins[2], origins[1] - 1, origins[1], origins[2] - 1]
    {
        let stream = rank >= origins[2] ? 2_u64 : (rank >= origins[1] ? 1 : 0)
        requireSamePicture(ref reader, ref alone[stream], origins[stream], rank - origins[stream])
    }
}

// Returns the parameter sets of `bytes` and its units from the coded picture `picture` on, which
// starts there with the unit type `kind`.
func startingAt(bytes: [..] const u8, picture: u64, kind: u8)->Array!{u8}
{
    var result:   Array!{u8}
    var pictures: u64
    for at in bytes.count - 4 where not bytes[at] and not bytes[at + 1] and bytes[at + 2] == 1
    {
        if ((bytes[at + 3] >> 1) & 63) >= 32
        {
            continue
        }

        if not pictures
        {
            result.add(bytes[until at])
        }

        if pictures == picture
        {
            let start = result.count
            result.add(bytes[at until bytes.count])
            result[start + 3] = kind << 1
            return result
        }

        pictures += 1
    }

    Swag.require(false, "the stream has no such picture")
    return result
}

// The dimensions, the depth and the chroma format change with the sequence too. The new sets come
// with an IDR picture, with a broken link, or with a clean random access picture after an
// end-of-sequence unit, whose skipped leading pictures take no rank.
#test
{
    const NalBlaWLp = 16_u8
    const NalCraNut = 21_u8
    let openGop = expect readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-open-gop.hevc"))
    var streams: [7] Array!{u8}
    streams[0] = startingAt(openGop.toSlice(), 40, NalCraNut)
    streams[1] = expect readAllBytes(videoFixturePath("ffmpeg-hevc-main422-10.hevc"))
    streams[2] = startingAt(openGop.toSlice(), 58, NalBlaWLp)
    streams[3] = expect readAllBytes(videoFixturePath("ffmpeg-hevc-main12.hevc"))
    streams[4] = startingAt(openGop.toSlice(), 52, NalCraNut)
    streams[5] = expect readAllBytes(videoFixturePath("ffmpeg-hevc-main444-8.hevc"))
    streams[6] = expect readAllBytes(videoFixturePath("ffmpeg-hevc-annexb-radl.hevc"))

    var bytes:   Array!{u8}
    var alone:   [7] Reader
    var origins: [8] u64
    for ref stream, index in streams
    {
        if index
        {
            let marker = [0_u8, 0, 1, 0x48, 1]
            bytes.add(marker)
        }

        bytes.add(stream.toSlice())
        alone[index] = expect Reader.openMemory("alone.hevc", stream.toSlice())

        // The last two pictures before such an access point still wait for their turn, and are never shown,
        // clause C.5.2.2.
        origins[index + 1] = origins[index] + alone[index].frameCount() - (index == 3 ? 2 : 0)
        Swag.require(alone[index].frameCount() != 0)
    }

    var reader = expect Reader.openMemory("joined.hevc", bytes.toSlice())
    let count  = origins[7]
    Swag.require(reader.frameCount() == count)
    for index in count
    {
        requireJoinedPicture(ref reader, alone, origins, index)
    }

    // The step crosses a change with almost every seek, forward and backward.
    for step in count
    {
        requireJoinedPicture(ref reader, alone, origins, (step * 37 + count - 1) % count)
    }

    // A reader that starts there has seen none of the sets before.
    for stream in alone.count
    {
        for rank in [origins[stream], origins[stream + 1] - 1]
        {
            var fresh = expect Reader.openMemory("joined.hevc", bytes.toSlice())
            requireJoinedPicture(ref fresh, alone, origins, rank)
        }
    }

    // Without the end-of-sequence units, the broken link and the IDR pictures still restart.
    var plain: Array!{u8}
    for index in 1_u64 to 3
    {
        plain.add(streams[index].toSlice())
    }

    reader = expect Reader.openMemory("plain.hevc", plain.toSlice())
    Swag.require(reader.frameCount() == origins[4] - origins[1] + 2)
    for step in reader.frameCount()
    {
        let rank   = (step * 37 + 5) % reader.frameCount() + origins[1]
        var stream = 1_u64
        while stream < 3 and rank >= origins[stream + 1]
        {
            stream += 1
        }

        requireSamePicture(ref reader, ref alone[stream], origins[stream] - origins[1], rank - origins[stream])
    }
}

// Requires the picture `rank` of `reader` to be the one of the stream that holds that rank.
func requireJoinedPicture(reader: *Reader, alone: [..] Reader, origins: [..] const u64, rank: u64)
{
    var stream = 0_u64
    while rank >= origins[stream + 1]
    {
        stream += 1
    }

    requireSamePicture(reader, ref alone[stream], origins[stream], rank - origins[stream])
}

// A picture parameter set may change between any two pictures, not only at a random access point.
#test
{
    let bytes  = expect readAllBytes(videoFixturePath("hevc-pps-a-qualcomm-7.bit"))
    var reader = expect Reader.openMemory("pps.hevc", bytes.toSlice())
    var other  = expect Reader.openMemory("pps.hevc", bytes.toSlice())
    Swag.require(reader.frameCount() == 81)

    // The first reader decodes in display order, the other seeks backward over every change.
    var pictures: Array!{PlanarFrame}
    pictures.resize(81)
    for index in 81_u64
    {
        expect reader.decodeFramePlanesInto(ref pictures[index], index)
    }

    var picture: PlanarFrame
    for index in [80_u64, 40, 41, 13, 0]
    {
        expect other.decodeFramePlanesInto(ref picture, index)
        Swag.require(picture.luma.toSlice() == pictures[index].luma.toSlice())
        Swag.require(picture.chromaB.toSlice() == pictures[index].chromaB.toSlice())
    }
}

// An IDR picture with `no_output_of_prior_pics_flag` leaves the pictures still waiting unshown.
#test
{
    let bytes  = expect readAllBytes(videoFixturePath("hevc-nooutprior-a-qualcomm-1.bit"))
    var reader = expect Reader.openMemory("prior.hevc", bytes.toSlice())
    Swag.require(reader.frameCount() == 40)
}

// End-of-sequence units restart the picture order at clean random access pictures, whose
// leading pictures predict across the cut and are skipped. FFmpeg's digests are the reference.
#test
{
    let bytes   = expect readAllBytes(videoFixturePath("hevc-rap-b-bossen-1.bit"))
    let digests = expect readAllBytes(videoFixturePath("hevc-rap-b-bossen-1.sha256"))
    var reader  = expect Reader.openMemory("cuts.hevc", bytes.toSlice())
    Swag.require(reader.frameCount() == 80 and digests.count == 80 * 32)

    var picture: PlanarFrame
    for step in 80_u64
    {
        // Every other picture is reached backward, across the cuts.
        let index = step & 1 ? 80 - step : step
        expect reader.decodeFramePlanesInto(ref picture, index)
        var hash: Hash.Sha256
        hash.reset()
        hash.update(picture.luma.toSlice())
        hash.update(picture.chromaB.toSlice())
        hash.update(picture.chromaR.toSlice())
        let words = hash.finalize()
        for byte in 32_u64
        {
            Swag.require(digests[index * 32 + byte] == cast(u8, (words[byte / 4] >> cast(u32, 24 - (byte & 3) * 8)) & 0xFF))
        }
    }
}
