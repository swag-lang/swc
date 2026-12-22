#global private

using Core, Core.Errors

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

// Field pictures: pairs among whole frames with CABAC, then pairs alone with CAVLC.
#test
{
    checkStreamDigest("jvt-hcaff1-hhi.h264", 10, "42c3043b9c15d0241d6280cbcb6c88817b65929b7b0f219517b1ac13ff7ef65f")
    checkStreamDigest("jvt-hpcvfl-brcm-a-start.h264", 3, "425802f3fa64a09b4e316b5ab0d26bedb9dd035ed219b15493fd8aa82b673f9f")
}

// Frames that choose field or frame coding for each macroblock pair, alone and among field pairs.
#test
{
    checkStreamDigest("jvt-hcamff1-hhi.h264", 10, "9b7ccb3954946bd35be6a6be56e0eb724aac760039054248f13fa1a6748166ea")
    checkStreamDigest("jvt-capama3-sand-f-start.h264", 3, "09b336afdf68acc2b11ea0b602f3b1c3afc420a9bf6a5190897f14adbcc06fbc")
}

// Adaptive frames with several slices, temporal direct prediction, and a B pyramid in CAVLC.
#test
{
    checkStreamDigest("ffmpeg-h264-mbaff-cavlc.h264", 8, "5cb3222eb5ce81755013d15bbaa551fdf0a4d6a9d85442f78bca4629ad7e9ae3")
}

// Adaptive frames in the other chroma formats.
#test
{
    checkStreamDigest("ffmpeg-h264-mbaff-cabac-422.h264", 8, "807af2eb5059154ea0fcb36825c0e60ee95c16f2f18cd55a1bf99c3a4b44b2f4")
    checkStreamDigest("ffmpeg-h264-mbaff-cabac-444.h264", 6, "c912bc35dbd632a9b9df4e16feacde005134f9b242c5ce66e54267f890fb8ef9")
}

// Raw macroblocks between CABAC ones, which restart the arithmetic decoder.
#test
{
    checkStreamDigest("ffmpeg-h264-mbaff-cabac-pcm.h264", 3, "6a7ca8e38115a830260c5f385a4a8d3abc5d7d1a682ae5f0574bf64ab337bff8")
}

// A frame whose second field is missing is refused instead of being shown with half its lines.
#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("jvt-hpcvfl-brcm-a-start.h264"))
    var source = ByteSource.openMemory(bytes.toSlice())
    var scanner: AnnexBScanner
    expect scanner.open(ref source)

    var last: AnnexBNal
    while expect scanner.next(ref source, ref last) {}

    var reader = expect Reader.openMemory("lone-field.h264", bytes.toSlice()[until last.start])
    Swag.require(reader.frameCount() == 3)
    var picture:  PlanarFrame
    var rejected: Swag.Error

    // The last frame in coding order is a B picture displayed before the final P picture.
    discard catch reader.decodeFramePlanesInto(ref picture, 1) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
}

// The same pictures from a transport stream, where each field is an access unit with its own
// delimiter and time.
#test
{
    checkStreamDigest("jvt-ts-hcaff1-hhi.ts", 10, "42c3043b9c15d0241d6280cbcb6c88817b65929b7b0f219517b1ac13ff7ef65f")
    checkStreamDigest("jvt-ts-capama3-sand-f-start.ts", 3, "09b336afdf68acc2b11ea0b602f3b1c3afc420a9bf6a5190897f14adbcc06fbc")
}

// A capture that ends between two fields leaves the unfinished frame out. The second field of the
// second frame is the fourth packet that starts a picture.
#test
{
    const PacketSize = 188_u64
    let bytes  = expect File.readAllBytes(videoFixturePath("jvt-ts-hcaff1-hhi.ts"))
    var end    = 0_u64
    var starts = 0_u32
    for
    {
        if bytes[end + 1] == 0x41 and bytes[end + 2] == 1
        {
            starts += 1
            if starts == 4
            {
                break
            }
        }

        end += PacketSize
    }

    var reader = expect Reader.openMemory("cut.ts", bytes.toSlice()[until end])
    Swag.require(reader.frameCount() == 1)
    var picture: PlanarFrame
    expect reader.decodeFramePlanesInto(ref picture, 0)
}
