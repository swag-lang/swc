#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func putIccWord(buffer: [*] u8, offset: u64, value: u32)
{
    deref cast(*u32, buffer + offset) = Math.nativeToBigEndian(value)
}

#test
{
    // Matrix/colorant and simple gamma tags of an Adobe RGB display profile.
    const Colorants:  [3][3] u32 = [[39961, 20390, 1276], [13451, 41003, 3989], [9778, 4143, 48800]]
    const MatrixTags: [3] u32    = [0x7258595A, 0x6758595A, 0x6258595A]
    const GammaTags:  [3] u32    = [0x72545243, 0x67545243, 0x62545243]
    var bytes: [280] u8
    putIccWord(bytes.buffer, 0, bytes.count)
    bytes[8] = 2
    putIccWord(bytes.buffer, 16, 0x52474220)     // RGB
    putIccWord(bytes.buffer, 20, 0x58595A20)     // XYZ
    putIccWord(bytes.buffer, 36, 0x61637370)     // acsp
    putIccWord(bytes.buffer, 128, 6)
    for component in 3_u32
    {
        let entry   = 132 + component * 12
        let payload = 204 + component * 20
        putIccWord(bytes.buffer, entry, MatrixTags[component])
        putIccWord(bytes.buffer, entry + 4, payload)
        putIccWord(bytes.buffer, entry + 8, 20)
        putIccWord(bytes.buffer, payload, 0x58595A20)
        for k in 3_u32
        {
            putIccWord(bytes.buffer, payload + 8 + k * 4, Colorants[component][k])
        }

        putIccWord(bytes.buffer, entry + 36, GammaTags[component])
        putIccWord(bytes.buffer, entry + 40, 264)
        putIccWord(bytes.buffer, entry + 44, 14)
    }

    putIccWord(bytes.buffer, 264, 0x63757276)     // curv
    putIccWord(bytes.buffer, 272, 1)
    bytes[276] = 2
    bytes[277] = 51
    let source = expect Raw.readTiffPreviewProfile(bytes[until bytes.count])
    Swag.require(source.enabled)
    const Input:     [18] u8 = [0, 0, 0, 255, 255, 255, 194, 143, 133, 36, 82, 211, 0, 255, 0, 128, 128, 128]
    const Reference: [18] u8 = [0, 0, 0, 255, 255, 255, 211, 144, 134, 0, 81, 216, 0, 255, 0, 129, 129, 129]
    var image = Image.create(6, 1, .RGB8)
    Memory.copy(image.pixels.storage(), Input.buffer, Input.count)
    Raw.convertTiffPreviewToSrgb(ref image, ref source)
    for index in Input.count
    {
        Swag.require(Math.abs(cast(s32, image.pixels[index]) - Reference[index]) <= 1)
    }

    putIccWord(bytes.buffer, 136, bytes.count - 2)
    var error: Swag.Error
    discard catch Raw.readTiffPreviewProfile(bytes[until bytes.count]) into error
    Swag.require(error.value() is InvalidFormatError)
}
