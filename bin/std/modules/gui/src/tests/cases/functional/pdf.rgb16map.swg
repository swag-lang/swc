#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// Each RGB range maps all sixteen-bit values while the key sees the source words.
#test
{
    const Side = 257
    const Low:  [3] f32 = [0.125, 0.9, 0.04]
    const High: [3] f32 = [0.875, 0.2, 1.0]

    func sample(i: u64)->[3] u16
    {
        return [cast(u16, i & 65535), cast(u16, (i * 17 + 99) & 65535), cast(u16, (i * 49 + 313) & 65535)]
    }

    var samples: Array!{u8}
    samples.resize(Side * Side * 6)
    let words = cast([*] u16, samples.storage())
    for i in Side * Side
    {
        let values = sample(i)
        for channel in 3
        {
            words[i * 3 + channel] = Math.nativeToBigEndian(values[channel])
        }
    }

    const Dictionary = "/Type /XObject /Subtype /Image /ColorSpace /DeviceRGB /Width 257 /Height 257 /BitsPerComponent 16 /Decode [0.125 0.875 0.9 0.2 0.04 1] /Mask [12000 42000 17000 50000 100 65000]"
    const Content    = "q 257 0 0 257 0 0 cm /Im Do Q"
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, Dictionary, samples.toSlice())
    let bytes    = singlePagePdf("/XObject << /Im 5 0 R >>", cast([..] const u8, Content), objects.toSlice(), "[0 0 257 257]")
    let document = expect Document.decode(bytes.toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(image.pixelFormat == .RGBA8)
    for i in Side * Side
    {
        let values = sample(i)
        var mapped: [3] u8
        for channel in 3
        {
            mapped[channel] = componentByte(Low[channel] + cast(f32, values[channel]) * (High[channel] - Low[channel]) / 65535.0)
        }

        let keyed = values[0] >= 12000 and
                    values[0] <= 42000 and
                    values[1] >= 17000 and
                    values[1] <= 50000 and
                    values[2] >= 100 and
                    values[2] <= 65000
        let actual = image.pixelColor(cast(s32, i % Side), cast(s32, i / Side))
        Swag.require(actual == Color.fromArgb(keyed ? 0_u8 : 255_u8, mapped[0], mapped[1], mapped[2]))
    }
}

// Two packed pixels and the final tail use the same clipping of signed key bounds.
#test
{
    const Count = 11
    const Keys: [5][6] s64 = [
        [0, 15731, 0, 50000, 77, 65535],
        [-40, 66000, -40, 66000, -40, 66000],
        [-400, -1, 0, 65535, 0, 65535],
        [400, 0, 0, 65535, 0, 65535],
        [66000, 67000, 0, 65535, 0, 65535]]
    var raw, words: [Count * 3] u16
    for i in raw.count
    {
        raw[i]   = cast(u16, (i * 3199 + 61) & 65535)
        words[i] = Math.nativeToBigEndian(raw[i])
    }

    for key in Keys
    {
        var alpha: [Count] u8
        colorKeyRgb16(alpha.buffer, cast([*] const u8, words.buffer), Count, key)
        for pixel in Count
        {
            var masked = true
            for channel in 3
            {
                let value = cast(s64, raw[pixel * 3 + channel])
                masked = masked and value >= key[channel * 2] and value <= key[channel * 2 + 1]
            }

            Swag.require(alpha[pixel] == (masked ? 0 : 255))
        }
    }
}
