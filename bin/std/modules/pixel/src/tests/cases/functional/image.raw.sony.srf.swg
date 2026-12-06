#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

#test
{
    // One complete recurrence cycle and a scalar tail from a DSC-F828 sensor strip.
    const Encrypted: [129] u32 = [
        0x9C69372E, 0xA6FC4A45, 0x4E06AA2A, 0x813407AC, 0x48E7D127, 0xA7A865AF, 0xADDC2E61, 0xA8203331,
        0xC5646BB8, 0x93091C17, 0x62614E81, 0x0F413470, 0x38182E58, 0x448DCEE1, 0x22FF1791, 0xC2904D36,
        0x13FBA380, 0xDC1DE4CA, 0x5210F551, 0x653DBBC9, 0x06FF93D1, 0xB15F5656, 0xBACB680D, 0xB8D04A32,
        0x037F1C96, 0x5A08B2FB, 0xAE7F9939, 0xE7A49AA0, 0x6D161753, 0x174DD485, 0xC9C473E5, 0x91C4C07E,
        0xCFB0215E, 0x86057EC6, 0x4FFD0946, 0x8994EE45, 0xE38D9305, 0x89357337, 0xD7F7FEB7, 0x4D546BD2,
        0x9BE09F50, 0x81D557FD, 0x533924FA, 0xE716F46C, 0x4BA56366, 0x8993A415, 0x3C2E6E0A, 0x7F1DEAC3,
        0xD80286EA, 0xA20BFF9D, 0x384FA7F3, 0x033BCA8C, 0xA88C5202, 0x86743610, 0xC9926FD1, 0x8D895F09,
        0xF4280097, 0x92EF6205, 0x096037BD, 0xE2D9A226, 0xFD84FD64, 0xD47B4C79, 0xF9DE6F82, 0xE3563B8F,
        0xFDA717FF, 0x3B4938D8, 0x3BE060C9, 0x3428DD92, 0xBD9AF05F, 0x86D090A9, 0xCDE0F719, 0x5DE36541,
        0x73E31EB1, 0x5F7197EE, 0x5A166C6B, 0x1B362362, 0x42FEC888, 0xA49D752A, 0xDFC0EAFB, 0xF542FFA3,
        0xD16F05D3, 0x80AA2120, 0xF24DD46A, 0x86C66432, 0x8F529841, 0x15CBDE19, 0x4A2FCD6A, 0x320BB96B,
        0xF2EEAD62, 0x269203D2, 0x3A90EB2C, 0x31230B49, 0xD5E89AA0, 0x0B71FB00, 0x6AE5772C, 0x6FB52EA1,
        0xE60C8725, 0x5E9B2D79, 0xBAC37F29, 0xE74E088C, 0xB5888E22, 0x1BBE7FD7, 0x2F80B822, 0x4DF50E83,
        0x5E07B333, 0xE2827893, 0xE31B951E, 0x19F9A812, 0x2E28B16F, 0x6AE56C3B, 0x517586DE, 0x3D2AE96A,
        0x29AA875F, 0x778BD992, 0x83AE0936, 0xC05659CC, 0x4B1C00EE, 0xCEAC9C8C, 0x2A77568D, 0x8FE74CB5,
        0x79C3D2F3, 0xF4857449, 0x727C75C3, 0x6CD288CD, 0x616B6858, 0xCCBF543A, 0xB438030A, 0xE2CF64D3,
        0x71B7119B]
    const Seed = 0x6ACE748A_u32
    var bytes: Array!{u8}
    var writer = ByteStream.openWrite(ref bytes)
    for value in Encrypted
    {
        writer.writeLittleEndian(value)
    }

    var samples: [258] u16
    expect Raw.unpackSonySrfWords(bytes.toSlice(), Seed, samples.buffer)
    Swag.require(samples[0] == 537 and samples[257] == 5788)

    var words: Array!{u8}
    var expected = ByteStream.openWrite(ref words)
    for value in samples
    {
        expected.writeLittleEndian(value)
    }

    Swag.require(Hash.Crc32.compute(words.toSlice()) == 0xE62F336C_u32)

    var error: Swag.Error
    discard catch Raw.readSonySrfKey(bytes.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)
    bytes[0] ^= 0x80
    discard catch Raw.unpackSonySrfWords(bytes.toSlice(), Seed, samples.buffer) into error
    Swag.require(error.value() is InvalidFormatError)
}
