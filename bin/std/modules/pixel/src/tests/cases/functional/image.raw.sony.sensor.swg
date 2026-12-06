#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func sonySensorField(writer: *ByteStream, tag, kind: u16, count, value: u32)
{
    writer.writeLittleEndian(tag)
    writer.writeLittleEndian(kind)
    writer.writeLittleEndian(count)
    writer.writeLittleEndian(value)
}

func sonySensorFixture(pixels: [..] const u8, compression = 32767_u32, model = "ILCE-7M3\0")->Array!{u8}
{
    const RootOffset    = 8_u32
    const MakeOffset    = RootOffset + 2 + 22 * 12 + 4
    const Make          = "SONY\0"
    const ModelOffset   = MakeOffset + 6
    const CurveOffset   = ModelOffset + 10
    const BlackOffset   = CurveOffset + 8
    const BalanceOffset = BlackOffset + 8
    const OriginOffset  = BalanceOffset + 8
    const SizeOffset    = OriginOffset + 8
    const PixelOffset   = SizeOffset + 8
    let height = cast(u32, pixels.count / (compression == 1 ? 64 : 32))

    var result: #returntype
    var writer = ByteStream.openWrite(ref result)
    writer.writeBytes(cast([..] const u8, "II"))
    writer.writeLittleEndian(42_u16)
    writer.writeLittleEndian(RootOffset)
    writer.writeLittleEndian(22_u16)
    sonySensorField(ref writer, 254, 4, 1, 0)
    sonySensorField(ref writer, 256, 4, 1, 32)
    sonySensorField(ref writer, 257, 4, 1, height)
    sonySensorField(ref writer, 258, 3, 1, 14)
    sonySensorField(ref writer, 259, 3, 1, compression)
    sonySensorField(ref writer, 262, 3, 1, 32803)
    sonySensorField(ref writer, 271, 2, Make.count, MakeOffset)
    sonySensorField(ref writer, 272, 2, cast(u32, model.count), ModelOffset)
    sonySensorField(ref writer, 273, 4, 1, PixelOffset)
    sonySensorField(ref writer, 274, 3, 1, 6)
    sonySensorField(ref writer, 277, 3, 1, 1)
    sonySensorField(ref writer, 278, 4, 1, height)
    sonySensorField(ref writer, 279, 4, 1, cast(u32, pixels.count))
    sonySensorField(ref writer, 284, 3, 1, 1)
    sonySensorField(ref writer, 33421, 3, 2, 0x0002_0002)
    sonySensorField(ref writer, 33422, 1, 4, 0x0201_0100)
    sonySensorField(ref writer, 0x7010, 3, 4, CurveOffset)
    sonySensorField(ref writer, 0x7310, 3, 4, BlackOffset)
    sonySensorField(ref writer, 0x7313, 8, 4, BalanceOffset)
    sonySensorField(ref writer, 50717, 3, 1, 16_383)
    sonySensorField(ref writer, 50719, 4, 2, OriginOffset)
    sonySensorField(ref writer, 50720, 4, 2, SizeOffset)
    writer.writeLittleEndian(0_u32)
    writer.writeBytes(cast([..] const u8, Make))
    writer.writeLittleEndian(0_u8)
    writer.writeBytes(cast([..] const u8, model))
    for 10 - model.count
    {
        writer.writeLittleEndian(0_u8)
    }

    for knot in [64_u16, 128, 256, 512]
    {
        writer.writeLittleEndian(knot << 2)
    }

    for value in [512_u16, 300, 100, 400, 2272, 1024, 1024, 1800]
    {
        writer.writeLittleEndian(value)
    }

    writer.writeLittleEndian(1_u32)
    writer.writeLittleEndian(height > 2 ? 1_u32 : 0_u32)
    writer.writeLittleEndian(30_u32)
    writer.writeLittleEndian(height > 2 ? height - 2 : height)
    writer.writeBytes(pixels)
    return #move result
}

// Two rows with alternating parity packets, each holding two extrema and
// fourteen residuals. The first row includes residuals above the sample limit.
const SonyPackedFixture: [64] u8 = [
    0x2C, 0x41, 0x81, 0xC7, 0xC0, 0x29, 0x28, 0x20,
    0xB4, 0x04, 0x46, 0xC4, 0x80, 0xFA, 0x30, 0x5B,
    0xFF, 0x67, 0x3B, 0xFC, 0xFF, 0xFF, 0xFF, 0xFF,
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
    0x3F, 0x00, 0xC0, 0x03, 0x60, 0x60, 0x48, 0x30,
    0x1E, 0x92, 0x0A, 0x66, 0xE3, 0x09, 0x91, 0x4E,
    0xFF, 0xA1, 0xCF, 0x5C, 0xFE, 0xBD, 0xA8, 0x35,
    0xAE, 0x87, 0x5E, 0x20, 0x71, 0x1F, 0x77, 0x9E]

#test
{
    const Samples: [64] u16 = [
        144, 60064, 96, 60064, 5824, 60064, 128, 60064,
        176, 60064, 256, 60064, 7360, 60064, 160, 60064,
        384, 60064, 544, 60064, 192, 60064, 1856, 60064,
        1280, 60064, 5568, 60064, 4160, 60064, 2176, 55360,
        0, 14432, 0, 14112, 6, 10912, 12, 10912,
        18, 12256, 24, 10976, 30, 13344, 36, 10560,
        42, 10784, 48, 12512, 54, 10592, 60, 10848,
        68, 14368, 80, 13728, 92, 11488, 188, 13088]
    var fixture = sonySensorFixture(SonyPackedFixture)
    let actual  = expect Raw.decodeSonySensor(fixture.toSlice(), {})
    Swag.require(actual.width == 32 and actual.height == 2 and actual.bits == 14)
    Swag.require(actual.orientation == 6 and actual.samples.count == 64)
    Swag.require(actual.cfa[0] == 0 and actual.cfa[1] == 1 and actual.cfa[2] == 1 and actual.cfa[3] == 2)
    Swag.require(Memory.compare(actual.samples.storage(), Samples.buffer, #sizeof(Samples)) == 0)

    let name = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-sony-mosaic-%.ARW", Guid128.random()))
    defer discard catch File.delete(name)
    expect File.writeAllBytes(name, fixture.toSlice())
    let metadata = expect Raw.loadSonySensor(name, {decodePixels: false})
    Swag.require(metadata.width == 32 and
                 metadata.height == 2 and
                 metadata.orientation == 6 and
                 metadata.samples.count == 0)
    let loaded = expect Raw.loadSonySensor(name)
    Swag.require(loaded.samples.count == 64)
    Swag.require(Memory.compare(loaded.samples.storage(), Samples.buffer, #sizeof(Samples)) == 0)

    var error: Swag.Error
    discard catch Raw.loadSonySensor(name, {maxInputBytes: fixture.count - 1}) into error
    Swag.require(error.value() is UnsupportedFormatError)
    discard catch Raw.decodeSonySensor(fixture.toSlice(), {maxDecodedBytes: 127}) into error
    Swag.require(error.value() is UnsupportedFormatError)
    discard catch Raw.decodeSonySensor(fixture.toSlice()[0 until fixture.count - 1], {}) into error
    Swag.require(error.value() is InvalidFormatError)

    // Set the first packet's minimum index equal to its maximum index.
    fixture[fixture.count - 64 + 3] |= 0x3C
    fixture[fixture.count - 64 + 3] &= 0xFB
    discard catch Raw.decodeSonySensor(fixture.toSlice(), {}) into error
    Swag.require(error.value() is InvalidFormatError)
}

#test
{
    // The asymmetric crop exercises odd Bayer phases and a final partial region.
    var packed: Array!{u8}
    for 3
    {
        packed.add(SonyPackedFixture)
    }

    let fixture = sonySensorFixture(packed.toSlice())
    let name    = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-sony-preview-%.ARW", Guid128.random()))
    defer discard catch File.delete(name)
    expect File.writeAllBytes(name, fixture.toSlice())

    let full = expect Raw.loadPreview(name)
    Swag.require(full.format == .Developed and full.orientation == 6 and full.encodedBytes == packed.count)
    Swag.require(full.image.width == 15 and full.image.height == 2)
    for side in [4_u32, 6]
    {
        let small = expect Raw.loadPreview(name, {maxDecodedBytes: 64}, rasterSide: side)
        let step  = 15_u32 / side
        Swag.require(small.image.width == cast(s32, (15 + step - 1) / step) and small.image.height == 1)
        Swag.require(small.orientation == 6 and small.format == .Developed)
        for column in cast(u32, small.image.width)
        {
            let start = column * step
            let x     = start + Math.min(step, 15 - start) / 2

            // The chosen cell is in the lower row, at the beginning of bottom-up image storage.
            let color = full.image.pixels.storage() + x * 3
            Swag.require(Memory.compare(small.image.pixels.storage() + column * 3, color, 3) == 0)
        }
    }

    let small   = expect Raw.loadPreview(name, rasterSide: 6)
    let pixels  = small.image.pixels.toSlice()
    var received: u32
    let count   = ref received
    let preview = func|count, pixels|(image: *Image, orientation: u32)
    {
        deref count += 1
        Swag.require(image.width == 8 and image.height == 1 and orientation == 6)
        Swag.require(Memory.compare(image.pixels.storage(), pixels.buffer, pixels.count) == 0)
    }

    let final = expect Raw.loadPreviewWithProgress(name, {side: 6, minFullPixels: 30, onReady: preview})
    Swag.require(received == 1 and final.image.width == 15 and final.image.height == 2)
    Swag.require(Memory.compare(final.image.pixels.storage(), full.image.pixels.storage(), full.image.byteCount) == 0)

    let metadata = expect Raw.loadPreview(name, {decodePixels: false}, rasterSide: 6)
    Swag.require(metadata.image.width == 8 and metadata.image.height == 1 and metadata.orientation == 6)
    Swag.require(metadata.image.pixels.isEmpty())
}

#test
{
    var samples: [64] u16
    for ref sample, index in samples
    {
        deref sample = cast(u16, index * 257)
    }

    let words   = Swag.makeSlice(cast([*] const u8, samples.buffer), #sizeof(samples))
    let fixture = sonySensorFixture(words, 1)
    let sensor  = expect Raw.decodeSonySensor(fixture.toSlice(), {})
    Swag.require(sensor.width == 32 and sensor.height == 2 and sensor.bits == 14)
    Swag.require(sensor.orientation == 6 and sensor.samples.count == 64)
    Swag.require(Memory.compare(sensor.samples.storage(), samples.buffer, #sizeof(samples)) == 0)

    let name = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-sony-uncompressed-%.ARW", Guid128.random()))
    defer discard catch File.delete(name)
    expect File.writeAllBytes(name, fixture.toSlice())
    let preview = expect Raw.loadPreview(name, {maxDecodedBytes: 24}, rasterSide: 6)
    Swag.require(preview.image.width == 8 and preview.image.height == 1 and preview.orientation == 6)
    Swag.require(preview.encodedBytes == words.count and preview.format == .Developed)
}

#test
{
    var bigEndian: Array!{u8}
    var writer = ByteStream.openWrite(ref bigEndian)
    var samples:   [64] u16
    for ref sample, index in samples
    {
        deref sample = cast(u16, 17 + index * 257)
        writer.writeBigEndian(deref sample)
    }

    let fixture = sonySensorFixture(bigEndian.toSlice(), 1, "DSC-R1\0")
    let name    = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-sony-r1-%.SR2", Guid128.random()))
    defer discard catch File.delete(name)
    expect File.writeAllBytes(name, fixture.toSlice())
    let sensor = expect Raw.loadSonySensor(name)
    Swag.require(sensor.width == 32 and sensor.height == 2 and sensor.samples.count == 64)
    Swag.require(sensor.orientation == 6 and sensor.bits == 14)
    Swag.require(Memory.compare(sensor.samples.storage(), samples.buffer, #sizeof(samples)) == 0)
}
