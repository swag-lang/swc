#global if #command == Swag.CompilerCommand.Test

using Core, Pdf

// A lossless soft mask is saved at its declared precision, including packed odd-width rows.
#test
{
    const Width  = 53_u64
    const Height = 41_u64
    var colors: [Width * Height * 3] u8
    for y in Height
    {
        for x in Width
        {
            let at = (y * Width + x) * 3
            colors[at]     = cast(u8, 24 + x * 3)
            colors[at + 1] = cast(u8, 52 + y * 4)
            colors[at + 2] = cast(u8, 166 - y * 3)
        }
    }

    var zlib: Compress.ZLib
    let primary = #move expect zlib.compress(colors)
    for bits in [1_u64, 2, 4, 16]
    {
        let rowBytes = (Width * bits + 7) / 8
        var samples: Array!{u8}
        samples.resize(rowBytes * Height)
        for y in Height
        {
            for x in Width
            {
                let sample = (x / 7 + y / 6) & ((1_u64 << bits) - 1)
                let offset = x * bits
                let at     = y * rowBytes + offset / 8
                if bits == 16
                {
                    samples[at]     = cast(u8, sample >> 8)
                    samples[at + 1] = cast(u8, sample & 255)
                }
                else
                {
                    samples[at] |= cast(u8, sample << (8 - bits - offset % 8))
                }
            }
        }

        let alpha = #move expect zlib.compress(samples.toSlice())
        Swag.require(alpha.count < samples.count)
        var objects: Array!{u8}
        let mask = Format.toString("/Type /XObject /Subtype /Image /Width % /Height % /ColorSpace /DeviceGray /BitsPerComponent % /Filter /FlateDecode /Decode [1 0]", Width, Height, bits)
        addStreamObject(ref objects, 6, mask.toString(), alpha.toSlice())
        let properties = Format.toString("/Type /XObject /Subtype /Image /Width % /Height % /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode /SMask 6 0 R", Width, Height)
        addStreamObject(ref objects, 5, properties.toString(), primary.toSlice())
        let content  = Format.toString("q % 0 0 % 0 0 cm /Im0 Do Q", Width, Height)
        let pdf      = #move singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content.toString()), objects.toSlice())
        let source   = #move expect Document.decode(pdf.toSlice())
        let bytes    = #move expect source.encode()
        let restored = #move expect Document.decode(bytes.toSlice())
        let image    = ref restored.pages[0].items[0]
        let encoded  = image.image.encoded()
        let retained = unwrap encoded.softMask()
        Swag.require(Slice.equals(encoded.bytes.toSlice(), primary.toSlice()))
        Swag.require(Slice.equals(retained.bytes.toSlice(), alpha.toSlice()))
        Swag.require(retained.bits == bits and retained.inverted and retained.decodePresent)
        Swag.require(Slice.equals(image.imageValue()!.pixels.toSlice(), source.pages[0].items[0].imageValue()!.pixels.toSlice()))
    }
}
