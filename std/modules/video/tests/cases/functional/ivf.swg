#global private

using Core, Core.Errors

struct IvfCase
{
    name:   string
    width:  s32
    height: s32
    count:  u64
    digest: string     // MD5 of every displayed picture, planes in the order Y, Cb and Cr.
}

const Cases = [
    IvfCase{"av1-aom-motion-field.ivf", 352, 288, 4, "A61843F9D9D5ED0BD8100044B34D6169"},
    IvfCase{"ffmpeg-vp8-sign-bias.ivf", 854, 480, 9, "D6ADDB622433D3BA6D399448110C6E41"},
    IvfCase{"ffmpeg-vp9-hidden.ivf", 96, 64, 14, "7051E81173764E972F4905AE58DDFDE6"},
    IvfCase{"ffmpeg-vp9-intra-only-start.ivf", 64, 48, 4, "411B62AA87E76122FE4BE832EAEC3D78"},
    IvfCase{"vp80-00-comprehensive-001.ivf", 176, 144, 29, "FAD126074E1BD5363D43B9D1CADDDB71"},
    IvfCase{"vp80-00-comprehensive-002.ivf", 176, 144, 49, "182F03DD264EBAC04E24C7C9499D7CDB"},
    IvfCase{"vp80-00-comprehensive-003.ivf", 176, 144, 49, "E5FE668B033900022C3EB0BA76A44BD1"},
    IvfCase{"vp80-00-comprehensive-004.ivf", 176, 144, 29, "95097CE9808C1D47E03F99C48AD111EC"},
    IvfCase{"vp80-00-comprehensive-005.ivf", 176, 144, 49, "0F469E4FD1DEA533E5580688B2D242FF"},
    IvfCase{"vp80-00-comprehensive-006.ivf", 175, 143, 48, "2D5FA3EC2F88404AE7B305C1074036F4"},
    IvfCase{"vp80-00-comprehensive-007.ivf", 176, 144, 29, "92526913D89B6A9B00F2D602DEF08BCE"},
    IvfCase{"vp80-00-comprehensive-008.ivf", 1432, 888, 2, "BD4D46A9D14FE5A7FC9CFC8DEAC2D34C"},
    IvfCase{"vp80-00-comprehensive-009.ivf", 176, 144, 49, "19201A2D535BD82F41C1A5658DEF5379"},
    IvfCase{"vp80-00-comprehensive-010.ivf", 320, 240, 57, "61D05919A9883D9F215EB3F2DB63EB13"},
    IvfCase{"vp80-00-comprehensive-011.ivf", 176, 144, 29, "1A0AFE5E70512A03323A8F1176BCF022"},
    IvfCase{"vp80-00-comprehensive-012.ivf", 176, 144, 29, "4EA997C80DC2087E6DEEC81F1ECF6668"},
    IvfCase{"vp80-00-comprehensive-013.ivf", 176, 144, 29, "93169305D3054327BE3CC074F0773A75"},
    IvfCase{"vp80-00-comprehensive-014.ivf", 175, 143, 49, "7280A64C51DFA557C1B9552DC1E1FBED"},
    IvfCase{"vp80-00-comprehensive-015.ivf", 320, 240, 260, "23B9CC582E344726E76CDA092B416BCF"},
    IvfCase{"vp80-00-comprehensive-016.ivf", 176, 144, 29, "55E889D22F99718CF6936D55F8ADE12B"},
    IvfCase{"vp80-00-comprehensive-017.ivf", 176, 144, 29, "95A68FFB228D1D8C6EE54F16A10FB9EB"}]

func hashPlane(digest: *Hash.Md5, plane: [..] const u8, stride, width, height: u32)
{
    for row in cast(u64, height)
    {
        digest.update(plane[row * stride until row * stride + width])
    }
}

func hashPicture(digest: *Hash.Md5, picture: *const PlanarFrame)
{
    let width  = cast(u32, picture.width)
    let height = cast(u32, picture.height)
    hashPlane(digest, picture.luma.toSlice(), picture.strideLuma, width, height)
    hashPlane(digest, picture.chromaB.toSlice(), picture.strideChroma, (width + 1) / 2, (height + 1) / 2)
    hashPlane(digest, picture.chromaR.toSlice(), picture.strideChroma, (width + 1) / 2, (height + 1) / 2)
}

// The WebM Project's VP8 test vectors and three streams with pictures that are never shown decode
// to the pictures the reference decoder writes.
#test
{
    for entry in Cases
    {
        var reader = expect Reader.open(videoFixturePath(entry.name))
        Swag.require(reader.width() == entry.width and reader.height() == entry.height)
        Swag.require(reader.frameCount() == entry.count)

        var digest: Hash.Md5
        digest.reset()
        var picture: PlanarFrame
        for index in entry.count
        {
            expect reader.decodeFramePlanesInto(ref picture, index)
            hashPicture(ref digest, ref picture)
        }

        Swag.require(Hash.Md5.toString(digest.finalize()) == entry.digest)
    }
}

// A picture reached by a seek, across the references that are stored but not shown, is the one
// that playing the stream shows.
#test
{
    for name in ["av1-aom-motion-field.ivf", "ffmpeg-vp8-sign-bias.ivf", "ffmpeg-vp9-hidden.ivf"]
    {
        var reader = expect Reader.open(videoFixturePath(name))
        var pictures: Array!{PlanarFrame}
        pictures.resize(reader.frameCount())
        for index in reader.frameCount()
        {
            expect reader.decodeFramePlanesInto(ref pictures[index], index)
        }

        for index in reader.frameCount()
        {
            let rank  = reader.frameCount() - 1 - index
            var fresh = expect Reader.open(videoFixturePath(name))
            var picture: PlanarFrame
            expect fresh.decodeFramePlanesInto(ref picture, rank)
            Swag.require(picture.luma.toSlice() == pictures[rank].luma.toSlice())
            expect reader.decodeFramePlanesInto(ref picture, rank)
            Swag.require(picture.luma.toSlice() == pictures[rank].luma.toSlice())
        }
    }
}

// A recorded call changes its size at a key picture. Each picture keeps the size it was coded at, also
// when a seek goes from one size to the other.
#test
{
    const Digests = ["BCABB088DD5C40CFB40F06358ECD4CAD", "07DE5555D25E3C855FAC226BBECD6211", "A128C704A4FDCB558F63714D5FC3A57A", "7A540ED8DF8CCDB3A9D5F74F11BE65C8", "F3D92B208CD99E6C58FB78CFC13DFFBD", "3CA23FEE43F4E36507BCE0332BEF4577", "BCABB088DD5C40CFB40F06358ECD4CAD"]
    var reader = expect Reader.open(videoFixturePath("ffmpeg-vp8-resized.ivf"))
    Swag.require(reader.width() == 64 and reader.height() == 48 and reader.frameCount() == Digests.count)
    var picture: PlanarFrame
    for index in [0_u64, 1, 2, 3, 4, 5, 6, 4, 1, 5, 0]
    {
        expect reader.decodeFramePlanesInto(ref picture, index)
        let isLarge = index >= 3 and index < 6
        Swag.require(picture.width == (isLarge ? 98 : 64) and picture.height == (isLarge ? 82 : 48))

        var digest: Hash.Md5
        digest.reset()
        hashPicture(ref digest, ref picture)
        Swag.require(Hash.Md5.toString(digest.finalize()) == Digests[index])
    }
}

// A packet that shows no picture takes no place among the displayed ones.
#test
{
    const HeaderSize = 32_u64
    let bytes = expect File.readAllBytes(videoFixturePath("av1-aom-motion-field.ivf"))
    let first = HeaderSize + 12 + cast(u64, cast([*] const u32, bytes.storage() + HeaderSize)[0])

    // The frame header, with the time of the next picture, then a lone temporal delimiter.
    var hidden: Array!{u8}
    hidden.add(bytes.toSlice()[until first])
    hidden.add([2, 0, 0, 0])
    hidden.add(bytes.toSlice()[first + 4 until first + 12])
    hidden.add([0x12, 0])
    hidden.add(bytes.toSlice()[first until bytes.count])

    var whole  = expect Reader.openMemory("whole.ivf", bytes.toSlice())
    var reader = expect Reader.openMemory("hidden.ivf", hidden.toSlice())
    Swag.require(reader.frameCount() == whole.frameCount())
    var picture, expected: PlanarFrame
    for index in whole.frameCount()
    {
        expect whole.decodeFramePlanesInto(ref expected, index)
        expect reader.decodeFramePlanesInto(ref picture, index)
        Swag.require(picture.luma.toSlice() == expected.luma.toSlice())
    }
}

// A recording that stops inside a frame keeps the complete ones, and a header that says nothing
// useful is refused.
#test
{
    let bytes = expect File.readAllBytes(videoFixturePath("vp80-00-comprehensive-017.ivf"))
    let cut   = expect Reader.openMemory("cut.ivf", bytes.toSlice()[until bytes.count - 1])
    let whole = expect Reader.openMemory("whole.ivf", bytes.toSlice())
    Swag.require(cut.frameCount() == whole.frameCount() - 1)
    Swag.require(whole.streamFormat().extensions == ".ivf")

    var damaged: Array!{u8}
    damaged.add(bytes.toSlice())
    damaged[8] = 'X'
    var rejected: Swag.Error
    discard catch Reader.openMemory("codec.ivf", damaged.toSlice()) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)

    damaged[8]  = bytes[8]
    damaged[12] = 0
    damaged[13] = 0
    discard catch Reader.openMemory("width.ivf", damaged.toSlice()) into rejected
    Swag.require(rejected.value() is InvalidFormatError)

    discard catch Reader.openMemory("header.ivf", bytes.toSlice()[until 32]) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

// A timestamp so large that the times of a stream could not be subtracted is refused.
#test
{
    const FirstTime = 32_u64 + 4
    var bytes = expect File.readAllBytes(videoFixturePath("av1-aom-motion-field.ivf"))
    for time in [Swag.S64.Min, Swag.S64.Max]
    {
        Math.writeLittleEndian(bytes.toSlice(), FirstTime, time)
        requireError(try Reader.openMemory("time.ivf", bytes.toSlice()), InvalidFormatError)
    }

    // A stream can start before the origin of its clock.
    Math.writeLittleEndian(bytes.toSlice(), FirstTime, -1000_s64)
    let reader = expect Reader.openMemory("time.ivf", bytes.toSlice())
    Swag.require(reader.frameTimestamp(0) == 0)
}
