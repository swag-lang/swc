#global #[Swag.StrictSafety]
#global private

using Swag, Core, Core.Errors

func addResource(target: *ConcatBuffer, id: u16, data: [..] const u8)
{
    target.addBytes("8BIM")
    target.addBigEndian(id)
    target.addBigEndian(0_u16)
    target.addBigEndian(cast(u32, data.count))
    target.addBytes(data)
    if data.count & 1
    {
        target.addNative(0_u8)
    }
}

// Adds a name of ASCII letters, and ends it with `last` and a zero.
func addUnicode(target: *ConcatBuffer, units: [..] const u8, last: u16)
{
    target.addBigEndian(cast(u32, units.count) + 2)
    for unit in units
    {
        target.addBigEndian(cast(u16, unit))
    }

    target.addBigEndian(last)
    target.addBigEndian(0_u16)
}

// Adds the display record of a channel, without the padding of the older resource.
func addDisplay(target: *ConcatBuffer, model: u16, words: [4] u16, opacity: u16, use: u8)
{
    target.addBigEndian(model)
    for word in words
    {
        target.addBigEndian(word)
    }

    target.addBigEndian(opacity)
    target.addNative(use)
}

// Builds a document of one row. `planes` holds the samples of each channel, most significant byte first.
func document(mode, depth, channels: u16, resources, planes: [..] const u8, width: u32, layerSection: [..] const u8 = [])->ConcatBuffer
{
    var result: #returntype
    result.addBytes("8BPS")
    result.addBigEndian(1_u16)
    result.addBytes([0_u8, 0, 0, 0, 0, 0])
    result.addBigEndian(channels)
    result.addBigEndian(1_u32)
    result.addBigEndian(width)
    result.addBigEndian(depth)
    result.addBigEndian(mode)
    result.addBigEndian(0_u32)
    result.addBigEndian(cast(u32, resources.count))
    result.addBytes(resources)
    result.addBigEndian(cast(u32, layerSection.count))
    result.addBytes(layerSection)
    result.addBigEndian(0_u16)
    result.addBytes(planes)
    return result
}

func open(document: ConcatBuffer)->ImageReader => expect ImageReader.decode("channels.psd", nnBytes(document.toSlice()))

// A saved selection and a spot ink keep their names, their colors and their samples.
#test
{
    var names, displays, resources: ConcatBuffer
    addUnicode(ref names, "Selection ", 0xE9)
    addUnicode(ref names, "Light tea", 0x6C)
    displays.addBigEndian(1_u32)
    addDisplay(ref displays, 0, [0xFFFF, 0, 0, 0], 50, 1)
    addDisplay(ref displays, 0, [0x4040, 0xC0C0, 0xB0B0, 0], 25, 2)
    addResource(ref resources, 1045, nnBytes(names.toSlice()))
    addResource(ref resources, 1053, [0_u8, 0, 0, 3, 0, 0, 0, 2])
    addResource(ref resources, 1077, nnBytes(displays.toSlice()))

    const Planes: [10] u8 = [10, 20, 30, 40, 50, 60, 70, 80, 90, 100]
    var reader = open(document(3, 8, 5, nnBytes(resources.toSlice()), Planes, 2))
    let frames = ref reader.info.frames
    Swag.require(frames.count == 3 and frames[0].pixelFormat == .RGB8)

    let selection = ref frames[1]
    Swag.require(selection.kind == .Channel and selection.pixelFormat == .Gray8 and selection.layer == 3)
    Swag.require(selection.name == "Selection é" and selection.channelState.opacity == 0.5)
    Swag.require(selection.channelState.isMasked and
                 not selection.channelState.isInk and
                 selection.channelState.color == Color.fromRgb(255, 0, 0))

    let ink = ref frames[2]
    Swag.require(ink.name == "Light teal" and ink.layer == 4 and ink.channelState.opacity == 0.25)
    Swag.require(ink.channelState.isInk and
                 not ink.channelState.isMasked and
                 ink.channelState.color == Color.fromRgb(0x40, 0xC0, 0xB0))

    for index in 1_u32 to 2
    {
        let image = expect reader.read(index)
        assertImage(image, 2, 1, .Gray8)
        let first = Planes[4 + index * 2]
        Swag.require(image.pixelColor(0, 0).r == first and image.pixelColor(1, 0).r == first + 10)
    }

    assertPixel(expect reader.read(0), 1, 0, Color.fromRgb(20, 40, 60))
}

// Names count the merged transparency, which stays in the composite.
#test
{
    var layers, resources: ConcatBuffer
    layers.addBigEndian(2_u32)
    layers.addBigEndian(0_u16)
    addResource(ref resources, 1006, "\x0CTransparency\x07Alpha 1")
    addResource(ref resources, 1053, [0_u8, 0, 0, 0, 0, 0, 0, 10])
    const Planes: [10] u8 = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]
    var reader = open(document(1, 16, 3, nnBytes(resources.toSlice()), Planes[until 6], 1, nnBytes(layers.toSlice())))
    let frames = ref reader.info.frames
    Swag.require(frames.count == 2 and frames[0].pixelFormat == .GrayAlpha16)
    Swag.require(frames[1].name == "Alpha 1" and frames[1].pixelFormat == .Gray16 and frames[1].layer == 2)
    let image = expect reader.read(1)
    Swag.require(pixelValues!{u16}(image.pixels.toSlice())[0] == 0x0405)
}

// Composites of 32 bits also have white mixed into their translucent pixels, and keep light above one.
#test
{
    var section, samples: ConcatBuffer
    section.addBigEndian(0_u32)
    section.addBigEndian(0_u32)
    section.addBytes("8BIMMt32")
    section.addBigEndian(0_u32)
    for value in [0.75_f32, 1.25, 1, 0.25, 0.5, 0]
    {
        samples.addBigEndian(cast #bit(u32, value))
    }

    let image = expect Image.decode("matted.psd", nnBytes(document(1, 32, 2, [], nnBytes(samples.toSlice()), 3, nnBytes(section.toSlice())).toSlice()))
    assertImage(image, 3, 1, .GrayAlphaF32)
    let pixels = pixelValues!{f32}(image.pixels.toSlice())
    Swag.require(pixels[0] == 0 and pixels[1] == 0.25)
    Swag.require(pixels[2] == 1.5 and pixels[3] == 0.5)
    Swag.require(pixels[4] == 1 and pixels[5] == 0)
}

// Every color model of a channel record gives an sRGB color, with the padding of the older resource.
#test
{
    var displays, resources: ConcatBuffer
    let models: [6] u16 = [1, 2, 7, 8, 0x2331, 0]
    const Words: [6][4] u16 = [
        [0x5555, 0xFFFF, 0xFFFF, 0],     // Green: a third of the circle.
        [0xFFFF, 0, 0xFFFF, 0xFFFF],     // Magenta ink.
        [10000, 0, 0, 0],                // White, by its lightness.
        [5000, 0, 0, 0],                 // Middle gray, rounded down.
        [0x3566, 0x6338, 0x3365, 0],     // A color book.
        [0xFFFF, 0x8080, 0, 0]]
    for model, index in models
    {
        addDisplay(ref displays, model, Words[index], 100, 2)
        displays.addNative(0_u8)
    }

    addResource(ref resources, 1007, nnBytes(displays.toSlice()))
    const Planes: [7] u8 = [1, 2, 3, 4, 5, 6, 7]
    let reader = open(document(2, 8, 7, nnBytes(resources.toSlice()), Planes, 1))
    Swag.require(reader.info.frames.count == 7)
    const Colors = [Color.fromRgb(0, 255, 0), Color.fromRgb(255, 0, 255), Color.fromRgb(255, 255, 255), Color.fromRgb(127, 127, 127), Color.fromRgb(0, 0, 0), Color.fromRgb(255, 128, 0)]
    for expected, index in Colors
    {
        let state = ref reader.info.frames[index + 1].channelState
        Swag.require(state.isInk and state.opacity == 1 and state.color == expected)
    }
}

// Inks print one after the other. A clear ink filters the light, and an opaque one hides what is below it.
#test
{
    var displays, resources: ConcatBuffer
    displays.addBigEndian(1_u32)
    addDisplay(ref displays, 0, [0, 0xFFFF, 0xFFFF, 0], 0, 2)
    addDisplay(ref displays, 0, [0xFFFF, 0xFFFF, 0, 0], 100, 2)
    addDisplay(ref displays, 0, [0xFFFF, 0, 0, 0], 50, 1)
    addResource(ref resources, 1006, "\x04Cyan\x06Yellow\x07Alpha 1")
    addResource(ref resources, 1077, nnBytes(displays.toSlice()))

    // Bare paper, cyan alone, yellow alone, both, and half cyan. The selection does not print.
    const Planes: [15] u8 = [255, 0, 255, 0, 127, 255, 255, 0, 0, 255, 0, 0, 0, 0, 0]
    const Colors = [Color.fromRgb(255, 255, 255), Color.fromRgb(0, 255, 255), Color.fromRgb(255, 255, 0), Color.fromRgb(255, 255, 0), Color.fromRgb(127, 255, 255)]
    var reader = open(document(7, 8, 3, nnBytes(resources.toSlice()), Planes, 5))
    let image  = expect reader.read(0)
    assertImage(image, 5, 1, .RGB8)
    for color, x in Colors
    {
        assertPixel(image, cast(s32, x), 0, color)
    }

    let frames = ref reader.info.frames
    Swag.require(frames.count == 4 and
                 frames[1].name == "Cyan" and
                 frames[2].name == "Yellow" and
                 frames[3].name == "Alpha 1")
    Swag.require(frames[1].channelState.isInk and not frames[3].channelState.isInk)
    Swag.require((expect reader.read(2)).pixelColor(1, 0).r == 255)
}

// Without descriptions, the channels are the process inks. A document of selections shows the first one.
#test
{
    const Planes: [8] u8 = [0, 0, 0xFF, 0xFF, 0xFF, 0xFF, 0x80, 0x80]
    let plain = expect Image.decode("inks.psd", nnBytes(document(7, 16, 4, [], Planes, 1).toSlice()))
    assertImage(plain, 1, 1, .RGB16)
    let words = pixelValues!{u16}(plain.pixels.toSlice())
    Swag.require(words[0] == 0 and words[1] == 0x8080 and words[2] == 0x8080)

    var displays, resources: ConcatBuffer
    displays.addBigEndian(1_u32)
    addDisplay(ref displays, 0, [0xFFFF, 0, 0, 0], 50, 1)
    addDisplay(ref displays, 0, [0xFFFF, 0, 0, 0], 50, 1)
    addResource(ref resources, 1077, nnBytes(displays.toSlice()))
    let selections = expect Image.decode("selections.psd", nnBytes(document(7, 8, 2, nnBytes(resources.toSlice()), Planes[5 until 7], 1).toSlice()))
    assertPixel(selections, 0, 0, Color.fromRgb(255, 255, 255))

    // Deeper samples have no multichannel form, and a document needs an ink.
    requireError(try Image.decode("float.psd", nnBytes(document(7, 32, 2, [], Planes, 1).toSlice())), UnsupportedFormatError)
    requireError(try Image.decode("empty.psd", nnBytes(document(7, 8, 0, [], [], 1).toSlice())), InvalidFormatError)
}

// Damaged descriptions leave the channels without a name or a color.
#test
{
    const Resources: [3][..] const u8 = [[0xFF_u8, 65], "\x05Al", [0_u8, 0, 0, 1, 0, 0]]
    const Ids:       [3] u16 = [1006, 1006, 1077]
    for bytes, index in Resources
    {
        var resources: ConcatBuffer
        addResource(ref resources, Ids[index], bytes)
        addResource(ref resources, 1045, [0xFF_u8, 0xFF, 0xFF, 0xFF, 0, 65])
        addResource(ref resources, 1053, [0_u8, 0, 0, 1])
        const Planes: [5] u8 = [1, 2, 3, 4, 5]
        let reader = open(document(3, 8, 5, nnBytes(resources.toSlice()), Planes, 1))
        Swag.require(reader.info.frames.count == 3)
        for frame in 1_u32 to 2
        {
            Swag.require(reader.info.frames[frame].name.isEmpty() and reader.info.frames[frame].channelState.color == Color.fromRgb(0, 0, 0))
        }
    }
}

// A layer keeps the settings of its effects, and the adjustments of its masks.
#test
{
    var record, section: ConcatBuffer
    record.addBigEndian(1_u16)
    for edge in [0_u32, 0, 1, 1]
    {
        record.addBigEndian(edge)
    }

    record.addBigEndian(1_u16)     // One channel, the gray samples.
    record.addBigEndian(0_u16)
    record.addBigEndian(3_u32)
    record.addBytes("8BIMnorm")
    record.addBigEndian(0xFF00_0000_u32)
    const MaskSize  = 18 + 1 + 1 + 8 + 1 + 8_u32
    const BlockSize = 12 + 6_u32
    record.addBigEndian(4 + MaskSize + 4 + 4 + BlockSize)
    record.addBigEndian(MaskSize)
    for _ in 4
    {
        record.addBigEndian(0_u32)
    }

    record.addBytes([255_u8, 16, 15, 51])
    record.addBigEndian(cast #bit(u64, 2.5_f64))
    record.addNative(102_u8)
    record.addBigEndian(cast #bit(u64, 7.25_f64))
    record.addBigEndian(0_u32)     // Blending ranges.
    record.addBigEndian(0_u32)     // Name.
    record.addBytes("8BIMlfx2")
    record.addBigEndian(6_u32)
    record.addBytes([0_u8, 0, 0, 0, 0, 16])
    record.addBytes([0_u8, 0, 77])     // Raw samples.
    section.addBigEndian(cast(u32, record.count()))
    section.addBytes(nnBytes(record.toSlice()))

    var reader = open(document(1, 8, 1, [], [9_u8], 1, nnBytes(section.toSlice())))
    let state  = ref reader.info.frames[1].layerState
    Swag.require(state.hasEffects and state.isMaskAdjusted and state.maskOutside == 1)
    Swag.require(state.maskDensity == 51.0 / 255 and state.maskFeather == 2.5)
    Swag.require(state.vectorMaskDensity == 102.0 / 255 and state.vectorMaskFeather == 7.25)

    let layer = expect reader.read(1)
    Swag.require(layer.pixelColor(0, 0).r == 77 and layer.metadata.count == 1)
    Swag.require(layer.metadata[0].isTag("lfx2") and Slice.equals(layer.metadata[0].toSlice(), [0_u8, 0, 0, 0, 0, 16]))
}
