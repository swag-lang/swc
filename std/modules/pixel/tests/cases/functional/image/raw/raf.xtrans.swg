#global #[Swag.StrictSafety]
#global private

using Swag, Core, Core.Errors

const XTransWidth        = 792_u32
const XTransHeight       = 12_u32
const XTransTiffOffset   = 216_u64
const XTransSensorOffset = 728_u64

// The synthetic mosaic stored in the 'xtrans-lossless.raf' fixture.
func xtransSample(x, y: u32)->u16
{
    let spike = x * y % 211 == 17 ? 9000_u32 : 0_u32
    return cast(u16, (1024 + x * 7 + y * 31 + ((x * x * 13 + y * 97) & 63) + spike) & 0x3FFF)
}

// Declares the storage of the samples that end `file`.
func describeXTransSamples(file: *Array!{u8}, bits: u32)
{
    let fields = file.toSlice()[XTransTiffOffset + 28 + 8 until file.count]
    Slice.storeAt(fields, 2 * 12, cast(u32, bits))
    Slice.storeAt(fields, 4 * 12, cast(u32, cast(u32, file.count - XTransSensorOffset)))

    // The header stores the length of the whole sensor section in big-endian order.
    let length = cast(u32, file.count - XTransTiffOffset)
    for i in 4_u32
    {
        file[104 + i] = cast(u8, (length >> (24 - 8 * i)) & 255)
    }
}

// Replaces the compressed sensor of `file` with packed samples of `bits` bits.
func packXTransFile(file: [..] const u8, bits: u32)->Array!{u8}
{
    var result: #returntype
    result.add(file[until XTransSensorOffset])
    if bits == 14
    {
        var samples: Array!{u16}
        for index in XTransWidth * XTransHeight
        {
            samples.add(xtransSample(index % XTransWidth, index / XTransWidth))
        }

        let packed = packRafWords(samples.toSlice())
        result.add(packed.toSlice())
    }
    else
    {
        for pair in XTransWidth * XTransHeight / 2
        {
            let y     = pair * 2 / XTransWidth
            let x     = pair * 2 % XTransWidth
            let left  = xtransSample(x, y) & 4095
            let right = xtransSample(x + 1, y) & 4095
            result.add(cast(u8, left & 255))
            result.add(cast(u8, (left >> 8) | ((right & 15) << 4)))
            result.add(cast(u8, right >> 4))
        }
    }

    describeXTransSamples(ref result, bits)
    return #move result
}

func requireXTransSamples(sensor: *const Raw.FujifilmSensor, mask: u16)
{
    Swag.require(sensor.samples.count == XTransWidth * XTransHeight)
    for sample, index in sensor.samples
    {
        let position = cast(u32, index)
        Swag.require(sample == xtransSample(position % XTransWidth, position / XTransWidth) & mask)
    }
}

#test
{
    let file   = expect File.readAllBytes(getTestFixturePath("xtrans-lossless.raf"))
    let sensor = expect Raw.decodeFujifilmSensor(file.toSlice(), {})
    Swag.require(sensor.width == XTransWidth and
                 sensor.height == XTransHeight and
                 sensor.bits == 14 and
                 sensor.orientation == 1)
    Swag.require(sensor.cropX == 2 and sensor.cropY == 1 and sensor.cropWidth == 780 and sensor.cropHeight == 9)
    Swag.require(sensor.black[0, 0] == 1024 and
                 sensor.black[5, 5] == 1024 and
                 sensor.whiteBalance == [589, 302, 517])
    Swag.require(sensor.cfa[0, 2] == 0 and
                 sensor.cfa[0, 5] == 2 and
                 sensor.cfa[2, 0] == 2 and
                 sensor.cfa[5, 5] == 1)
    requireXTransSamples(ref sensor, 0x3FFF)

    let described = expect Raw.decodeFujifilmSensor(file.toSlice(), {decodePixels: false})
    Swag.require(described.width == XTransWidth and described.samples.isEmpty())

    for bits in [12_u32, 14]
    {
        let packed   = packXTransFile(file.toSlice(), bits)
        let unpacked = expect Raw.decodeFujifilmSensor(packed.toSlice(), {})
        Swag.require(unpacked.bits == bits)
        requireXTransSamples(ref unpacked, cast(u16, (1_u32 << bits) - 1))
    }
}

#test
{
    // The file has no JPEG, so its mosaic is developed at one third of the crop.
    let fileName = getTestFixturePath("xtrans-lossless.raf")
    let preview  = expect Raw.loadPreview(fileName)
    Swag.require(preview.format == .Developed and preview.orientation == 1)
    Swag.require(preview.image.width == 260 and preview.image.height == 3)
    let reduced = expect Raw.loadPreview(fileName, rasterSide: 100)
    Swag.require(reduced.format == .Developed and reduced.image.width == 130 and reduced.image.height == 2)

    // A mosaic at the camera's neutral response develops to a rising gray ramp.
    let sensor = expect Raw.loadFujifilmSensor(fileName)
    var gray   = expect File.readAllBytes(fileName)
    gray.resize(XTransSensorOffset)
    var samples: Array!{u16}
    for y in XTransHeight
    {
        for x in XTransWidth
        {
            let gain = sensor.whiteBalance[sensor.cfa[y % 6, x % 6]]
            samples.add(cast(u16, 1024 + (100 + x * 12) * 302 / gain))
        }
    }

    let packed = packRafWords(samples.toSlice())
    gray.add(packed.toSlice())
    describeXTransSamples(ref gray, 14)
    let image = expect Image.decode("gray.raf", gray.toSlice())
    let start = image.pixels.toSlice()[cast(u64, image.rowStride) until image.pixels.count]
    var last: u8
    for x in cast(u64, image.width)
    {
        let red   = start[x * 3]
        let green = start[x * 3 + 1]
        let blue  = start[x * 3 + 2]
        Swag.require(Math.max(red, green, blue) - Math.min(red, green, blue) <= 6)
        Swag.require(green >= last)
        last = green
    }

    Swag.require(last > 180)
}

#test
{
    let source = expect File.readAllBytes(getTestFixturePath("xtrans-lossless.raf"))

    // The signature, precision, height, strip count and first strip length disagree with the sensor fields.
    for offset in [0_u64, 4, 6, 13, 17]
    {
        var damaged = source
        damaged[XTransSensorOffset + offset] ^= 0x40
        discard catch Raw.decodeFujifilmSensor(damaged.toSlice(), {}) as error
        {
            Swag.require(error is InvalidFormatError)
            continue
        }

        Swag.require(false)
    }

    // Lossy storage and unknown arrangements are refused by name.
    for offset in [XTransSensorOffset + 2, XTransSensorOffset + 3, 148 + 4 + 24 + 4]
    {
        var changed = source
        changed[offset] = changed[offset] ? 0_u8 : 2_u8
        discard catch Raw.decodeFujifilmSensor(changed.toSlice(), {}) as error
        {
            Swag.require(error is UnsupportedFormatError)
            continue
        }

        Swag.require(false)
    }

    // A strip without enough input fails instead of repeating its last samples.
    var short = source
    short[XTransSensorOffset + 16 + 2] = 1
    discard catch Raw.decodeFujifilmSensor(short.toSlice(), {}) as error
    {
        Swag.require(error is InvalidFormatError)
        return
    }

    Swag.require(false)
}
