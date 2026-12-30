#global #[Swag.StrictSafety]
#global private

using Swag, Core

// Builds a one-row document whose planes hold big-endian words.
func wordDocument(mode: u16, resources, layerSection: [..] const u8, planes: [..] const u16, channels: u16)->ConcatBuffer
{
    var result: #returntype
    result.addBytes("8BPS")
    result.addBigEndian(1_u16)
    result.addBytes([0_u8, 0, 0, 0, 0, 0])
    result.addBigEndian(channels)
    result.addBigEndian(1_u32)
    result.addBigEndian(cast(u32, planes.count / channels))
    result.addBigEndian(16_u16)
    result.addBigEndian(mode)
    result.addBigEndian(0_u32)
    result.addBigEndian(cast(u32, resources.count))
    result.addBytes(resources)
    result.addBigEndian(cast(u32, layerSection.count))
    result.addBytes(layerSection)
    result.addBigEndian(0_u16)
    for word in planes
    {
        result.addBigEndian(word)
    }

    return result
}

func requirePixel(image: *const Image, x, y: s32, red, green, blue: u8)
{
    let color = image.pixelColor(x, y)
    Swag.require(Math.abs(cast(s32, color.r) - red) <= 1 and
                 Math.abs(cast(s32, color.g) - green) <= 1 and
                 Math.abs(cast(s32, color.b) - blue) <= 1)
}

// Layers and masks keep their own rectangle, and carry the rules of the document.
#test
{
    var reader = expect ImageReader.load(getTestFixturePath("layers-masks.psd"))
    let frames = ref reader.info.frames
    Swag.require(frames.count == 9 and frames[0].pixelFormat == .RGB8 and frames[8].name == "Alpha 1")

    let base = ref frames[1]
    Swag.require(base.kind == .Layer and base.name == "base" and base.layerState.blend == .Normal)
    Swag.require(base.layerState.opacity == 1 and not base.layerState.isHidden and not base.layerState.hasEffects)

    for index in [2, 3]
    {
        let state = ref frames[index].layerState
        Swag.require(frames[index].layer == frames[2].layer and frames[index].name == "masked")
        Swag.require(state.blend == .Multiply and
                     state.isHidden and
                     state.isMaskDisabled and
                     state.maskOutside == 1)
        Swag.require(state.opacity == 128.0 / 255 and state.fillOpacity == 1 and not state.isMaskJoined)
    }

    let mask = ref frames[3]
    Swag.require(mask.kind == .Mask and mask.pixelFormat == .Gray8)
    Swag.require(mask.x == -1 and mask.y == 3 and mask.width == 5 and mask.height == 4)
    let image = expect reader.read(3)
    for y in 4
    {
        for x in 5
        {
            Swag.require(image.pixelColor(x, y).r == (y * 5 + x) * 13)
        }
    }
}

// A vector mask adds a second mask frame, and adjustments that are not applied are told.
#test
{
    var reader = expect ImageReader.load(getTestFixturePath("layers-masks.psd"))
    let layer  = ref reader.info.frames[4]
    let joined = ref reader.info.frames[5]
    let user   = ref reader.info.frames[6]
    let state  = ref layer.layerState
    Swag.require(layer.kind == .Layer and joined.kind == .Mask and user.kind == .Mask)
    Swag.require(state.blend == .LinearDodge and
                 state.isClipped and
                 state.hasEffects and
                 state.fillOpacity == 51.0 / 255)
    Swag.require(state.isMaskJoined and state.isMaskAdjusted and state.maskOutside == 0)
    Swag.require(joined.x == 2 and joined.y == 1 and joined.width == 6 and joined.height == 3)
    Swag.require(joined.layerState.isMaskJoined and joined.layerState.maskOutside == 0)
    Swag.require(user.x == 1 and user.y == 0 and user.width == 3 and user.height == 7)
    Swag.require(not user.layerState.isMaskJoined and user.layerState.maskOutside == 1)
    let first  = expect reader.read(5)
    let second = expect reader.read(6)
    Swag.require(first.pixelColor(5, 2).r == 17 * 14 and second.pixelColor(2, 6).r == 20 * 12)

    // A mask without pixels has no frame, and its layer still tells what it does.
    let last = ref reader.info.frames[7]
    Swag.require(last.kind == .Layer and last.layerState.blend == .Unknown)
    Swag.require(last.layerState.isMaskAdjusted and last.layerState.maskOutside == 0)
}

// Little CMS gives these colors for the three encodings of a profile's lookup table.
#test
{
    let word = expect Image.load(getTestFixturePath("composite-cmyk-lut16.psd"))
    requirePixel(ref word, 0, 0, 249, 249, 249)
    requirePixel(ref word, 7, 3, 159, 143, 73)
    requirePixel(ref word, 12, 8, 172, 119, 120)
    requirePixel(ref word, 3, 10, 117, 50, 14)

    let byte = expect Image.load(getTestFixturePath("composite-cmyk-lut8.psd"))
    requirePixel(ref byte, 7, 3, 158, 143, 73)
    requirePixel(ref byte, 23, 11, 111, 63, 157)
    requirePixel(ref byte, 20, 1, 44, 164, 189)

    let staged = expect Image.load(getTestFixturePath("composite-cmyk-lutab.psd"))
    Swag.require(staged.pixelFormat == .RGB16)
    requirePixel(ref staged, 0, 0, 228, 253, 255)
    requirePixel(ref staged, 12, 8, 175, 128, 145)
    requirePixel(ref staged, 3, 10, 137, 70, 41)
}

// A damaged profile leaves the plain conversion: paper stays white.
#test
{
    var bytes = expect File.readAllBytes(getTestFixturePath("composite-cmyk-lut16.psd"))

    // The signature of the lookup table is the only text of its kind.
    for index in bytes.count - 4 where Slice.equals(bytes.toSlice()[index until index + 4], Slice.asBytes("mft2")[0 until 4])
    {
        bytes[index] = 'x'
    }

    let image = expect Image.decode("damaged.psd", bytes.toSlice())
    requirePixel(ref image, 0, 0, 255, 255, 255)
}

// Deeper documents mark their merged transparency with a block, whatever their layer count.
#test
{
    var section: ConcatBuffer
    section.addBigEndian(0_u32)     // No 8-bit layers.
    section.addBigEndian(0_u32)     // Global mask.
    section.addBytes("8BIMMt16")
    section.addBigEndian(0_u32)
    let marked = nnBytes(section.toSlice())

    // Colors of 0x4000 and 0xFFFF, half covered over white.
    const Gray: [4] u16 = [0x9FFF, 0xFFFF, 0x8000, 0x8000]
    let gray = expect Image.decode("gray.psd", nnBytes(wordDocument(1, "", marked, Gray, 2).toSlice()))
    Swag.require(gray.pixelFormat == .GrayAlpha16)
    let samples = pixelValues!{u16}(gray.pixels.toSlice())
    Swag.require(samples[0] == 0x4000 and samples[1] == 0x8000 and samples[2] == 0xFFFF)

    // Without the block, an unnamed plane is alpha and its colors stay as stored.
    let plain = expect Image.decode("plain.psd", nnBytes(wordDocument(1, "", "", Gray, 2).toSlice()))
    Swag.require(pixelValues!{u16}(plain.pixels.toSlice())[0] == 0x9FFF)

    // A named plane is a selection, which does not cut the picture.
    var names: ConcatBuffer
    names.addBytes("8BIM")
    names.addBigEndian(1006_u16)
    names.addBigEndian(0_u16)
    names.addBigEndian(8_u32)
    names.addNative(7_u8)
    names.addBytes("Alpha 1")
    let named = expect Image.decode("named.psd", nnBytes(wordDocument(1, nnBytes(names.toSlice()), "", Gray, 2).toSlice()))
    Swag.require(named.pixelFormat == .Gray16)
}
