#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

// Constructs the PEC header and a short program with no embedded monochrome preview.
func embroideryFixture(stitches, colors: [..] const u8, custom = false)->Array!{u8}
{
    var result: #returntype
    let pecOffset = custom ? 102_u64 : 8_u64
    let block     = pecOffset + 512
    result.resize(block + 16)
    let target = result.storage()
    if custom
    {
        Memory.copy(target, "#PES0060".buffer, 8)
        target[8]  = cast(u8, pecOffset)
        target[88] = 1     // One PES 6 custom thread.
        target[91] = 0x24
        target[92] = 0x8B
        target[93] = 0xCF
    }
    else
    {
        Memory.copy(target, "#PEC0001".buffer, 8)
    }

    Memory.copy(target + pecOffset, "LA:".buffer, 3)
    target[pecOffset + 48] = colors.count ? cast(u8, colors.count - 1) : 255_u8
    if colors.count
    {
        Memory.copy(target + pecOffset + 49, colors.buffer, colors.count)
    }

    target[block + 2] = cast(u8, stitches.count + 16)
    result.add(stitches)
    return result
}

#test
{
    Swag.require(Image.canLoad("design.PES") and Image.canLoad("design.pec"))
}

// A jump and a trim update the coordinates without drawing. Thread changes split the path.
#test
{
    let bytes = embroideryFixture([0x90_u8, 4, 0x90, 1, 0, 0, 125, 0,
                                   0xFE, 0xB0, 2, 0xA0, 2, 0xA0, 3, 0, 0, 0, 2, 0xFF],
                                  [5_u8, 2])
    let image = expect Image.decode("pattern.pec", bytes.toSlice())
    Swag.require(image.width == 6 and image.height == 8 and image.pixelFormat == .RGBA8)
    Swag.require(image.alphaMode == .Straight and image.byteCount == 192)
    let pixels = cast([*] const u32, image.pixels.storage())
    const Red  = Math.littleEndianToNative(0xFF1F17ED_u32)
    const Blue = Math.littleEndianToNative(0xFFA3550A_u32)
    for y in 8
    {
        for x in 6
        {
            var color: u32
            if y <= 2 and x >= 1 and x <= 4
            {
                color = Red
            }
            else if y >= 4 and y <= 6 and x >= 2 and x <= 4
            {
                color = Blue
            }

            Swag.require(pixels[(7 - y) * 6 + x] == color)
        }
    }
}

// A PES custom thread overrides the embedded Brother approximation.
#test
{
    let bytes = embroideryFixture([0_u8, 0, 0x8F, 0xFE, 1, 0xFF], [5_u8], custom: true)
    let image = expect Image.decode("custom.pes", bytes.toSlice())
    Swag.require(image.width == 5 and image.height == 4 and image.pixelFormat == .RGBA8)
    let pixels = cast([*] const u32, image.pixels.storage())
    Swag.require(pixels[3 + 2 * 5] == Math.littleEndianToNative(0xFFCF8B24_u32))
    let probe = expect Image.decode("custom.pes", bytes.toSlice(), {decodePixels: false})
    Swag.require(probe.width == image.width and probe.height == image.height and probe.pixels.isEmpty())

    var error: Swag.Error
    catch { discard try Image.decode("custom.pes", bytes.toSlice(), {maxDecodedBytes: 79}) } into error
    Swag.require(error.value() is UnsupportedFormatError)
}

// Empty programs are transparent, while incomplete commands and undeclared colors fail.
#test
{
    let blank = embroideryFixture([0xFF_u8], cast([..] const u8, ""))
    let image = expect Image.decode("blank.pec", blank.toSlice())
    Swag.require(image.width == 3 and image.height == 3 and image.byteCount == 36)
    for channel in image.pixels
    {
        Swag.require(not channel)
    }

    for program in [[0x90_u8, 1, 0x90], [0_u8, 0, 0], [0xFE_u8, 0xB0, 1]]
    {
        let bytes = embroideryFixture(program, [5_u8])
        var error: Swag.Error
        catch { discard try Image.decode("truncated.pec", bytes.toSlice()) } into error
        Swag.require(error.value() is InvalidFormatError)
    }
}
