#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func writeIccWord(buffer: [*] u8, offset: u64, value: u32)
{
    deref cast(*u32, buffer + offset) = Math.nativeToBigEndian(value)
}

func rgbMatrixProfile()->[280] u8
{
    const Colorants:  [3][3] u32 = [[39961, 20390, 1276], [13451, 41003, 3989], [9778, 4143, 48800]]
    const MatrixTags: [3] u32    = [0x7258595A, 0x6758595A, 0x6258595A]
    const GammaTags:  [3] u32    = [0x72545243, 0x67545243, 0x62545243]
    var bytes: [280] u8
    writeIccWord(bytes.buffer, 0, bytes.count)
    bytes[8] = 2
    writeIccWord(bytes.buffer, 16, 0x52474220)     // RGB
    writeIccWord(bytes.buffer, 20, 0x58595A20)     // XYZ
    writeIccWord(bytes.buffer, 36, 0x61637370)     // acsp
    writeIccWord(bytes.buffer, 128, 6)
    for component in 3_u32
    {
        let entry   = 132 + component * 12
        let payload = 204 + component * 20
        writeIccWord(bytes.buffer, entry, MatrixTags[component])
        writeIccWord(bytes.buffer, entry + 4, payload)
        writeIccWord(bytes.buffer, entry + 8, 20)
        writeIccWord(bytes.buffer, payload, 0x58595A20)
        for channel in 3_u32
        {
            writeIccWord(bytes.buffer, payload + 8 + channel * 4, Colorants[component][channel])
        }

        writeIccWord(bytes.buffer, entry + 36, GammaTags[component])
        writeIccWord(bytes.buffer, entry + 40, 264)
        writeIccWord(bytes.buffer, entry + 44, 14)
    }

    writeIccWord(bytes.buffer, 264, 0x63757276)     // curv
    writeIccWord(bytes.buffer, 272, 1)
    bytes[276] = 2
    bytes[277] = 51
    return bytes
}

// RGB matrix and tone curves convert to sRGB while preserving unrelated metadata.
#test
{
    const Input:    [18] u8 = [0, 0, 0, 255, 255, 255, 194, 143, 133, 36, 82, 211, 0, 255, 0, 128, 128, 128]
    const Expected: [18] u8 = [0, 0, 0, 255, 255, 255, 211, 144, 134, 0, 81, 216, 0, 255, 0, 129, 129, 129]
    let profile = rgbMatrixProfile()
    var image   = Image.create(6, 1, .RGB8)
    Memory.copy(image.pixels.storage(), Input.buffer, Input.count)
    var icc: ImageMetadata
    icc.tag = "ICC"
    icc.value.add(profile)
    image.metadata.add(#move icc)
    var note: ImageMetadata
    note.tag = "Comment"
    note.value.add("kept")
    image.metadata.add(#move note)

    expect image.convertIccToSrgb()
    for index in Input.count
    {
        Swag.require(Math.abs(cast(s32, image.pixels[index]) - Expected[index]) <= 1)
    }

    Swag.require(image.metadata.count == 1 and image.metadata[0].isTag("Comment"))
    Swag.require(Slice.equals(image.metadata[0].value.toSlice(), "kept"))
}

// A profile with the wrong color space fails without mutating pixel bytes or metadata.
#test
{
    let profile = rgbMatrixProfile()
    var image   = Image.create(1, 1, .Gray8, [128_u8])
    var icc: ImageMetadata
    icc.tag = "ICC"
    icc.value.add(profile)
    image.metadata.add(#move icc)
    const Original: [1] u8 = [128]

    var failure: Swag.Error
    catch { discard try image.convertIccToSrgb() } into failure
    Swag.require(failure.value() is UnsupportedFormatError)
    Swag.require(image.pixels[0] == Original[0] and image.metadata.count == 1)
}
