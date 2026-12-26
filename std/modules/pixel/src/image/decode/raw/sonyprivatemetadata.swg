#global #[Swag.StrictSafety, Swag.NeverLocks]

//! Format: Calibration tags in Sony's scrambled SR2 metadata directory.

#global namespace Raw

using Swag, Core, Core.Errors

internal struct SonyCaptureCalibration
{
    black, gains: [4] u32
    white:        u32
}

internal func readSonyCalibrationValues(black, balance: DngSensorField, white: u32)->SonyCaptureCalibration fail
{
    if black.kind != 3 or
       black.count != 4 or
       (balance.kind != 3 and balance.kind != 8) or
       balance.count != 4 or
       not white
    {
        fail UnsupportedFormatError{"Sony preview needs black and white levels and camera white balance"}
    }

    var result = SonyCaptureCalibration{white: white}
    for index in 4_u32
    {
        let gain = balance.reader.read16(balance.data + cast(u64, index) * 2)
        if not gain or (balance.kind == 8 and gain > Swag.S16.Max)
        {
            fail UnsupportedFormatError{"Sony preview needs positive camera white balance gains"}
        }

        result.black[index] = try black.readInteger(index)
        result.gains[index] = gain
    }

    return result
}

private func readSonyPrivateField(fields: *const DngSensorIfd, tag: u32, base: u64)->DngSensorField fail
{
    let reader = fields.reader
    for index in fields.count
    {
        let at = fields.first + cast(u64, index) * 12
        if reader.read16(at) != tag
        {
            continue
        }

        let kind  = reader.read16(at + 2)
        let count = reader.read32(at + 4)
        if kind != 3 and kind != 8
        {
            fail UnsupportedFormatError{"Sony private calibration needs short values"}
        }

        let length = cast(u64, count) * 2
        var data   = at + 8
        if length > 4
        {
            let absolute = cast(u64, reader.read32(data))
            if absolute < base
            {
                fail InvalidFormatError{"Sony private calibration points outside its metadata block"}
            }

            data = absolute - base
        }

        discard try reader.checkedRange(data, length)
        return {reader, data, kind, count}
    }

    return {reader}
}

internal func readSonyPrivateCalibration(reader: *const Reader, root: *const Directory, r1: bool, fixedWhite: u32 = 0)->SonyCaptureCalibration fail
{
    let entry = root.dngPrivateData
    if not entry or reader.read16(entry + 2) != 1
    {
        fail UnsupportedFormatError{"Sony preview needs its SR2 private directory"}
    }

    let pointer = try reader.entryData(entry, 1)
    if pointer.count != 4
    {
        fail InvalidFormatError{"Sony SR2 private directory pointer has an invalid size"}
    }

    let settings = try DngSensorIfd.open(reader, reader.read32(pointer.offset))
    let start    = try settings.integer(0x7200)
    let length   = try settings.integer(0x7201)
    let key      = try settings.field(0x7221)
    if start < reader.headerBytes or length < 6 or key.kind != 7 or key.count != 4
    {
        fail InvalidFormatError{"Sony SR2 private block has invalid bounds or key"}
    }

    if length > 1024 * 1024
    {
        fail UnsupportedFormatError{"Sony SR2 private block exceeds the metadata size limit"}
    }

    let encrypted = try reader.checkedRange(start, length)
    let metadata  = descrambleSonyMetadata(encrypted, reader.read32(key.data))
    let plaintext = Reader{bytes: metadata.toSlice(), littleEndian: true, headerBytes: 0}
    let directory = try DngSensorIfd.open(ref plaintext, 0)
    let black     = try readSonyPrivateField(ref directory, r1 ? 0x7300 : 0x7310, start)
    let balance   = try readSonyPrivateField(ref directory, r1 ? 0x7303 : 0x7313, start)
    var white     = r1 ? 16_383_u32 : fixedWhite
    if not white
    {
        let levels = try readSonyPrivateField(ref directory, 0x787F, start)
        if levels.kind != 3 or levels.count != 3
        {
            fail UnsupportedFormatError{"Sony α7S preview needs its recorded white level"}
        }

        white = try levels.readInteger(0)
        if white != try levels.readInteger(1) or white != try levels.readInteger(2)
        {
            fail UnsupportedFormatError{"Sony α7S preview needs a shared white level"}
        }
    }

    return try readSonyCalibrationValues(black, balance, white)
}
