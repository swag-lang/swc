#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func heSegment(writer: *ByteStream, marker: u16, payload: [..] const u8)
{
    writer.writeBigEndian(marker)
    writer.writeBigEndian(cast(u16, payload.count + 2))
    writer.writeBytes(payload)
}

func hePacket(writer: *ByteStream, groups: u32, nonzero: bool)
{
    let codeBytes = (groups + 1) / 2
    let header    = (1_u64 << 55) | (cast(u64, codeBytes) << 15) | (nonzero ? (1_u64 << 35) | 1_u64 : 0_u64)
    for index in 7
    {
        writer.writeLittleEndian(cast(u8, (header >> ((6 - index) * 8)) & 255))
    }

    for index in codeBytes
    {
        writer.writeLittleEndian(nonzero and not index ? 0x10_u8 : 0_u8)
    }

    if nonzero
    {
        // One constant low-low value and two discarded coefficients beyond the band.
        writer.writeLittleEndian(0xB0_u8)
        writer.writeLittleEndian(0_u8)
    }
}

func heFlatFixture()->Array!{u8}
{
    const Vendor = "CONTACT_INTOPIX_"
    const Components: [12] u8 = [14, 0x11, 0x51, 14, 0x11, 0x51, 14, 0x11, 0, 14, 0x11, 0x51]
    const Transfer:   [13] u8 = [0x50, 0x88, 0x70, 0x83, 0xF0, 0x15, 0x23, 0xD1, 0x49, 0xCD, 0x3F, 0x7F, 0x07]
    var result:  Array!{u8}
    var picture: Array!{u8}
    var body:    Array!{u8}
    var pic = ByteStream.openWrite(ref picture)
    pic.writeBigEndian(0_u32)
    pic.writeBigEndian(0_u32)
    pic.writeBigEndian(64_u16)
    pic.writeBigEndian(4_u16)
    pic.writeBigEndian(0_u16)
    pic.writeBigEndian(1_u16)
    const Profile: [8] u8 = [4, 4, 8, 18, 0x44, 0x10, 0x51, 0x14]
    pic.writeBytes(Profile)
    pic.writeBytes(Transfer)

    var precinct = ByteStream.openWrite(ref body)
    hePacket(ref precinct, 10, true)
    for groups in [10_u32, 8, 10, 8, 8, 8, 8]
    {
        hePacket(ref precinct, groups, false)
    }

    var writer = ByteStream.openWrite(ref result)
    writer.writeBigEndian(0xFF10_u16)
    heSegment(ref writer, 0xFF50, cast([..] const u8, Vendor))
    let lengthField = result.count + 4
    heSegment(ref writer, 0xFF12, picture.toSlice())
    heSegment(ref writer, 0xFF13, Components)
    var weights: [50] u8
    heSegment(ref writer, 0xFF14, weights)
    writer.writeBigEndian(0xFF20_u16)
    writer.writeBigEndian(4_u16)
    writer.writeBigEndian(0_u16)
    writer.writeBigEndian(cast(u32, body.count) << 8)
    writer.writeBigEndian(0_u64)
    writer.writeBytes(body.toSlice())
    writer.writeBigEndian(0xFF11_u16)
    cast([*] u32, result.storage() + lengthField)[0] = Math.nativeToBigEndian(cast(u32, result.count))
    return #move result
}

#test
{
    var fixture = heFlatFixture()
    var mosaic: [256] u16
    expect Raw.decodeNikonHe(mosaic, fixture.toSlice(), 64, 4)

    // One coefficient of 1 in the lowest Y band lifts to 16 everywhere before the transfer curve.
    for sample in mosaic
    {
        Swag.require(sample == 2738)
    }

    var error: Swag.Error
    discard catch Raw.decodeNikonHe(mosaic, fixture.toSlice()[until fixture.count - 1], 64, 4) into error
    Swag.require(error.value() is InvalidFormatError)
    discard catch Raw.decodeNikonHe(mosaic, fixture.toSlice(), 66, 4) into error
    Swag.require(error.value() is InvalidFormatError)
    fixture[fixture.count - 1] = 0
    discard catch Raw.decodeNikonHe(mosaic, fixture.toSlice(), 64, 4) into error
    Swag.require(error.value() is InvalidFormatError)
}

func heTiffField(writer: *ByteStream, tag, kind: u16, count, value: u32)
{
    writer.writeBigEndian(tag)
    writer.writeBigEndian(kind)
    writer.writeBigEndian(count)
    writer.writeBigEndian(kind == 3 and count == 1 ? value << 16 : value)
}

// Nikon stores the HE/HE★ code little-endian inside a big-endian maker-note TIFF.
func heCalibratedNefFixture(validBalance = true)->Array!{u8}
{
    const Make          = "NIKON\0"
    const Model         = "NIKON Z6_3\0"
    const Control       = "0100STD\0"
    const RootOffset    = 8_u32
    const MakeOffset    = RootOffset + 2 + 5 * 12 + 4
    const ModelOffset   = MakeOffset + Make.count
    const RawIfd        = ModelOffset + Model.count + 1
    const ExifIfd       = RawIfd + 2 + 9 * 12 + 4
    const NoteOffset    = ExifIfd + 2 + 12 + 4
    const BalanceOffset = 8 + 2 + 6 * 12 + 4
    const ControlOffset = BalanceOffset + 32
    const BlackOffset   = ControlOffset + Control.count
    const CropOffset    = BlackOffset + 8
    const ProfileOffset = CropOffset + 8
    const NoteLength    = 10 + ProfileOffset + 12
    const StripOffset   = NoteOffset + NoteLength

    let strip  = heFlatFixture()
    var nef: Array!{u8}
    var writer = ByteStream.openWrite(ref nef)
    writer.writeBigEndian(0x4D4D_u16)
    writer.writeBigEndian(42_u16)
    writer.writeBigEndian(RootOffset)
    writer.writeBigEndian(5_u16)
    heTiffField(ref writer, 271, 2, Make.count, MakeOffset)
    heTiffField(ref writer, 272, 2, Model.count, ModelOffset)
    heTiffField(ref writer, 274, 3, 1, 6)
    heTiffField(ref writer, 330, 4, 1, RawIfd)
    heTiffField(ref writer, 34665, 4, 1, ExifIfd)
    writer.writeBigEndian(0_u32)
    writer.writeBytes(cast([..] const u8, Make))
    writer.writeBytes(cast([..] const u8, Model))
    writer.writeLittleEndian(0_u8)

    writer.writeBigEndian(9_u16)
    heTiffField(ref writer, 256, 4, 1, 64)
    heTiffField(ref writer, 257, 4, 1, 4)
    heTiffField(ref writer, 258, 3, 1, 14)
    heTiffField(ref writer, 259, 3, 1, 34713)
    heTiffField(ref writer, 262, 3, 1, 32803)
    heTiffField(ref writer, 273, 4, 1, StripOffset)
    heTiffField(ref writer, 279, 4, 1, cast(u32, strip.count))
    heTiffField(ref writer, 33421, 3, 2, 0x0002_0002)
    heTiffField(ref writer, 33422, 1, 4, 0x0001_0102)
    writer.writeBigEndian(0_u32)

    writer.writeBigEndian(1_u16)
    heTiffField(ref writer, 37500, 7, NoteLength, NoteOffset)
    writer.writeBigEndian(0_u32)
    const Signature: [10] u8 = ['N', 'i', 'k', 'o', 'n', 0, 2, 0, 0, 0]
    writer.writeBytes(Signature)
    writer.writeBigEndian(0x4D4D_u16)
    writer.writeBigEndian(42_u16)
    writer.writeBigEndian(8_u32)
    writer.writeBigEndian(6_u16)
    heTiffField(ref writer, 0x000C, 5, 4, BalanceOffset)
    heTiffField(ref writer, 0x001E, 3, 1, 1)
    heTiffField(ref writer, 0x0023, 7, Control.count, ControlOffset)
    heTiffField(ref writer, 0x003D, 3, 4, BlackOffset)
    heTiffField(ref writer, 0x0045, 3, 4, CropOffset)
    heTiffField(ref writer, 0x0051, 7, 12, ProfileOffset)
    writer.writeBigEndian(0_u32)
    writer.writeBigEndian(validBalance ? 1_u32 : 0_u32)
    for 7
    {
        writer.writeBigEndian(1_u32)
    }

    writer.writeBytes(cast([..] const u8, Control))
    for 4
    {
        writer.writeBigEndian(1008_u16)
    }

    for value in [2_u16, 0, 60, 4]
    {
        writer.writeBigEndian(value)
    }

    const Profile: [12] u8 = ['0', '1', '0', '2', 0, 0, 0, 0, 0, 0, 14, 0]
    writer.writeBytes(Profile)
    writer.writeBytes(strip.toSlice())
    return #move nef
}

#test
{
    let nef    = heCalibratedNefFixture()
    let sensor = expect Raw.decodeNikonSensor(nef.toSlice(), {})
    Swag.require(sensor.width == 64 and sensor.height == 4 and sensor.bits == 14)
    Swag.require(sensor.samples.count == 256)
    for value in sensor.samples
    {
        Swag.require(value == 2738)
    }
}

// A calibrated frame without rendered previews selects the camera crop and retains orientation.
#test
{
    let nef  = heCalibratedNefFixture()
    let name = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-nikon-preview-%.NEF", Guid128.random()))
    defer discard catch File.delete(name)
    expect File.writeAllBytes(name, nef.toSlice())
    let geometry = expect Raw.loadPreview(name, {decodePixels: false})
    Swag.require(geometry.format == .Developed and geometry.orientation == 6 and not geometry.image.pixels.count)
    Swag.require(geometry.image.width == 30 and geometry.image.height == 2)

    let preview = expect Raw.loadPreview(name, {maxPixels: 10, maxDecodedBytes: 512}, rasterSide: 8)
    Swag.require(preview.format == .Developed and preview.orientation == 6)
    Swag.require(preview.image.width == 10 and preview.image.height == 1 and preview.image.pixelFormat == .RGB8)
    for value in preview.image.pixels
    {
        Swag.require(value == 104)
    }

    var outcome: Swag.Error
    discard catch Raw.loadPreview(name, {maxPixels: 10, maxDecodedBytes: 511}, rasterSide: 8) into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
    let invalid = heCalibratedNefFixture(validBalance: false)
    discard catch Image.decode("preview.nef", invalid.toSlice()) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
}
