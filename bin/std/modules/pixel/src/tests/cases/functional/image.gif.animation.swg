#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

// A screen-like frame: opaque colours stored with a zero alpha channel, as a desktop grab gives
// them, and a square of another colour at `squareX`.
func animationFrame(squareX: s32, square: Color)->Image
{
    var result = Image.create(40, 30, .BGRA8)
    for y in 30
    {
        for x in 40
        {
            let inside = x >= squareX and x < squareX + 8 and y >= 10 and y < 18
            let color  = inside ? square : Color.fromArgb(255, 20, 90, 160)
            let at     = cast(u64, (29 - y) * result.rowStride + x * 4)
            let pixels = result.pixels.storage()
            pixels[at]     = color.b
            pixels[at + 1] = color.g
            pixels[at + 2] = color.r
            pixels[at + 3] = 0
        }
    }

    return result
}

func sameColors(decoded: Image, source: Image)->bool
{
    for y in source.height
    {
        for x in source.width
        {
            let a = decoded.pixelColor(x, y)
            let b = source.pixelColor(x, y)
            if a.r != b.r or a.g != b.g or a.b != b.b
            {
                return false
            }
        }
    }

    return true
}

func gifQualityGlyph(character, row, column: s32)->bool
{
    var rows: [7] u8
    switch character
    {
    case 0:     // S
        rows = [14, 17, 16, 14, 1, 17, 14]

    case 1:     // W
        rows = [17, 17, 17, 21, 21, 21, 10]

    case 2:     // A
        rows = [14, 17, 17, 31, 17, 17, 17]

    default:     // G
        rows = [14, 17, 16, 23, 17, 17, 15]
    }

    return (rows[row] & (1 << (4 - column))) != 0
}

func gifQualityFrame(textShift: s32)->Image
{
    const Width  = 280
    const Height = 112
    var result = Image.create(Width, Height, .RGB8)
    for y in Height
    {
        for x in Width
        {
            // A three-channel smooth field produces more than 256 colours and exposes palette
            // banding without relying on a platform font rasterizer.
            let red   = (x * 255) / (Width - 1)
            let green = (y * 255) / (Height - 1)
            let blue  = ((x + y) * 255) / (Width + Height - 2)

            var covered = 0_u32
            for sampleY in 4
            {
                for sampleX in 4
                {
                    // Font cells are four pixels wide and shifted by a quarter pixel, so the
                    // 4x4 coverage estimates retain the anti-aliased glyph edges.
                    let sx = cast(s32, x * 8 + sampleX * 2 + 1) - (30 * 8 + 2) - textShift * 8
                    let sy = cast(s32, y * 8 + sampleY * 2 + 1) - (47 * 8 + 3)
                    if sx >= 0 and sy >= 0
                    {
                        let character = sx / (6 * 32)
                        let column    = (sx / 32) % 6
                        let row       = sy / 32
                        if character < 4 and
                           column < 5 and
                           row < 7 and
                           gifQualityGlyph(character, row, column)
                        {
                            covered += 1
                        }
                    }
                }
            }

            // Blend a light foreground over the gradient using the measured coverage.
            let at     = cast(u64, (Height - 1 - y) * result.rowStride + x * 3)
            let pixels = result.pixels.storage()
            pixels[at]     = cast(u8, (red * cast(s32, 16 - covered) + 255 * cast(s32, covered) + 8) / 16)
            pixels[at + 1] = cast(u8, (green * cast(s32, 16 - covered) + 250 * cast(s32, covered) + 8) / 16)
            pixels[at + 2] = cast(u8, (blue * cast(s32, 16 - covered) + 245 * cast(s32, covered) + 8) / 16)
        }
    }

    return result
}

func gifRgbMeanSquaredError(decoded: Image, source: Image)->u64
{
    var error = 0_u64
    for y in source.height
    {
        for x in source.width
        {
            let actual   = decoded.pixelColor(x, y)
            let expected = source.pixelColor(x, y)
            let dr       = cast(s64, actual.r) - cast(s64, expected.r)
            let dg       = cast(s64, actual.g) - cast(s64, expected.g)
            let db       = cast(s64, actual.b) - cast(s64, expected.b)
            error += cast(u64, dr * dr + dg * dg + db * db)
        }
    }

    return error / (cast(u64, source.width) * cast(u64, source.height) * 3)
}

func localPaletteFlags(bytes: [..] const u8)->Array!{bool}
{
    var result: #returntype
    let packed = bytes[10]
    var offset = 13_u64
    if packed & 0x80
    {
        offset += 3_u64 * (1_u64 << ((packed & 7) + 1))
    }

    while offset < bytes.count
    {
        let marker = bytes[offset]
        offset += 1
        if marker == 0x3B
        {
            return result
        }

        if marker == 0x21
        {
            offset += 1     // Extension label.
        }
        else
        {
            Swag.require(marker == 0x2C)
            let flags = bytes[offset + 8]
            result.add((flags & 0x80) != 0)
            offset += 9
            if flags & 0x80
            {
                offset += 3_u64 * (1_u64 << ((flags & 7) + 1))
            }

            offset += 1     // LZW minimum code size.
        }

        for
        {
            let size = bytes[offset]
            offset += 1
            if not size
            {
                break
            }

            offset += size
        }
    }

    Swag.require(false)
    return result
}

// An animation written frame by frame decodes back with its frames, its timing and its looping;
// an unchanged frame lengthens the one before it.
#test
{
    let folder = Path.combine(Env.getSpecialDirectory(.Temp).toString(), "swag-tests")
    if not Directory.exists(folder)
    {
        expect Directory.create(folder)
    }

    var name = String.from("animation-")
    name += Guid64.random().toString()
    name += ".gif"
    let path = Path.combine(folder, name)
    defer catch File.delete(path)

    let red    = Color.fromArgb(255, 220, 40, 40)
    let yellow = Color.fromArgb(255, 240, 220, 0)
    var frames: [5] Image
    frames[0] = animationFrame(2, red)
    frames[1] = animationFrame(12, red)
    frames[2] = animationFrame(12, red)
    frames[3] = animationFrame(20, yellow)
    frames[4] = animationFrame(20, Color.fromArgb(255, 20, 90, 160))

    var writer = expect Gif.AnimationWriter.create(path, 40, 30)
    for frame in frames
    {
        expect writer.addFrame(frame, 100_000)
    }

    expect writer.end()

    let bytes = expect File.readAllBytes(path)
    Swag.require((bytes[10] & 0x80) != 0)
    let localTables = localPaletteFlags(bytes.toSlice())
    Swag.require(localTables.count == 4)
    Swag.require(not localTables[0] and not localTables[1] and localTables[2] and not localTables[3])
    var reader = expect ImageReader.decode("animation.gif", bytes.toSlice())
    Swag.require(reader.info.frames.count == 4)
    Swag.require(reader.info.loopCount == 0)
    Swag.require(reader.info.canvasWidth == 40 and reader.info.canvasHeight == 30)
    Swag.require(Math.abs(reader.info.frames[0].durationSeconds - 0.1) < 0.001)
    Swag.require(Math.abs(reader.info.frames[1].durationSeconds - 0.2) < 0.001)
    Swag.require(Math.abs(reader.info.frames[2].durationSeconds - 0.1) < 0.001)
    Swag.require(Math.abs(reader.info.frames[3].durationSeconds - 0.1) < 0.001)

    Swag.require(sameColors(expect reader.read(0), frames[0]))
    Swag.require(sameColors(expect reader.read(1), frames[1]))
    Swag.require(sameColors(expect reader.read(2), frames[3]))
    Swag.require(sameColors(expect reader.read(3), frames[4]))
}

// Finite loop counts describe total plays rather than repeats after the first play.
#test
{
    const LoopCounts: [2] u16 = [1, 2]
    let frame = animationFrame(1, Color.fromArgb(255, 220, 40, 40))
    for loopCount in LoopCounts
    {
        let name = Format.toString("gif-loop-count-%-%.gif", loopCount, Guid64.random())
        let path = Path.combine(Env.getSpecialDirectory(.Temp).toString(), name)
        defer discard catch File.delete(path)

        var writer = expect Gif.AnimationWriter.create(path, 40, 30, {loopCount: loopCount})
        expect writer.addFrame(frame, 100_000)
        expect writer.end()

        let bytes  = expect File.readAllBytes(path)
        let reader = expect ImageReader.decode("loop-count.gif", bytes.toSlice())
        Swag.require(reader.info.loopCount == cast(u32, loopCount))
    }
}

// Ending before the first frame still writes a complete GIF stream.
#test
{
    var name = String.from("gif-empty-")
    name += Guid64.random().toString()
    name += ".gif"
    let path = Path.combine(Env.getSpecialDirectory(.Temp).toString(), name)
    defer discard catch File.delete(path)

    var writer = expect Gif.AnimationWriter.create(path, 1, 1)
    expect writer.end()
    let bytes = expect File.readAllBytes(path)
    Swag.require(bytes.count > 13)
    Swag.require(Memory.compare(bytes.storage(), "GIF89a".buffer, 6) == 0)
    Swag.require(bytes[bytes.count - 1] == 0x3B)
}

// A long unchanged screen interval is split without losing time at GIF's delay limit.
#test
{
    var name = String.from("gif-long-delay-")
    name += Guid64.random().toString()
    name += ".gif"
    let path = Path.combine(Env.getSpecialDirectory(.Temp).toString(), name)
    defer discard catch File.delete(path)

    let frame  = animationFrame(2, Color.fromArgb(255, 220, 40, 40))
    var writer = expect Gif.AnimationWriter.create(path, 40, 30)
    expect writer.addFrame(frame, 700_000_000)
    expect writer.end()

    let bytes  = expect File.readAllBytes(path)
    var reader = expect ImageReader.decode("long.gif", bytes.toSlice())
    Swag.require(reader.info.frames.count == 2)
    Swag.require(Math.abs(reader.info.frames[0].durationSeconds - 655.35) < 0.01)
    Swag.require(Math.abs(reader.info.frames[1].durationSeconds - 44.65) < 0.01)
    Swag.require(sameColors(expect reader.read(0), frame))
    Swag.require(sameColors(expect reader.read(1), frame))

    var boundary = expect Gif.AnimationWriter.create(path, 40, 30)
    expect boundary.addFrame(frame, 655_360_000)
    expect boundary.end()
    let boundaryBytes  = expect File.readAllBytes(path)
    var boundaryReader = expect ImageReader.decode("boundary.gif", boundaryBytes.toSlice())
    Swag.require(boundaryReader.info.frames.count == 2)
    Swag.require(Math.abs(boundaryReader.info.frames[0].durationSeconds - 655.34) < 0.01)
    Swag.require(Math.abs(boundaryReader.info.frames[1].durationSeconds - 0.02) < 0.001)
}

// An impossible duration is rejected before it can corrupt the writer's clock.
#test
{
    var name = String.from("gif-overflow-")
    name += Guid64.random().toString()
    name += ".gif"
    let path = Path.combine(Env.getSpecialDirectory(.Temp).toString(), name)
    defer discard catch File.delete(path)

    let frame  = animationFrame(2, Color.fromArgb(255, 220, 40, 40))
    var writer = expect Gif.AnimationWriter.create(path, 40, 30)
    var rejected: Swag.Error
    discard catch writer.addFrame(frame, Swag.U64.Max) into rejected
    Swag.require((rejected.value() is OverflowError))
    expect writer.addFrame(frame, 100_000)
    expect writer.end()

    let bytes  = expect File.readAllBytes(path)
    var reader = expect ImageReader.decode("valid.gif", bytes.toSlice())
    Swag.require(reader.info.frames.count == 1)
    Swag.require(Math.abs(reader.info.frames[0].durationSeconds - 0.1) < 0.001)
}

// An image whose public pixel buffer was released is rejected before frame processing reads it.
#test
{
    var name = String.from("gif-invalid-frame-")
    name += Guid64.random().toString()
    name += ".gif"
    let path = Path.combine(Env.getSpecialDirectory(.Temp).toString(), name)
    defer discard catch File.delete(path)

    var frame = Image.create(1, 1, .RGB8)
    frame.pixels.free()
    var writer = expect Gif.AnimationWriter.create(path, 1, 1)
    var error: Swag.Error
    discard catch writer.addFrame(frame, 100_000) into error
    Swag.require(error.value() != null)

    var truncated = Image.create(1, 1, .RGB8)
    truncated.pixels.count = 0
    var truncatedError: Swag.Error
    discard catch writer.addFrame(truncated, 100_000) into truncatedError
    Swag.require(truncatedError.value() != null)

    let valid = Image.create(1, 1, .RGB8)
    expect writer.addFrame(valid, 100_000)
    expect writer.end()
}

// A still GIF compresses repeated colours instead of storing one code per pixel.
#test
{
    var image = Image.create(256, 256, .RGB8)
    image.fill(Color.fromArgb(255, 30, 60, 90))
    let bytes = expect image.encodeToBytes("flat.gif")
    Swag.require(bytes.count < 4096)

    let decoded = expect Image.decode("flat.gif", bytes.toSlice())
    Swag.require(sameColors(decoded, image))
}

// Ordered dithering is an explicit animation choice for frames with more than 256 colours.
#test
{
    var frame  = Image.create(32, 16, .RGB8)
    let pixels = frame.pixels.storage()
    for y in frame.height
    {
        for x in frame.width
        {
            let at = cast(u64, (frame.height - 1 - y) * frame.rowStride + x * 3)
            pixels[at]     = cast(u8, x * 8)
            pixels[at + 1] = cast(u8, y * 15)
            pixels[at + 2] = cast(u8, (x * 7 + y * 11) & 255)
        }
    }

    var plainName = String.from("gif-plain-")
    plainName += Guid64.random().toString()
    plainName += ".gif"
    var ditherName = String.from("gif-dither-")
    ditherName += Guid64.random().toString()
    ditherName += ".gif"
    let plainPath  = Path.combine(Env.getSpecialDirectory(.Temp).toString(), plainName)
    let ditherPath = Path.combine(Env.getSpecialDirectory(.Temp).toString(), ditherName)
    defer catch File.delete(plainPath)
    defer catch File.delete(ditherPath)

    var plain = expect Gif.AnimationWriter.create(plainPath, 32, 16)
    expect plain.addFrame(frame, 100_000)
    expect plain.end()

    var options: Gif.AnimationOptions
    options.dither = true
    var dithered = expect Gif.AnimationWriter.create(ditherPath, 32, 16, options)
    expect dithered.addFrame(frame, 100_000)
    expect dithered.end()

    let plainBytes  = expect File.readAllBytes(plainPath)
    let ditherBytes = expect File.readAllBytes(ditherPath)
    Swag.require(plainBytes.count != ditherBytes.count or
                 Memory.compare(plainBytes.storage(), ditherBytes.storage(), plainBytes.count) != 0)
    let decoded = expect Image.decode("dithered.gif", ditherBytes.toSlice())
    Swag.require(Hash.Crc32.compute(decoded.pixels.toSlice()) == 148715985_u32)
}

// Gradient and anti-aliased screen text stay close to their source with either palette mapping.
#test
{
    const Width  = 280
    const Height = 112
    let first     = gifQualityFrame(0)
    let second    = gifQualityFrame(2)
    let plainPath = Path.combine(Env.getSpecialDirectory(.Temp).toString(),
                                 Format.toString("gif-quality-plain-%.gif", Guid64.random()))
    let ditherPath = Path.combine(Env.getSpecialDirectory(.Temp).toString(),
                                  Format.toString("gif-quality-dither-%.gif", Guid64.random()))
    defer catch File.delete(plainPath)
    defer catch File.delete(ditherPath)

    var plain = expect Gif.AnimationWriter.create(plainPath, Width, Height)
    expect plain.addFrame(first, 100_000)
    expect plain.addFrame(second, 100_000)
    expect plain.end()

    var options: Gif.AnimationOptions
    options.dither = true
    var dithered = expect Gif.AnimationWriter.create(ditherPath, Width, Height, options)
    expect dithered.addFrame(first, 100_000)
    expect dithered.addFrame(second, 100_000)
    expect dithered.end()

    let plainBytes   = expect File.readAllBytes(plainPath)
    let ditherBytes  = expect File.readAllBytes(ditherPath)
    var plainReader  = expect ImageReader.decode("quality-plain.gif", plainBytes.toSlice())
    var ditherReader = expect ImageReader.decode("quality-dither.gif", ditherBytes.toSlice())
    Swag.require(plainReader.info.frames.count == 2 and ditherReader.info.frames.count == 2)
    let plainFrame  = expect plainReader.read(0)
    let ditherFrame = expect ditherReader.read(0)
    Swag.require(gifRgbMeanSquaredError(plainFrame, first) <= 120)
    Swag.require(gifRgbMeanSquaredError(ditherFrame, first) <= 120)
}

// A change of channel layout alone still extends the previous frame's delay.
#test
{
    let name = Format.toString("gif-channel-layout-%.gif", Guid64.random())
    let path = Path.combine(Env.getSpecialDirectory(.Temp).toString(), name)
    defer discard catch File.delete(path)

    let baseColor   = Color.fromArgb(255, 20, 45, 99)
    let changeColor = Color.fromArgb(255, 130, 19, 211)
    var rgb         = Image.create(17, 3, .RGB8)
    var bgra        = Image.create(17, 3, .BGRA8)
    var rgba        = Image.create(17, 3, .RGBA8)
    var bgr         = Image.create(17, 3, .BGR8)
    rgb.fill(baseColor)
    bgra.fill(baseColor)
    rgba.fill(baseColor)
    bgr.fill(baseColor)
    let rgbaTail = rgba.pixels.storage() + 16 * 4
    rgbaTail[0] = changeColor.r
    rgbaTail[1] = changeColor.g
    rgbaTail[2] = changeColor.b
    let bgrFirst = bgr.pixels.storage() + 2 * bgr.rowStride
    bgrFirst[0] = changeColor.b
    bgrFirst[1] = changeColor.g
    bgrFirst[2] = changeColor.r

    var writer = expect Gif.AnimationWriter.create(path, 17, 3)
    expect writer.addFrame(rgb, 50_000)
    expect writer.addFrame(bgra, 50_000)
    expect writer.addFrame(rgba, 50_000)
    expect writer.addFrame(bgr, 50_000)
    expect writer.end()

    var reader = expect ImageReader.load(path)
    Swag.require(reader.info.frames.count == 3)
    Swag.require(Math.abs(reader.info.frames[0].durationSeconds - 0.1) < 0.001)
    Swag.require(sameColors(expect reader.read(0), rgb))
    Swag.require(sameColors(expect reader.read(1), rgba))
    Swag.require(sameColors(expect reader.read(2), bgr))
}

// Colors in the padded part of a reused global table remain available to later frames.
#test
{
    let name = Format.toString("gif-padded-colors-%.gif", Guid64.random())
    let path = Path.combine(Env.getSpecialDirectory(.Temp).toString(), name)
    defer discard catch File.delete(path)

    const Width  = 61
    const Height = 29
    var frames: [2] Image
    for frame in 2
    {
        frames[frame] = Image.create(Width, Height, .RGB8)
        var pixels = frames[frame].pixels.storage()
        for y in Height
        {
            for x in Width
            {
                let color = 1 + (x + y * 11 + frame * 7) % (37 + frame)
                pixels[0] = color == 38 ? 0 : cast #wrap(u8, color * 101)
                pixels[1] = color == 38 ? 0 : cast #wrap(u8, color * 181 + 11)
                pixels[2] = color == 38 ? 0 : cast #wrap(u8, color * 251 + 17)
                pixels    += 3
            }
        }
    }

    var writer = expect Gif.AnimationWriter.create(path, Width, Height)
    for frame in frames
    {
        expect writer.addFrame(frame, 100_000)
    }

    expect writer.end()

    let bytes  = expect File.readAllBytes(path)
    let tables = localPaletteFlags(bytes.toSlice())
    Swag.require(tables.count == 2 and not tables[0] and not tables[1])
    var reader = expect ImageReader.load(path)
    Swag.require(reader.info.frames.count == 2)
    for frame in frames.count
    {
        Swag.require(sameColors(expect reader.read(cast(u32, frame)), frames[frame]))
    }
}

// A caller can reuse its image after adding each frame, including a cropped change.
#test
{
    let name = Format.toString("gif-reused-input-%.gif", Guid64.random())
    let path = Path.combine(Env.getSpecialDirectory(.Temp).toString(), name)
    defer discard catch File.delete(path)

    var source = Image.create(37, 29, .BGRA8)
    source.fill(Color.fromArgb(0, 28, 59, 118))
    let initial = source
    var writer  = expect Gif.AnimationWriter.create(path, source.width, source.height)
    expect writer.addFrame(source, 100_000)

    let changed = source.pixels.storage() + 8 * source.rowStride + 11 * 4
    changed[0] = 213
    let updated = source
    expect writer.addFrame(source, 100_000)
    changed[0] = 173
    expect writer.end()

    var reader = expect ImageReader.load(path)
    Swag.require(reader.info.frames.count == 2)
    Swag.require(sameColors(expect reader.read(0), initial))
    Swag.require(sameColors(expect reader.read(1), updated))
}
