#global if #command == Swag.CompilerCommand.Test

using Core, Core.Errors, Pixel, Pdf

// PDF.js bitmap-halftone-10bpp-mmr packs 625 patterns and ten consecutive MMR index planes.
#test
{
    const Encoded    = "AAAAADAAAQAAABMAAAGPAAABkAAAAAAAAAAAAQAAAAAAARABAQAAAWcBEBAAAAJwIC2oZybJQbRkUjOyQNB34ZhkDDYdiQax2QGUVywNowBg7DDLK6QC5FAyjvUMstxAKDsQBgmyWCgmy2Cgmy0CgmyoBgmwIGWZcDBXrBpMtQYMlUGUmzgr0G2EGm20rYSd2n//1TBJoIKqDbCD3wuEruFbbT/rWFDCCChYYdNW2gm2gnbYTv3+kqYSDCCChUw2mu0roK3a22nvXrCiZBQKULDJsZhpauGEm9PYYTbe7+kqYSCChUGG07bDCC2grbDC9r9esJAgTC2H1xV6exbba/pKsJE2sDiFttNW07Stvwwr/0FhQgmFst1Mg+thbhO7bYYX9BL1CChYYQbfthN4V32L+qpaSCZBQAoksINvVwt1u2/+kuFQTBbTfTbCb1d9/rpNJUGFdMN663Cd9/6SMqD9UgyMBQXIDIHfenYRBtHdwrbe79aCDSaCUIYRDBsZU22twgt2E/u/0oQYLhJBQAAAAAIWIAEBAAACMAAAAY8AAAGQAAAAAAAAAAAAAQAAABkAAAAZAAAAAAAAAAAQAAAA///yQCE1Ax+ACACA/88GcmoGP///8AEAEPmAbgv//yJUP/ABABDOgUmoGP5BiY+RBk1Ax/Cj8jgXUAEAEJ8CCagYkNljk4YJqBio5DDk1AxzhBmoQmoGOTEDIwiagY5FrABABDUITUFEZwNBNQ8T5E1AxKUCfBgmoYiCk1AxLLifByagRGTUDEjTifCk1DZGYBuCITUT4pNQLwAQATMF51CE1I1UghBsF5QDk1zUORKpBeh8F50Ck1M1OQ4YMgvxOGCao1CyLVkMHPAvIYcmrNRyF0DIL+aAuahAAQAQNimZk1jMU8G4ZFmRmoRUyLORZkUc+KZ5NSMxQzgpmyaszFOBuDIsyRqCPMi+yLMimpmKZomozMVnhTOJqZmKDNimZk1jMU8G4ZFmRmoRUyLORZkUc+KZ5NSMxQzgpmyaszFOBuACACAuzbNukklSSSWkklpJJaSSUUkkqSSVJJKkklSSSWkklpJJaSSUUkkqSSVJJKkklSSSWkklpJJaSSUUkkqSSVJJKACACCPl8vl8vl+kkkkkktJJJJJKKSSSSSVJJJJJKkkkkkktJJJJJKKSSSSSVJJJJJKkkkkkktJJJJJKKSSSSSVJJJJJKkkkkkktJJJJJKKSSSSSVJJJJJKkkkkkktJJJJJKKSSSSSVJJJJJKkkkkkktJJJJJKKSSSSSVJJJJJKACACA"
    const Dictionary = "/Type /XObject /Subtype /Image /ColorSpace /DeviceGray /Width 399 /Height 400 /BitsPerComponent 1 /Filter /JBIG2Decode"
    const Resources  = "/XObject << /Im 5 0 R >>"
    const Content    = "q 399 0 0 400 0 0 cm /Im Do Q"
    var samples = expect Base64.decode(Encoded)
    for skewed in [false, true]
    {
        if skewed
        {
            // A lossless region with a negative origin and a nonzero vertical grid vector.
            const Grid = [0xFF_u8, 0xFF, 0xFE, 0x80, 0xFF, 0xFF, 0xFD, 0x80, 0x10, 0x00, 0x01, 0x80]
            samples[404] = 23
            for byte, index in Grid
            {
                samples[438 + index] = byte
            }
        }

        var extra: Array!{u8}
        addStreamObject(ref extra, 5, Dictionary, samples.toSlice())
        let bytes    = singlePagePdf(Resources, cast([..] const u8, Content), extra.toSlice(), "[0 0 399 400]")
        let document = expect Document.decode(bytes.toSlice())
        let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
        Swag.require(image.width == 399 and image.height == 400 and image.pixelFormat == .Gray8)
        let expected = skewed ? 0xDD20_2C05 : 0x5B71_4D6C
        Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == expected)
    }

    var outcome: Swag.Error
    samples[samples.count - 1] = 0
    discard catch decodeJbig2Bitmap(samples.toSlice(), 399, 400) into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    samples[samples.count - 1] = 0x80
    samples[406] = 0
    discard catch decodeJbig2Bitmap(samples.toSlice(), 399, 400) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
}
