#global public

using Core, Core.Math

// Owns a 3D color lookup table for display-referred sRGB.
//
// The cube indexes red first, then green and blue. A default value is empty and clears a
// lookup table when passed to [[Prism.Renderer.setColorLut]] or [[Prism.View.setColorLut]].
struct ColorLut
{
    public readonly size: u32     // Samples along each axis, or zero for an empty table.

    texels: Array!{[4] u16}
}

impl ColorLut
{
    // Reads a `.cube` file in the unit sRGB input domain.
    // Fails on an unreadable file or invalid table, as [[Prism.ColorLut.parse]] does.
    func load(path: string)->ColorLut fail
    {
        let text = try File.readAllText(path)
        return try parse(text.toString())
    }

    // Reads a 3D `.cube` table with 2 to 65 samples per axis and input domain [0, 1].
    // Fails on invalid dimensions, samples or headers, including a 1D shaper or a different domain.
    func parse(text: string)->ColorLut fail
    {
        func word(text: *string)->string
        {
            let rest = Tokenize.eatSpaces(deref text)
            let end  = Math.min(Utf8.indexOfAny(rest, [cast(u8, ' '), '\t']), rest.count)
            deref text = rest[end to]
            return rest[0 until end]
        }

        func triple(x: string, rest: *string)->Vector3 fail
        {
            return {try StrConv.toF32(x), try StrConv.toF32(word(rest)), try StrConv.toF32(word(rest))}
        }

        var result: ColorLut
        var count:  u32
        for line in Tokenize.splitLines(text)
        {
            var rest  = line[0 until Math.min(Utf8.indexOf(line, "#"), line.count)]
            let first = word(ref rest)
            switch first
            {
            case "", "TITLE":
                continue

            case "LUT_3D_SIZE":
                let size = try StrConv.toU32(word(ref rest))
                if result.size != 0 or size < 2 or size > 65
                {
                    fail Errors.InvalidFormatError{"a color LUT needs one cube size between 2 and 65"}
                }

                result.size = size
                count       = size * size * size

            case "DOMAIN_MIN", "DOMAIN_MAX":
                let domain   = try triple(word(ref rest), ref rest)
                let expected = first == "DOMAIN_MIN" ? Vector3{} : Vector3{1, 1, 1}
                if domain != expected
                {
                    fail Errors.InvalidFormatError{"a color LUT needs an input domain from 0 to 1"}
                }

            case "LUT_3D_INPUT_RANGE":
                let firstValue = try StrConv.toF32(word(ref rest))
                let lastValue  = try StrConv.toF32(word(ref rest))
                if firstValue != 0 or lastValue != 1
                {
                    fail Errors.InvalidFormatError{"a color LUT needs an input domain from 0 to 1"}
                }

            default:
                if result.texels.count >= count
                {
                    fail Errors.InvalidFormatError{"color LUT samples exceed the declared cube size"}
                }

                let rgb = try triple(first, ref rest)
                if not Math.isFinite(rgb.x) or
                   not Math.isFinite(rgb.y) or
                   not Math.isFinite(rgb.z) or
                   Math.max(Math.abs(rgb.x), Math.max(Math.abs(rgb.y), Math.abs(rgb.z))) > 65504
                {
                    fail Errors.InvalidFormatError{"a color LUT sample must fit a finite half float"}
                }

                result.texels.add([CpuTexel.floatToHalf(rgb.x), CpuTexel.floatToHalf(rgb.y),
                                   CpuTexel.floatToHalf(rgb.z), CpuTexel.floatToHalf(1)])
            }

            if word(ref rest).count != 0
            {
                fail Errors.InvalidFormatError{"a color LUT row has unexpected columns"}
            }
        }

        if count == 0 or result.texels.count != count
        {
            fail Errors.InvalidFormatError{"color LUT samples do not fill the declared cube"}
        }

        return result
    }
}

impl Renderer
{
    // Uploads `lut` for subsequent frames. An empty table clears the current look.
    // The device owns the uploaded copy. A failed upload keeps the previous table. Grading strength
    // is set by [[Prism.RenderSettings.colorLutIntensity]], and each view uses its own strength.
    mtd setColorLut(lut: *const ColorLut) fail
    {
        .finishFrames()

        var texture: TextureHandle
        var entry:   Descriptor
        if lut.size != 0
        {
            if not .device.features().volumeTextures
            {
                fail Errors.BadParameterError{"the render device cannot sample a 3D color LUT"}
            }

            let side   = lut.size
            let values = lut.texels.toSlice()
            let bytes  = Swag.makeSlice(cast([*] const u8, values.buffer), values.count * #sizeof([4] u16))
            texture = try .device.createTexture({width: side, height: side, depth: side, format: .Rgba16Float,
                                                 dimension: .Texture3D, mipmaps: false},
                                                bytes)
            defer #fail .device.destroyTexture(texture)
            entry = try .device.createTextureDescriptor(texture)
        }

        .device.destroyDescriptor(.colorLutEntry)
        .device.destroyTexture(.colorLutTexture)
        .colorLutEntry   = entry
        .colorLutTexture = texture
        .colorLutSize    = lut.size
    }
}
