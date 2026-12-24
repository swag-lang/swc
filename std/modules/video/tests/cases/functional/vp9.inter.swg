#global private

using Core, Pixel

// CRC-32 values of the Y, Cb and Cr planes FFmpeg 6.1.1 decodes from the 48 displayed pictures.
const Pictures: [48] [3] u32 = [
    [0xB5A639A9_u32, 0xDEB7DB93, 0xC3E29C93], [0x861D2B03, 0xF419A562, 0x8ADFB322],
    [0x315BD164, 0x87A0A985, 0xD57DB91A], [0xD612B06D, 0xFA43AC30, 0xF3086D9F],
    [0x77381CA3, 0x11437817, 0x440009DC], [0xC67E7972, 0x24FFB5E3, 0x7BE41B9E],
    [0x320951CC, 0x211E7475, 0x614ACA6C], [0xBC9CF0A9, 0xD3A6BE31, 0x01D416E2],
    [0xAEE5DBA8, 0x865859C5, 0x93593D52], [0x5223B2E8, 0x9A3C27C9, 0x05DB329F],
    [0x2BCA08AD, 0x5A592054, 0x20929C82], [0x43444F42, 0x8BEFE4C8, 0x1DDEC3FC],
    [0x92DCA529, 0xD171319C, 0x50C57F3A], [0x4B05C835, 0x5AB5E105, 0xF918D884],
    [0x4C1F516B, 0x0176D1A9, 0xE9442089], [0xE718DA00, 0x36107A82, 0x77C64C2B],
    [0xFAB84F2E, 0x35FBCBAE, 0x6CA7F7BE], [0x979191E8, 0xAC86CF18, 0xD6D7A84C],
    [0xCA0937F0, 0x6FF3680F, 0xF5E77D58], [0x56D1D2A1, 0x8C3E8CDA, 0x05A37A61],
    [0xC1E0640F, 0xCF6264E4, 0x05CCE05D], [0x94E6C062, 0x3582E439, 0x78531F61],
    [0x191CCE60, 0x3CEE4ED1, 0x9E166527], [0x38C73EDD, 0x158AF514, 0x3CC2A1FC],
    [0x79BCA9D0, 0xB73D06CF, 0xA2239FBC], [0x3F9D3E88, 0xF75A3144, 0xAEE4657A],
    [0xFC1DBAA8, 0x32A2F491, 0x06AE3001], [0x182981AD, 0x08A48FC7, 0xE130DB2A],
    [0x585E1B82, 0x1EFD5D39, 0x8A399240], [0xF682AF36, 0xA1027C4C, 0xC1BE35BA],
    [0x458C4187, 0x72303CAA, 0xEC2B533F], [0x0D38A9F3, 0x5D3A9C01, 0x9CF835F0],
    [0x6A93AC06, 0x3667903B, 0xD27215EE], [0x09C5088C, 0xDD02B7F8, 0x98EF47EC],
    [0x6B8FAAD8, 0xD2AA8763, 0xACEB4C65], [0xBB4D39A3, 0x84443073, 0x3DDBD272],
    [0xB1A20A08, 0x031D6B6C, 0x5B5A1E46], [0x2DBC0517, 0x18D13DA3, 0x9DA6F5A8],
    [0x53B91BB9, 0xA2AAED48, 0xCD653E5B], [0xB2A65CDE, 0x055A07AF, 0x47ECB9C6],
    [0x9FE5447F, 0xAE43A819, 0x1480AF73], [0x7AFF3ABF, 0x42E0BFE4, 0xBEDEF860],
    [0x5ECB86B5, 0xCEA0EEBB, 0x7684C549], [0x35506711, 0x3131BF6C, 0x513AD867],
    [0x45CE42D1, 0xA0D0141E, 0x000531E2], [0x9F463049, 0x5F04D6B3, 0x13BC3C2C],
    [0x1031BDEB, 0xA8EBFFC7, 0xD84610E3], [0xF7045A14, 0x6E48D8A9, 0x90422564]]

// Compares one displayed picture with FFmpeg and with the 25 Hz timeline.
func checkPicture(reader: *Reader, picture: *PlanarFrame, rank: u64)
{
    expect reader.decodeFramePlanesInto(picture, rank)
    Swag.require(picture.width == 96 and picture.height == 64)
    Swag.require(Hash.Crc32.compute(picture.luma.toSlice()) == Pictures[rank][0])
    Swag.require(Hash.Crc32.compute(picture.chromaB.toSlice()) == Pictures[rank][1])
    Swag.require(Hash.Crc32.compute(picture.chromaR.toSlice()) == Pictures[rank][2])
    Swag.require(Math.isEqualEpsilon(reader.frameTimestamp(rank), cast(f64, rank) / 25, 0.000001))
}

// Three groups of sixteen pictures each hide two alternate references, in superframes or in
// blocks of their own. Every layout shows the same pictures at the same ranks.
#test
{
    for name in ["vp9-inter.webm", "vp9-inter-hidden-blocks.webm", "vp9-inter.mp4", "vp9-inter-fragmented.mp4", "vp9-inter-dash.mp4"]
    {
        let path   = videoFixturePath(name)
        let bytes  = expect File.readAllBytes(path)
        var memory = expect Reader.openMemory(name, bytes.toSlice(), pictureOnly: true)
        Swag.require(memory.frameCount() == Pictures.count)
        var picture: PlanarFrame
        for rank in Pictures.count
        {
            checkPicture(ref memory, ref picture, rank)
        }

        // The first group's key starts the file, and the others are found from their own keys.
        Swag.require(memory.syncFrameAt(0) == 0)
        Swag.require(memory.syncFrameAt(1) == 16 and memory.syncFrameAt(17) == 32)

        // Seeks land inside a group, before and after its second hidden reference, and go back.
        var file = expect Reader.open(path, pictureOnly: true)
        for rank in [47_u64, 25, 23, 24, 1, 40, 39, 16, 15, 0, 33, 8, 8, 31]
        {
            checkPicture(ref file, ref picture, rank)
        }

        Swag.require(file.frameCount() == Pictures.count)
    }
}

// Fragment tables outside the supported layout are refused, and damaged ones never escape the file.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-inter-fragmented.mp4"))
    let header = Slice.findSubslice(source.toSlice(), "tfhd") + 4
    let time   = Slice.findSubslice(source.toSlice(), "tfdt") + 4
    let run    = Slice.findSubslice(source.toSlice(), "trun") + 4

    // Each case replaces one byte of the first fragment.
    let cases = [
        {at: header + 1, value: 4_u8,    message: "MP4 fragment track header is unsupported"},
        {at: header + 3, value: 0x32_u8, message: "MP4 fragment uses another sample description than the first one"},
        {at: header + 7, value: 9_u8,    message: "MP4 fragment refers to an unsupported track"},
        {at: time,       value: 2_u8,    message: "MP4 fragment decode-time version is unsupported"},
        {at: run,        value: 2_u8,    message: "MP4 fragment sample fields are unsupported"},
        {at: run + 6,    value: 1_u8,    message: "MP4 fragment run has incomplete samples"},
        {at: run + 7,    value: 0_u8,    message: "MP4 fragment sample count is outside the supported range"},
        {at: run + 8,    value: 0x80_u8, message: "MP4 fragment sample offset is invalid"},
        {at: run + 9,    value: 1_u8,    message: "MP4 fragment sample runs outside its media-data box"}]
    for test in cases
    {
        var bytes: Array!{u8}
        bytes.add(source.toSlice())
        bytes[test.at] = test.value
        var outcome: Swag.Error
        discard catch Reader.openMemory("damaged.mp4", bytes.toSlice(), pictureOnly: true) into outcome
        let error = outcome.value()
        let found = error is Errors.InvalidFormatError ?
                    cast(*const Errors.InvalidFormatError, unwrap error.buffer).message :
                    (error is Errors.UnsupportedFormatError ? cast(*const Errors.UnsupportedFormatError, unwrap error.buffer).message : "")
        Swag.require(found == test.message, test.message)
    }

    // Version 0 stores the decode time, zero here, in 32 bits.
    var bytes: Array!{u8}
    bytes.add(source.toSlice())
    bytes[time] = 0
    var reader = expect Reader.openMemory("short-time.mp4", bytes.toSlice(), pictureOnly: true)
    var picture: PlanarFrame
    checkPicture(ref reader, ref picture, 1)

    let movie = Slice.findSubslice(source.toSlice(), "moof")
    for at in movie until run + 80
    {
        for value in [0_u8, 0x7F, 0xFF]
        {
            let kept = bytes[at]
            bytes[at] = value
            var outcome: Swag.Error
            discard catch Reader.openMemory("damaged.mp4", bytes.toSlice(), pictureOnly: true) into outcome
            bytes[at] = kept
        }
    }
}

// Packed output continues a group after planar output, and previews still decode a single key.
#test
{
    var reader = expect Reader.open(videoFixturePath("vp9-inter.webm"), pictureOnly: true)
    var picture: PlanarFrame
    checkPicture(ref reader, ref picture, 20)
    let packed = expect reader.decodeFrame(21)
    checkPicture(ref reader, ref picture, 21)
    var expected: Image
    picture.view().convertToRgb(ref expected)
    Swag.require(Slice.equals(packed.pixels.toSlice(), expected.pixels.toSlice()))

    let preview = expect reader.decodeKeyPicture(1.30)
    let key     = expect reader.decodeFrame(32)
    Swag.require(Slice.equals(preview.pixels.toSlice(), key.pixels.toSlice()))
}
