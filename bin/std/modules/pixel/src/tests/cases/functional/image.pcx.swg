#global if #command == Swag.CompilerCommand.Test

using Swag, Core

private func makePcxHeader(width, height, planeBytes, bits, planes: u8, encoding = 1_u8)->Array!{u8}
{
    var data: Array!{u8}
    data.resize(128)
    data[0]  = 10
    data[1]  = 5
    data[2]  = encoding
    data[3]  = bits
    data[4]  = 2
    data[6]  = 5
    data[8]  = width + 1
    data[10] = height + 4
    data[65] = planes
    data[66] = planeBytes
    data[68] = 1
    return data
}

private func requirePcxFailure(data: [..] const u8, options: DecodeOptions = {})
{
    var errorOutcome: Swag.Error
    catch { discard try Image.decode("invalid.pcx", data, options) } into errorOutcome
    Swag.require(errorOutcome.value() != null)
}

// Odd-width RGB rows respect the plane padding and can contain runs crossing a plane boundary.
#test
{
    var data = makePcxHeader(3, 2, 4, 8, 3)
    const Rows: [24] u8 = [
        10, 0xC2, 20, 7, 30, 40, 50, 6, 0xC1, 200, 0xC3, 60,
        1, 2, 3, 0xC2, 90, 8, 9, 66, 4, 5, 6, 77]
    data.add(Rows)

    Swag.require(Image.canLoad("UPPER.PCX"))
    let image = expect Image.decode("rgb.pcx", data.toSlice())
    Swag.require(image.width == 3 and image.height == 2 and image.pixelFormat == .RGB8)
    const Expected: [18] u8 = [
        1, 90, 4, 2, 8, 5, 3, 9, 6,
        10, 30, 200, 20, 40, 60, 20, 50, 60]
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)

    let probe = expect Image.decode("rgb.pcx", data.toSlice(), {decodePixels: false})
    Swag.require(probe.width == 3 and probe.height == 2 and probe.pixelFormat == .RGB8)
    Swag.require(not probe.isValid())
    requirePcxFailure(data.toSlice(), {maxPixels: 5})
    requirePcxFailure(data.toSlice(), {maxDecodedBytes: 17})
    requirePcxFailure(data.toSlice(), {maxInputBytes: 128})
}

// Colors come from the marked 256-entry trailer. The encoded scanline cannot consume it.
#test
{
    var data = makePcxHeader(2, 1, 2, 8, 1)
    const Row: [4] u8 = [0xC1, 201, 8, 12]
    data.add(Row)
    let palette = data.count
    data.resize(palette + 768)
    data[palette + 201 * 3]     = 17
    data[palette + 201 * 3 + 1] = 31
    data[palette + 201 * 3 + 2] = 127
    data[palette + 8 * 3]       = 50
    data[palette + 8 * 3 + 1]   = 80
    data[palette + 8 * 3 + 2]   = 190
    let image = expect Image.decode("indexed.pcx", data.toSlice())
    const Expected: [6] u8 = [17, 31, 127, 50, 80, 190]
    Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)

    data[130] = 0xC1
    requirePcxFailure(data.toSlice())
    data[130] = 8
    data[131] = 11
    requirePcxFailure(data.toSlice())
}

// Read MSB-first packed samples and assemble one-bit EGA planes in plane order.
#test
{
    var packed = makePcxHeader(3, 1, 2, 4, 1, encoding: 0)
    for i in 16
    {
        packed[16 + i * 3]     = cast(u8, i)
        packed[16 + i * 3 + 1] = cast(u8, i * 2)
        packed[16 + i * 3 + 2] = cast(u8, i * 3)
    }

    var planar = makePcxHeader(3, 1, 2, 1, 3, encoding: 0)
    Memory.copy(planar.storage() + 16, packed.storage() + 16, 48)
    const Packed: [2] u8 = [0x12, 0x70]
    const Planar: [6] u8 = [0xA0, 0, 0x60, 0, 0x20, 0]
    packed.add(Packed)
    planar.add(Planar)
    const Expected: [9] u8 = [1, 2, 3, 2, 4, 6, 7, 14, 21]
    for bytes in [packed.toSlice(), planar.toSlice()]
    {
        let image = expect Image.decode("legacy.pcx", bytes)
        Swag.require(image.pixelFormat == .RGB8)
        Swag.require(Memory.compare(image.pixels.storage(), Expected.buffer, Expected.count) == 0)
    }
}

// One-bit monochrome and eight-bit gray samples need no RGB expansion.
#test
{
    var mono = makePcxHeader(3, 1, 2, 1, 1, encoding: 0)
    const Mono: [2] u8 = [0xA0, 0]
    mono.add(Mono)
    let monochrome = expect Image.decode("mono.pcx", mono.toSlice())
    const MonoExpected: [3] u8 = [255, 0, 255]
    Swag.require(monochrome.pixelFormat == .Gray8)
    Swag.require(Memory.compare(monochrome.pixels.storage(), MonoExpected.buffer, MonoExpected.count) == 0)

    var gray = makePcxHeader(3, 1, 4, 8, 1, encoding: 0)
    gray[68] = 2
    const Gray: [4] u8 = [3, 137, 250, 0]
    gray.add(Gray)
    let grayscale = expect Image.decode("gray.pcx", gray.toSlice())
    Swag.require(grayscale.pixelFormat == .Gray8)
    Swag.require(Memory.compare(grayscale.pixels.storage(), Gray.buffer, 3) == 0)
}

// Reject zero runs, row overruns, truncated packets, and invalid geometry before writing.
#test
{
    var data = makePcxHeader(5, 1, 2, 1, 1)
    const Row: [2] u8 = [0xC2, 0]
    data.add(Row)
    data[128] = 0xC0
    requirePcxFailure(data.toSlice())
    data[128] = 0xC3
    requirePcxFailure(data.toSlice())
    data[128] = 31
    data[129] = 0xC1
    requirePcxFailure(data.toSlice())
    data[66] = 0
    requirePcxFailure(data.toSlice())
    data[66] = 2
    data[8]  = 1
    requirePcxFailure(data.toSlice())
    requirePcxFailure(data.toSlice()[0 until 127])
}
