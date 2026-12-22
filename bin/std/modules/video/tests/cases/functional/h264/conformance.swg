#global private

using Core

// Decodes a whole elementary stream and compares every sample of its pictures, in display order,
// with one digest of the planar output FFmpeg writes for the same stream.
func checkStreamDigest(name: string, pictures: u64, digest: string)
{
    var reader = expect Reader.open(videoFixturePath(name))
    Swag.require(reader.frameCount() == pictures)

    var hash: Hash.Sha256
    hash.reset()
    var picture: PlanarFrame
    for index in pictures
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        hash.update(picture.luma.toSlice())
        hash.update(picture.chromaB.toSlice())
        hash.update(picture.chromaR.toSlice())
    }

    const Digits = "0123456789abcdef"
    var text: String
    for word in hash.finalize()
    {
        for nibble in 8_u32
        {
            text.append(Digits[cast(u64, (word >> (28 - nibble * 4)) & 15)])
        }
    }

    Swag.require(text == digest)
}

// B_8x8 macroblocks that mix direct quadrants with smaller partitions: a direct quadrant stays
// hidden from the partitions decoded before it.
#test
{
    checkStreamDigest("jvt-sl1-sva-b.h264", 33, "ba7d65df54789ae453eeb4e5f9d9e11b115220893394c62d65aea139604c796e")
}

// Scaling lists that fall back to the default matrices.
#test
{
    checkStreamDigest("jvt-hcafr1-hhi.h264", 10, "0df5e4159c0eb2cf35887bed1a360b07f5eac989ec55d2f39055a62f9f7ed853")
}

// A picture set whose absent lists fall back to the default matrices, as the sequence set has none.
#test
{
    checkStreamDigest("ffmpeg-h264-default-scaling.h264", 4, "c384d2acd016aff5761024def55b6484b350a2576a2f49693f5995ec64290640")
}
