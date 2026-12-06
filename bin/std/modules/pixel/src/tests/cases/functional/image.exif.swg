#global if #command == Swag.CompilerCommand.Test
#global private

using Core

func exifNumber(bytes: *Array!{u8}, at, value, size: u64, little: bool)
{
    for index in size
    {
        let shift = little ? index * 8 : (size - 1 - index) * 8
        bytes[at + index] = cast(u8, ((value >> shift) & 255))
    }
}

func exifEntry(bytes: *Array!{u8}, at: u64, tag, kind, count, value: u64, little: bool)
{
    exifNumber(bytes, at, tag, 2, little)
    exifNumber(bytes, at + 2, kind, 2, little)
    exifNumber(bytes, at + 4, count, 4, little)
    exifNumber(bytes, at + 8, value, kind == 3 and count == 1 ? 2 : 4, little)
}

func exifFixture(little: bool)->Array!{u8}
{
    var result: #returntype
    result.resize(124)
    result[0] = little ? 'I'_u8 : 'M'_u8
    result[1] = result[0]
    exifNumber(ref result, 2, 42, 2, little)
    exifNumber(ref result, 4, 8, 4, little)
    exifNumber(ref result, 8, 3, 2, little)
    exifEntry(ref result, 10, 0x010F, 2, 6, 50, little)
    exifEntry(ref result, 22, 0x0112, 3, 1, 6, little)
    exifEntry(ref result, 34, 0x8769, 4, 1, 64, little)
    for byte, index in "Camera"
    {
        result[50 + index] = byte
    }

    exifNumber(ref result, 64, 3, 2, little)
    exifEntry(ref result, 66, 0x829A, 5, 1, 108, little)
    exifEntry(ref result, 78, 0x9204, 10, 1, 116, little)
    exifEntry(ref result, 90, 0x8827, 3, 1, 400, little)
    exifNumber(ref result, 108, 1, 4, little)
    exifNumber(ref result, 112, 125, 4, little)
    exifNumber(ref result, 116, 0xFFFFFFFF, 4, little)
    exifNumber(ref result, 120, 3, 4, little)
    return result
}

// Inline and offset fields, nested directories, and signed fractions agree in both byte orders.
#test
{
    for little in [true, false]
    {
        var bytes      = exifFixture(little)
        let properties = expect Exif.decode(bytes.toSlice())
        bytes.clear()
        Swag.require(properties.count == 5)
        Swag.require(properties[0].name() == "Make" and properties[0].value == "Camera")
        Swag.require(properties[1].name() == "Orientation" and properties[1].value == "6")
        Swag.require(properties[2].directory == .Photo and properties[2].value == "1/125")
        Swag.require(properties[3].value == "-1/3")
        Swag.require(properties[4].name() == "PhotographicSensitivity" and properties[4].value == "400")
    }
}

// Every truncated prefix is rejected, including a payload ending inside a rational.
#test
{
    let bytes = exifFixture(true)
    for length in bytes.count
    {
        var errorOutcome: Swag.Error
        discard catch Exif.decode(bytes.toSlice()[until length]) into errorOutcome
        let error = errorOutcome.value()
        Swag.require(error != null)
    }
}

// Malformed pointers and huge counts cannot escape the record or recurse indefinitely.
#test
{
    var bytes = exifFixture(true)
    exifNumber(ref bytes, 42, 8, 4, true)
    var cycleOutcome: Swag.Error
    discard catch Exif.decode(bytes.toSlice()) into cycleOutcome
    let cycle = cycleOutcome.value()
    Swag.require(cycle != null)
    exifNumber(ref bytes, 42, 64, 4, true)
    exifNumber(ref bytes, 18, 0xFFFFFFFF, 4, true)
    var offsetOutcome: Swag.Error
    discard catch Exif.decode(bytes.toSlice()) into offsetOutcome
    let offset = offsetOutcome.value()
    Swag.require(offset != null)
    exifNumber(ref bytes, 18, 50, 4, true)
    exifNumber(ref bytes, 14, 0xFFFFFFFF, 4, true)
    var countOutcome: Swag.Error
    discard catch Exif.decode(bytes.toSlice()) into countOutcome
    let count = countOutcome.value()
    Swag.require(count != null)
}

// GPS tags keep their own namespace, and a zero denominator remains readable without division.
#test
{
    var bytes = exifFixture(false)
    exifNumber(ref bytes, 34, 0x8825, 2, false)
    exifNumber(ref bytes, 66, 2, 2, false)
    exifNumber(ref bytes, 112, 0, 4, false)
    let properties = expect Exif.decode(bytes.toSlice())
    Swag.require(properties[2].directory == .Gps)
    Swag.require(properties[2].name() == "GPSLatitude" and properties[2].value == "1/0")
}
