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
