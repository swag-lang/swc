#global if #command == Swag.CompilerCommand.Test

using Swag, Core, Core.Errors

private func xcfWord(bytes: [..] u8, at: u64, value: u32)
{
    bytes[at]     = cast(u8, value >> 24)
    bytes[at + 1] = cast(u8, (value >> 16) & 255)
    bytes[at + 2] = cast(u8, (value >> 8) & 255)
    bytes[at + 3] = cast(u8, value & 255)
}

private func addXcfWord(data: *Array!{u8}, value: u32)
{
    let at = data.count
    data.resize(at + 4)
    xcfWord(data.toSlice(), at, value)
}

private func xcfProperties(data: *Array!{u8}, kind: u32, values: [..] const u32)
{
    addXcfWord(data, kind)
    addXcfWord(data, cast(u32, values.count) * 4)
    for value in values
    {
        addXcfWord(data, value)
    }
}

private func xcfHeader(width, height: u32, compression: u8, wide = false, extended = false, precision = 150_u32)->Array!{u8}
{
    var result: Array!{u8}
    result.add(cast([..] const u8, "gimp xcf "))
    result.add(cast([..] const u8, (extended ? "v023" : (wide ? "v011" : "file"))))
    result.add(0)
    addXcfWord(ref result, width)
    addXcfWord(ref result, height)
    addXcfWord(ref result, 0)
    if wide or extended
    {
        addXcfWord(ref result, precision)
    }

    addXcfWord(ref result, 17)
    addXcfWord(ref result, 1)
    result.add(compression)
    addXcfWord(ref result, 0)
    addXcfWord(ref result, 0)
    return result
}

private func xcfOffset(data: *Array!{u8}, wide: bool)->u64
{
    if wide
    {
        addXcfWord(data, 0)
    }

    let at = data.count
    addXcfWord(data, 0)
    return at
}

private func xcfHierarchy(data: *Array!{u8}, width, height, channels: u32, wide: bool, bytes: [..] const u8)
{
    addXcfWord(data, width)
    addXcfWord(data, height)
    addXcfWord(data, channels)
    let level = xcfOffset(data, wide)
    discard xcfOffset(data, wide)
    xcfWord(data.toSlice(), level, cast(u32, data.count))
    addXcfWord(data, width)
    addXcfWord(data, height)
    let tile = xcfOffset(data, wide)
    discard xcfOffset(data, wide)
    xcfWord(data.toSlice(), tile, cast(u32, data.count))
    data.add(bytes)
}

private func xcfLayer(data: *Array!{u8}, width, height, kind, channels: u32, bytes: [..] const u8, wide = false, offsetX = 0_s32, offsetY = 0_s32, mode = 0_u32, visible = true, opacity = 255_u32, mask: maybe [..] const u8 = null, group = false, path: maybe [..] const u32 = null, compMode = 0_u32, extended = false, effects = 0_u32, showMask = false, floatingTarget = 0_u32, maskAt: maybe *u32 = null)
{
    addXcfWord(data, width)
    addXcfWord(data, height)
    addXcfWord(data, kind)
    addXcfWord(data, 0)
    xcfProperties(data, 6, [opacity])
    xcfProperties(data, 7, [mode])
    xcfProperties(data, 8, [visible ? 1_u32 : 0_u32])
    xcfProperties(data, 11, [mask ? 1_u32 : 0_u32])
    if showMask
    {
        xcfProperties(data, 13, [1_u32])
    }

    xcfProperties(data, 15, [cast #bit(u32, offsetX), cast #bit(u32, offsetY)])
    if group
    {
        addXcfWord(data, 29)
        addXcfWord(data, 0)
    }

    if path
    {
        xcfProperties(data, 30, path)
    }

    if floatingTarget
    {
        if wide
        {
            xcfProperties(data, 5, [0_u32, floatingTarget])
        }
        else
        {
            xcfProperties(data, 5, [floatingTarget])
        }
    }

    if compMode
    {
        xcfProperties(data, 35, [compMode])
    }

    addXcfWord(data, 0)
    addXcfWord(data, 0)
    let hierarchy   = xcfOffset(data, wide)
    let maskPointer = xcfOffset(data, wide)
    if extended
    {
        addXcfWord(data, 0)
        addXcfWord(data, effects)
    }

    xcfWord(data.toSlice(), hierarchy, cast(u32, data.count))
    xcfHierarchy(data, width, height, channels, wide, bytes)
    if mask
    {
        if let location = maskAt
        {
            deref location = cast(u32, data.count)
        }

        xcfWord(data.toSlice(), maskPointer, cast(u32, data.count))
        addXcfWord(data, width)
        addXcfWord(data, height)
        addXcfWord(data, 0)
        addXcfWord(data, 0)
        addXcfWord(data, 0)
        let pixels = xcfOffset(data, wide)
        xcfWord(data.toSlice(), pixels, cast(u32, data.count))
        xcfHierarchy(data, width, height, 1, wide, mask)
    }
}

// Offsets are signed, hidden layers are skipped, masks modulate alpha, and layers are painted bottom first.
#test
{
    var data   = xcfHeader(2, 2, 0)
    let hidden = xcfOffset(ref data, false)
    let top    = xcfOffset(ref data, false)
    let bottom = xcfOffset(ref data, false)
    discard xcfOffset(ref data, false)
    discard xcfOffset(ref data, false)
    const Red:  [8] u8  = [200, 0, 0, 255, 200, 0, 0, 255]
    const Blue: [12] u8 = [0, 0, 255, 0, 0, 255, 0, 0, 255, 0, 0, 255]
    const Mask: [2] u8  = [0, 127]
    xcfWord(data.toSlice(), hidden, cast(u32, data.count))
    xcfLayer(ref data, 2, 1, 1, 4, Red, mode: 999, visible: false)
    xcfWord(data.toSlice(), top, cast(u32, data.count))
    xcfLayer(ref data, 2, 1, 1, 4, Red, offsetX: -1, offsetY: 1, mask: Mask)
    xcfWord(data.toSlice(), bottom, cast(u32, data.count))
    xcfLayer(ref data, 2, 2, 0, 3, Blue)
    Swag.require(Image.canLoad("layers.XCF"))
    let image = expect Image.decode("layers.xcf", data.toSlice())
    const Expected: [16] u8 = [100, 0, 128, 255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255]
    Swag.require(image.width == 2 and image.height == 2 and image.pixelFormat == .RGBA8)
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
    let probe = expect Image.decode("layers.xcf", data.toSlice(), {decodePixels: false})
    Swag.require(probe.width == 2 and probe.height == 2 and not probe.isValid())

    var outcome: Swag.Error
    catch { discard try Image.decode("layers.xcf", data.toSlice(), {maxPixels: 3}) } into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
    xcfWord(data.toSlice(), top, cast(u32, data.count))
    catch { discard try Image.decode("layers.xcf", data.toSlice()) } into outcome
    Swag.require(outcome.value() is InvalidFormatError)
}

// Modern Normal composites in linear RGB. XCF v11 uses 64-bit offsets.
#test
{
    var data   = xcfHeader(1, 1, 1, wide: true)
    let top    = xcfOffset(ref data, true)
    let bottom = xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    const White: [8] u8 = [0, 255, 0, 255, 0, 255, 0, 128]
    const Black: [6] u8 = [0, 0, 0, 0, 0, 0]
    xcfWord(data.toSlice(), top, cast(u32, data.count))
    xcfLayer(ref data, 1, 1, 1, 4, White, wide: true, mode: 28)
    xcfWord(data.toSlice(), bottom, cast(u32, data.count))
    xcfLayer(ref data, 1, 1, 0, 3, Black, wide: true, mode: 28)
    let image = expect Image.decode("light.xcf", data.toSlice())
    const Expected: [4] u8 = [188, 188, 188, 255]
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
}

// A zlib tile's output must be exactly the 8-bit samples described by the hierarchy.
#test
{
    const Expected: [8] u8 = [40, 10, 70, 255, 63, 55, 33, 155]
    var zlib: Compress.ZLib
    let tile  = expect zlib.compress(Expected)
    var data  = xcfHeader(2, 1, 2, wide: true)
    let layer = xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    xcfWord(data.toSlice(), layer, cast(u32, data.count))
    xcfLayer(ref data, 2, 1, 1, 4, tile.toSlice(), wide: true, mode: 28)
    let image = expect Image.decode("deflate.xcf", data.toSlice())
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)

    var outcome: Swag.Error
    catch { discard try Image.decode("deflate.xcf", data.toSlice()[until data.count - 1]) } into outcome
    Swag.require(outcome.value() is InvalidFormatError)
}

// A group renders its children, then applies its mask. Hidden groups conceal visible children.
#test
{
    var data        = xcfHeader(2, 1, 0, wide: true)
    let hiddenGroup = xcfOffset(ref data, true)
    let hiddenChild = xcfOffset(ref data, true)
    let group       = xcfOffset(ref data, true)
    let child       = xcfOffset(ref data, true)
    let bottom      = xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    const Preview: [4] u8 = [0, 255, 0, 255]
    const Red:     [4] u8 = [255, 0, 0, 255]
    const Blue:    [6] u8 = [0, 0, 255, 0, 0, 255]
    const Mask:    [1] u8 = [127]
    xcfWord(data.toSlice(), hiddenGroup, cast(u32, data.count))
    xcfLayer(ref data, 1, 1, 1, 4, Preview, wide: true, visible: false, group: true)
    xcfWord(data.toSlice(), hiddenChild, cast(u32, data.count))
    xcfLayer(ref data, 1, 1, 1, 4, Preview, wide: true, path: [0_u32, 0])

    xcfWord(data.toSlice(), group, cast(u32, data.count))
    xcfLayer(ref data, 1, 1, 1, 4, Preview, wide: true, offsetX: 1, mask: Mask, group: true)
    xcfWord(data.toSlice(), child, cast(u32, data.count))
    xcfLayer(ref data, 1, 1, 1, 4, Red, wide: true, offsetX: 1, path: [1_u32, 0])
    xcfWord(data.toSlice(), bottom, cast(u32, data.count))
    xcfLayer(ref data, 2, 1, 0, 3, Blue, wide: true)

    let image = expect Image.decode("group.xcf", data.toSlice())
    const Expected: [8] u8 = [0, 0, 255, 255, 127, 0, 128, 255]
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)

    var outcome: Swag.Error
    catch { discard try Image.decode("group.xcf", data.toSlice(), {maxDecodedBytes: 40}) } into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
}

// Overlay blends in encoded RGB and composites in linear light. Union includes source-only pixels.
#test
{
    const Above:   [12] u8 = [180, 80, 40, 164, 45, 230, 110, 178, 180, 80, 40, 164]
    const Below:   [12] u8 = [60, 120, 190, 128, 0, 0, 0, 0, 60, 120, 190, 255]
    const Clipped: [12] u8 = [77, 94, 163, 128, 0, 0, 0, 0, 77, 94, 163, 255]
    const Union:   [12] u8 = [130, 89, 132, 210, 45, 230, 110, 178, 77, 94, 163, 255]
    for compMode in 2
    {
        var data   = xcfHeader(3, 1, 0, extended: true)
        let top    = xcfOffset(ref data, true)
        let bottom = xcfOffset(ref data, true)
        discard xcfOffset(ref data, true)
        discard xcfOffset(ref data, true)
        discard xcfOffset(ref data, true)
        xcfWord(data.toSlice(), top, cast(u32, data.count))
        xcfLayer(ref data, 3, 1, 1, 4, Above, wide: true, mode: 23, compMode: cast(u32, compMode), extended: true)
        xcfWord(data.toSlice(), bottom, cast(u32, data.count))
        xcfLayer(ref data, 3, 1, 1, 4, Below, wide: true, mode: 28, extended: true)
        let image  = expect Image.decode("overlay.xcf", data.toSlice())
        let pixels = compMode ? Union.buffer : Clipped.buffer
        Swag.require(Memory.compare(image.pixels.storage(), pixels, Union.count) == 0)

        xcfWord(data.toSlice(), top, cast(u32, data.count))
        xcfLayer(ref data, 3, 1, 1, 4, Above, wide: true, mode: 23, extended: true, effects: 1)
        var outcome: Swag.Error
        catch { discard try Image.decode("effect.xcf", data.toSlice()) } into outcome
        Swag.require(outcome.value() is UnsupportedFormatError)
    }
}

// Wide XCF tiles preserve all sample bits. Every byte of a multibyte sample has its own RLE plane.
#test
{
    const Samples: [16] u8 = [0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC, 0x80, 0x01,
                              0xE2, 0x10, 0x98, 0x01, 0x44, 0x33, 0xFF, 0xFF]
    const Expected: [8] u16 = [0x1234, 0x5678, 0x9ABC, 0x8001, 0xE210, 0x9801, 0x4433, 0xFFFF]
    for compression in 3
    {
        var payload: Array!{u8}
        switch compression
        {
        case 0:
            payload.add(Samples)

        case 1:
            for index in 8
            {
                payload.add(254)
                payload.add(Samples[index])
                payload.add(Samples[index + 8])
            }

        case 2:
            var zlib: Compress.ZLib
            payload = expect zlib.compress(Samples)
        }

        var data  = xcfHeader(2, 1, cast(u8, compression), extended: true, precision: 250)
        let layer = xcfOffset(ref data, true)
        discard xcfOffset(ref data, true)
        discard xcfOffset(ref data, true)
        discard xcfOffset(ref data, true)
        xcfWord(data.toSlice(), layer, cast(u32, data.count))
        xcfLayer(ref data, 2, 1, 1, 8, payload.toSlice(), wide: true, extended: true)
        let image = expect Image.decode("wide.xcf", data.toSlice())
        Swag.require(image.pixelFormat == .RGBA16 and image.byteCount == 16)
        Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, image.byteCount) == 0)
        let probe = expect Image.decode("wide.xcf", data.toSlice(), {decodePixels: false})
        Swag.require(probe.pixelFormat == .RGBA16 and not probe.isValid())

        var outcome: Swag.Error
        catch { discard try Image.decode("wide.xcf", data.toSlice(), {maxDecodedBytes: 15}) } into outcome
        Swag.require(outcome.value() is UnsupportedFormatError)
    }
}

// Linear floating-point XCF preserves extended range and sample precision.
#test
{
    const Samples:  [16] u8 = [0x3F, 0xC0, 0, 0, 0xBE, 0x80, 0, 0, 0x3E, 0, 0, 0, 0x3F, 0x20, 0, 0]
    const Expected: [4] f32 = [1.5, -0.25, 0.125, 0.625]
    var data  = xcfHeader(1, 1, 0, extended: true, precision: 600)
    let layer = xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    xcfWord(data.toSlice(), layer, cast(u32, data.count))
    xcfLayer(ref data, 1, 1, 1, 16, Samples, wide: true, extended: true)
    let image = expect Image.decode("float.xcf", data.toSlice())
    Swag.require(image.pixelFormat == .RGBAF32 and image.byteCount == 16)
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, image.byteCount) == 0)

    xcfWord(data.toSlice(), data.count - 16, 0x7F800000)
    var outcome: Swag.Error
    catch { discard try Image.decode("float.xcf", data.toSlice()) } into outcome
    Swag.require(outcome.value() is InvalidFormatError)
}

// Binary16 expands exactly to binary32. Unsigned 32-bit values normalize to linear floats.
#test
{
    const Half:            [8] u8  = [0x3E, 0, 0xB4, 0, 0x30, 0, 0x39, 0]
    const Integer:         [16] u8 = [0x80, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF, 0x40, 0, 0, 0, 0xC0, 0, 0, 0]
    const HalfExpected:    [4] f32 = [1.5, -0.25, 0.125, 0.625]
    const IntegerExpected: [4] f32 = [0.5, 1, 0.25, 0.75]
    for precision in [300_u32, 500_u32]
    {
        let half     = precision == 500
        let samples  = half ? Swag.makeSlice(Half.buffer, Half.count) : Swag.makeSlice(Integer.buffer, Integer.count)
        let expected = half ? HalfExpected.buffer : IntegerExpected.buffer
        var data     = xcfHeader(1, 1, 0, extended: true, precision: precision)
        let layer    = xcfOffset(ref data, true)
        discard xcfOffset(ref data, true)
        discard xcfOffset(ref data, true)
        discard xcfOffset(ref data, true)
        xcfWord(data.toSlice(), layer, cast(u32, data.count))
        xcfLayer(ref data, 1, 1, 1, cast(u32, samples.count), samples, wide: true, extended: true)
        let image = expect Image.decode("high-precision.xcf", data.toSlice())
        Swag.require(image.pixelFormat == .RGBAF32 and image.byteCount == 16)
        Swag.require(Memory.compare(image.pixels.storage(), expected, image.byteCount) == 0)
    }
}

// A source-clipping layer discards the backdrop outside its bounds and where source alpha is zero.
#test
{
    const Above:       [16] u8 = [66, 0, 0, 255, 66, 0, 0, 64, 66, 0, 0, 128, 66, 0, 0, 0]
    const Below:       [12] u8 = [0, 0, 200, 128, 0, 0, 200, 128, 0, 0, 200, 128]
    const Clipped:     [16] u8 = [66, 0, 0, 64, 66, 0, 0, 128, 0, 0, 0, 0, 0, 0, 0, 0]
    const Intersected: [16] u8 = [0, 0, 0, 0, 66, 0, 0, 64, 0, 0, 0, 0, 0, 0, 0, 0]
    for compMode in [3_u32, 4_u32]
    {
        var data   = xcfHeader(4, 1, 0, wide: true)
        let top    = xcfOffset(ref data, true)
        let bottom = xcfOffset(ref data, true)
        discard xcfOffset(ref data, true)
        discard xcfOffset(ref data, true)
        xcfWord(data.toSlice(), top, cast(u32, data.count))
        xcfLayer(ref data, 4, 1, 1, 4, Above, wide: true, mode: 28, offsetX: -1, compMode: compMode)
        xcfWord(data.toSlice(), bottom, cast(u32, data.count))
        xcfLayer(ref data, 3, 1, 1, 4, Below, wide: true, mode: 28, offsetX: 1)
        let image    = expect Image.decode("source-clip.xcf", data.toSlice())
        let expected = compMode == 3 ? Clipped.buffer : Intersected.buffer
        Swag.require(Memory.compare(image.pixels.storage(), expected, Clipped.count) == 0)
    }
}

// Displaying a layer mask replaces its RGB pixels with the linear grayscale mask.
#test
{
    const Pixels:   [9] u8  = [255, 0, 0, 255, 0, 0, 255, 0, 0]
    const Mask:     [3] u8  = [0, 128, 255]
    const Expected: [12] u8 = [0, 0, 0, 255, 188, 188, 188, 255, 255, 255, 255, 255]
    var data  = xcfHeader(3, 1, 0, wide: true)
    let layer = xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    xcfWord(data.toSlice(), layer, cast(u32, data.count))
    xcfLayer(ref data, 3, 1, 0, 3, Pixels, wide: true, mode: 30, mask: Mask, showMask: true)
    let image = expect Image.decode("shown-mask.xcf", data.toSlice())
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
}

// A pass-through group paints over the backdrop before applying its own opacity and mask.
#test
{
    const White:    [3] u8 = [255, 255, 255]
    const Black:    [6] u8 = [0, 0, 0, 0, 0, 0]
    const Mask:     [1] u8 = [128]
    const Expected: [8] u8 = [0, 0, 0, 255, 137, 137, 137, 255]
    const Clipped:  [8] u8 = [0, 0, 0, 0, 255, 255, 255, 64]
    for compMode in [0_u32, 3_u32]
    {
        var data   = xcfHeader(2, 1, 0, wide: true)
        let group  = xcfOffset(ref data, true)
        let child  = xcfOffset(ref data, true)
        let bottom = xcfOffset(ref data, true)
        discard xcfOffset(ref data, true)
        discard xcfOffset(ref data, true)
        xcfWord(data.toSlice(), group, cast(u32, data.count))
        xcfLayer(ref data, 1, 1, 0, 3, White, wide: true, offsetX: 1, mode: 61, opacity: 128, mask: Mask, group: true)
        xcfWord(data.toSlice(), child, cast(u32, data.count))
        xcfLayer(ref data, 1, 1, 0, 3, White, wide: true, offsetX: 1, mode: 28, path: [0_u32, 0], compMode: compMode)
        xcfWord(data.toSlice(), bottom, cast(u32, data.count))
        xcfLayer(ref data, 2, 1, 0, 3, Black, wide: true, mode: 28)
        let image  = expect Image.decode("pass-through.xcf", data.toSlice())
        let pixels = compMode ? Clipped.buffer : Expected.buffer
        Swag.require(Memory.compare(image.pixels.storage(), pixels, Expected.count) == 0)
    }
}

// A group's rendered pixels are blended as a single layer, including the intersection rule.
#test
{
    const Gray:        [3] u8 = [128, 128, 128]
    const Below:       [6] u8 = [128, 128, 128, 128, 128, 128]
    const Expected:    [8] u8 = [128, 128, 128, 255, 61, 61, 61, 255]
    const Intersected: [8] u8 = [0, 0, 0, 0, 61, 61, 61, 255]
    for compMode in [0_u32, 4_u32]
    {
        var data   = xcfHeader(2, 1, 0, wide: true)
        let group  = xcfOffset(ref data, true)
        let child  = xcfOffset(ref data, true)
        let bottom = xcfOffset(ref data, true)
        discard xcfOffset(ref data, true)
        discard xcfOffset(ref data, true)
        xcfWord(data.toSlice(), group, cast(u32, data.count))
        xcfLayer(ref data, 1, 1, 0, 3, Gray, wide: true, offsetX: 1, mode: 30, group: true, compMode: compMode)
        xcfWord(data.toSlice(), child, cast(u32, data.count))
        xcfLayer(ref data, 1, 1, 0, 3, Gray, wide: true, offsetX: 1, mode: 28, path: [0_u32, 0])
        xcfWord(data.toSlice(), bottom, cast(u32, data.count))
        xcfLayer(ref data, 2, 1, 0, 3, Below, wide: true, mode: 28)
        let image  = expect Image.decode("group-blend.xcf", data.toSlice())
        let pixels = compMode ? Intersected.buffer : Expected.buffer
        Swag.require(Memory.compare(image.pixels.storage(), pixels, Expected.count) == 0)
    }
}

// Complementary encoded bytes reach the white side of the Hard Mix threshold.
#test
{
    const Above:    [3] u8 = [0, 2, 0]
    const Below:    [3] u8 = [255, 253, 254]
    const Expected: [4] u8 = [255, 255, 0, 255]
    var data   = xcfHeader(1, 1, 0, extended: true)
    let top    = xcfOffset(ref data, true)
    let bottom = xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    xcfWord(data.toSlice(), top, cast(u32, data.count))
    xcfLayer(ref data, 1, 1, 0, 3, Above, wide: true, mode: 51, extended: true)
    xcfWord(data.toSlice(), bottom, cast(u32, data.count))
    xcfLayer(ref data, 1, 1, 0, 3, Below, wide: true, mode: 28, extended: true)
    let image = expect Image.decode("hard-mix.xcf", data.toSlice())
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
}

// The historical Overlay identifier uses the same formula as legacy Soft Light.
#test
{
    const Above:    [3] u8 = [0, 128, 255]
    const Below:    [3] u8 = [128, 64, 128]
    const Expected: [4] u8 = [64, 64, 192, 255]
    var data   = xcfHeader(1, 1, 0)
    let top    = xcfOffset(ref data, false)
    let bottom = xcfOffset(ref data, false)
    discard xcfOffset(ref data, false)
    discard xcfOffset(ref data, false)
    xcfWord(data.toSlice(), top, cast(u32, data.count))
    xcfLayer(ref data, 1, 1, 0, 3, Above, mode: 5)
    xcfWord(data.toSlice(), bottom, cast(u32, data.count))
    xcfLayer(ref data, 1, 1, 0, 3, Below)
    let image = expect Image.decode("legacy-overlay.xcf", data.toSlice())
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
}

// HSV Hue changes the RGB triple while preserving value, saturation, and backdrop alpha.
#test
{
    const Above:    [3] u8 = [0, 255, 0]
    const Below:    [4] u8 = [128, 64, 32, 128]
    const Expected: [4] u8 = [32, 128, 32, 128]
    var data   = xcfHeader(1, 1, 0, wide: true)
    let top    = xcfOffset(ref data, true)
    let bottom = xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    xcfWord(data.toSlice(), top, cast(u32, data.count))
    xcfLayer(ref data, 1, 1, 0, 3, Above, wide: true, mode: 37)
    xcfWord(data.toSlice(), bottom, cast(u32, data.count))
    xcfLayer(ref data, 1, 1, 1, 4, Below, wide: true, mode: 28)
    let image = expect Image.decode("hue.xcf", data.toSlice())
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
}

// A neutral LCH Hue layer has no hue to replace in the backdrop.
#test
{
    const Above: [3] u8 = [128, 128, 128]
    const Below: [4] u8 = [80, 140, 200, 200]
    var data   = xcfHeader(1, 1, 0, wide: true)
    let top    = xcfOffset(ref data, true)
    let bottom = xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    xcfWord(data.toSlice(), top, cast(u32, data.count))
    xcfLayer(ref data, 1, 1, 0, 3, Above, wide: true, mode: 24)
    xcfWord(data.toSlice(), bottom, cast(u32, data.count))
    xcfLayer(ref data, 1, 1, 1, 4, Below, wide: true, mode: 28)
    let image = expect Image.decode("lch-neutral.xcf", data.toSlice())
    Swag.require(Memory.compare(image.pixels.storage(), Below.buffer, Below.count) == 0)
}

// The alpha operators apply distinct removal rules while retaining the same representative color.
#test
{
    const Above: [4] u8 = [100, 150, 200, 128]
    const Below: [4] u8 = [100, 150, 200, 192]
    const Alpha: [4] u8 = [96, 96, 255, 64]
    for index in Alpha.count
    {
        var data   = xcfHeader(1, 1, 0, wide: true)
        let top    = xcfOffset(ref data, true)
        let bottom = xcfOffset(ref data, true)
        discard xcfOffset(ref data, true)
        discard xcfOffset(ref data, true)
        xcfWord(data.toSlice(), top, cast(u32, data.count))
        xcfLayer(ref data, 1, 1, 1, 4, Above, wide: true, mode: 57 + cast(u32, index))
        xcfWord(data.toSlice(), bottom, cast(u32, data.count))
        xcfLayer(ref data, 1, 1, 1, 4, Below, wide: true, mode: 28)
        let image = expect Image.decode("alpha-blend.xcf", data.toSlice())
        Swag.require(Memory.compare(image.pixels.storage(), Below.buffer, 3) == 0)
        Swag.require(image.pixels[3] == Alpha[index])
    }
}

// Legacy component transfer affects hue, saturation, lightness, and value in encoded RGB.
#test
{
    const Above:    [3] u8     = [0, 255, 0]
    const Below:    [3] u8     = [128, 64, 32]
    const Expected: [4] [4] u8 = [[32, 128, 32, 255], [128, 43, 0, 255], [0, 160, 0, 255], [255, 128, 64, 255]]
    for index in Expected.count
    {
        var data   = xcfHeader(1, 1, 0)
        let top    = xcfOffset(ref data, false)
        let bottom = xcfOffset(ref data, false)
        discard xcfOffset(ref data, false)
        discard xcfOffset(ref data, false)
        xcfWord(data.toSlice(), top, cast(u32, data.count))
        xcfLayer(ref data, 1, 1, 0, 3, Above, mode: 11 + cast(u32, index))
        xcfWord(data.toSlice(), bottom, cast(u32, data.count))
        xcfLayer(ref data, 1, 1, 0, 3, Below)
        let image = expect Image.decode("legacy-component-blend.xcf", data.toSlice())
        Swag.require(Memory.compare(image.pixels.storage(), Expected[index].buffer, 4) == 0)
    }
}

// Dissolve draws coverage at the same canvas coordinates across clipped tiles and masks.
#test
{
    const Above: [12] u8 = [240, 16, 24, 240, 16, 24, 240, 16, 24, 240, 16, 24]
    const Mask:  [4] u8  = [255, 0, 255, 255]
    var data   = xcfHeader(8, 2, 0)
    let source = xcfOffset(ref data, false)
    discard xcfOffset(ref data, false)
    discard xcfOffset(ref data, false)
    xcfWord(data.toSlice(), source, cast(u32, data.count))
    xcfLayer(ref data, 2, 2, 0, 3, Above, offsetX: 2, mode: 1, opacity: 127, mask: Mask)
    let image = expect Image.decode("dissolve.xcf", data.toSlice())
    for y in 2
    {
        for x in 8
        {
            let index    = 4 * (y * 8 + x)
            let selected = y == 0 and x == 2
            Swag.require(image.pixels[index + 3] == (selected ? 255 : 0))
            if selected
            {
                Swag.require(image.pixels[index] == Above[0])
                Swag.require(image.pixels[index + 1] == Above[1])
                Swag.require(image.pixels[index + 2] == Above[2])
            }
        }
    }
}

// Packed Dissolve retains the backdrop alpha only when the mode clips to it.
#test
{
    const Above: [6] u8 = [3, 240, 3, 16, 3, 24]
    const Below: [8] u8 = [15, 20, 15, 32, 15, 200, 15, 128]
    for compMode in 1 until 3
    {
        var data   = xcfHeader(8, 2, 1, wide: true)
        let source = xcfOffset(ref data, true)
        let target = xcfOffset(ref data, true)
        discard xcfOffset(ref data, true)
        discard xcfOffset(ref data, true)
        xcfWord(data.toSlice(), source, cast(u32, data.count))
        xcfLayer(ref data, 2, 2, 0, 3, Above, wide: true, offsetX: 2, mode: 1, opacity: 127, compMode: cast(u32, compMode))
        xcfWord(data.toSlice(), target, cast(u32, data.count))
        xcfLayer(ref data, 8, 2, 1, 4, Below, wide: true, mode: 28)
        let image = expect Image.decode("packed-dissolve.xcf", data.toSlice())
        for y in 2
        {
            for x in 8
            {
                let selected = (y == 0 and x == 2) or (y == 1 and x == 3)
                let index    = 4 * (y * 8 + x)
                Swag.require(image.pixels[index] == (selected ? 240 : 20))
                Swag.require(image.pixels[index + 3] == (selected and compMode == 1 ? 255 : 128))
            }
        }
    }
}

// A saved floating selection is composited into its drawable before the layer stack.
#test
{
    const Below:    [8] u8  = [224, 8, 16, 255, 224, 8, 16, 255]
    const Above:    [8] u8  = [24, 16, 232, 255, 24, 16, 232, 255]
    const Expected: [12] u8 = [224, 8, 16, 255, 24, 16, 232, 255, 24, 16, 232, 255]
    var data   = xcfHeader(3, 1, 0, wide: true)
    let source = xcfOffset(ref data, true)
    let target = xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    let destination = cast(u32, data.count)
    xcfWord(data.toSlice(), target, destination)
    xcfLayer(ref data, 2, 1, 1, 4, Below, wide: true, mode: 28)
    xcfWord(data.toSlice(), source, cast(u32, data.count))
    xcfLayer(ref data, 2, 1, 1, 4, Above, wide: true, offsetX: 1, mode: 28, floatingTarget: destination)
    let image = expect Image.decode("floating-selection.xcf", data.toSlice())
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
}

// A floating grayscale layer edits the drawable mask instead of painting gray into the canvas.
#test
{
    const Below:    [9] u8  = [224, 8, 16, 224, 8, 16, 224, 8, 16]
    const Above:    [4] u8  = [255, 255, 255, 0]
    const Mask:     [3] u8  = [0, 0, 0]
    const Expected: [12] u8 = [0, 0, 0, 0, 224, 8, 16, 255, 0, 0, 0, 0]
    var data   = xcfHeader(3, 1, 0, wide: true)
    let source = xcfOffset(ref data, true)
    let target = xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    var mask: u32
    xcfWord(data.toSlice(), target, cast(u32, data.count))
    xcfLayer(ref data, 3, 1, 0, 3, Below, wide: true, mode: 28, mask: Mask, maskAt: ref mask)
    xcfWord(data.toSlice(), source, cast(u32, data.count))
    xcfLayer(ref data, 2, 1, 3, 2, Above, wide: true, offsetX: 1, mode: 28, floatingTarget: mask)
    let image = expect Image.decode("floating-mask.xcf", data.toSlice())
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
}

// The active selection gates a saved floating layer in image coordinates.
#test
{
    const Below:     [8] u8  = [224, 8, 16, 255, 224, 8, 16, 255]
    const Above:     [8] u8  = [24, 16, 232, 255, 24, 16, 232, 255]
    const Selection: [3] u8  = [0, 0, 255]
    const Expected:  [12] u8 = [224, 8, 16, 255, 224, 8, 16, 255, 24, 16, 232, 255]
    var data   = xcfHeader(3, 1, 0, wide: true)
    let source = xcfOffset(ref data, true)
    let target = xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    let channel = xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    let destination = cast(u32, data.count)
    xcfWord(data.toSlice(), target, destination)
    xcfLayer(ref data, 2, 1, 1, 4, Below, wide: true, mode: 28)
    xcfWord(data.toSlice(), source, cast(u32, data.count))
    xcfLayer(ref data, 2, 1, 1, 4, Above, wide: true, offsetX: 1, mode: 28, floatingTarget: destination)
    xcfWord(data.toSlice(), channel, cast(u32, data.count))
    addXcfWord(ref data, 3)
    addXcfWord(ref data, 1)
    addXcfWord(ref data, 0)
    xcfProperties(ref data, 4, [])
    addXcfWord(ref data, 0)
    addXcfWord(ref data, 0)
    let pixels = xcfOffset(ref data, true)
    xcfWord(data.toSlice(), pixels, cast(u32, data.count))
    xcfHierarchy(ref data, 3, 1, 1, true, Selection)
    let image = expect Image.decode("floating-selection-edge.xcf", data.toSlice())
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
}

// Packed RLE word rows preserve component byte order and clear transparent lanes across the tail.
#test
{
    const Width = 19
    var tile: Array!{u8}
    for component in 4
    {
        for byte in 2
        {
            tile.add(256 - Width)
            for x in Width
            {
                let expected = component == 3 and (x == 5 or x == Width - 1) ? 0_u64 : (component + 1) * 9509 + x * 819
                tile.add(cast(u8, (expected >> ((1 - byte) * 8)) & 255))
            }
        }
    }

    var data = xcfHeader(Width, 1, 1, wide: true, precision: 250)
    data[12] = '2'
    let source = xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    discard xcfOffset(ref data, true)
    xcfWord(data.toSlice(), source, cast(u32, data.count))
    xcfLayer(ref data, Width, 1, 1, 8, tile.toSlice(), wide: true, mode: 28)
    let image  = expect Image.decode("packed-rle-words.xcf", data.toSlice())
    let pixels = cast([*] const u16, image.pixels.storage())
    Swag.require(image.pixelFormat == .RGBA16)
    for x in Width
    {
        for component in 4
        {
            let expected = x == 5 or x == Width - 1 ? 0_u64 : (component + 1) * 9509 + x * 819
            Swag.require(pixels[x * 4 + component] == expected)
        }
    }
}
