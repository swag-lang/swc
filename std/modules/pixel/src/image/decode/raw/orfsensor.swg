#global #[Swag.StrictSafety]

//! Format: Predictive 12-bit and interlaced packed 12-bit sensor data in Olympus ORF files.
//! Role: Exposes native sensor mosaics and develops supported cameras when only a thumbnail is stored.

#global namespace Raw

using Swag, Core, Core.Errors

// Owns the native, undecorated Olympus Bayer mosaic.
public struct OlympusSensor
{
    public
    {
        width, height: s32
        bits:          u32
        orientation:   u32
        cfa:           [4] u8
        samples:       Array!{u16}
    }
}

// Loads Olympus ORF files using the camera's predictive 12-bit sensor stream.
// The TIFF tags on some modern cameras describe the decoded samples as 16-bit,
// while the strip itself uses Olympus's Huffman/predictor coding.
public func loadOlympusSensor(fileName: string, options: DecodeOptions = {})->OlympusSensor fail
{
    const Format: ImageFormat = {"Olympus sensor", ".orf"}
    if not Format.matches(fileName)
    {
        fail UnsupportedFormatError{"no matching Olympus sensor decoder"}
    }

    var file = try File.MappedFile.open(fileName)
    let size = try file.size()
    try checkInputSize(size, options)
    let region = try file.map(0, size)
    return try decodeOlympusSensor(region.bytes(), options)
}

private struct OlympusBitReader
{
    bytes: [..] const u8
    bit:   u64
}

private func readOlympusCfa(reader: *Reader, root: *const Directory)->[4] u8 fail
{
    let exifOffset = try reader.scalar(root.exifDirectory)
    if not exifOffset
    {
        fail UnsupportedFormatError{"Olympus sensor has no Exif CFA pattern"}
    }

    let exif    = try DngSensorIfd.open(reader, exifOffset)
    let pattern = try exif.field(0xA302)
    if pattern.kind != 7 or
       pattern.count != 8 or
       reader.bytes[pattern.data] != 2 or
       reader.bytes[pattern.data + 1] != 0 or
       reader.bytes[pattern.data + 2] != 2 or
       reader.bytes[pattern.data + 3] != 0
    {
        fail UnsupportedFormatError{"Olympus sensor needs a 2 by 2 Bayer CFA pattern"}
    }

    var cfa: [4] u8
    for phase in 4_u32
    {
        let color = reader.bytes[pattern.data + 4 + phase]
        if color > 2
        {
            fail InvalidFormatError{"Olympus CFA pattern has an invalid color index"}
        }

        cfa[phase] = color
    }

    return cfa
}

private func readOlympusBits(reader: *OlympusBitReader, count: u32)->u32 fail
{
    if count > 24 or reader.bit + count > cast(u64, reader.bytes.count) * 8
    {
        fail InvalidFormatError{"Olympus sensor bitstream is truncated"}
    }

    var value: u32
    for bitIndex in 0 until count
    {
        let at = reader.bit + bitIndex
        value = (value << 1) | ((reader.bytes[at >> 3] >> (7 - (at & 7))) & 1)
    }

    reader.bit += count
    return value
}

private func readOlympusHuffman(reader: *OlympusBitReader, table: [4096] const u16)->u32 fail
{
    var prefix: u32
    for index in 12_u32
    {
        let at = reader.bit + index

        // LibRaw's bit reader pads its final 12-bit lookup with zeroes at EOF;
        // the selected code still has to fit in the remaining input bits.
        prefix <<= 1
        if at < cast(u64, reader.bytes.count) * 8
        {
            prefix |= (reader.bytes[at >> 3] >> (7 - (at & 7))) & 1
        }
    }

    let entry = table[prefix]
    reader.bit += entry >> 8
    return entry & 255
}

private struct OlympusCarryState
{
    residual:   u32
    correction: s32
    count:      u32
}

#[Swag.Inline]
private func decodeOlympusParitySample(reader: *OlympusBitReader, table: [4096] const u16, state: *OlympusCarryState, rowLine, northLine: [..] u16, row, col: u32) fail
{
    let i     = state.count < 3 ? 2_u32 : 0_u32
    var nbits = 2 + i
    while cast(u16, state.residual) >> (nbits + i)
    {
        nbits += 1
    }

    let signBits = try readOlympusBits(reader, 3)
    let low      = signBits & 3
    let sign     = cast(s32, signBits << 29) >> 31
    var high     = try readOlympusHuffman(reader, table)
    if high == 12
    {
        high = try readOlympusBits(reader, 16 - nbits) >> 1
    }

    state.residual = (high << nbits) | try readOlympusBits(reader, nbits)
    let diff = (state.residual ^ cast(u32, sign)) + cast(u32, state.correction)
    state.correction = cast(s32, (cast(s32, diff) * 3 + state.correction) >> 5)
    state.count      = state.residual > 16 ? 0 : state.count + 1

    var predictor: s32
    if row < 2 and col < 2
    {
        predictor = 0
    }
    else if row < 2
    {
        predictor = rowLine[col - 2]
    }
    else if col < 2
    {
        predictor = northLine[col]
    }
    else
    {
        let west      = cast(s32, rowLine[col - 2])
        let north     = cast(s32, northLine[col])
        let northwest = cast(s32, northLine[col - 2])
        if (west < northwest and northwest < north) or (north < northwest and northwest < west)
        {
            predictor = Math.abs(west - northwest) > 32 or Math.abs(north - northwest) > 32 ? west + north - northwest : (west + north) >> 1
        }
        else
        {
            predictor = Math.abs(west - northwest) > Math.abs(north - northwest) ? west : north
        }
    }

    let sample = predictor + cast(s32, (diff << 2) | low)
    if sample < 0 or sample > 4095
    {
        fail InvalidFormatError{"Olympus sensor predictor exceeds twelve-bit range"}
    }

    rowLine[col] = cast(u16, sample)
}

private func decodeOlympusSensor(bytes: [..] const u8, options: DecodeOptions)->OlympusSensor fail
{
    try checkInputSize(bytes.count, options)
    if bytes.count < 8 or
       ((bytes[0] != 'I' or bytes[1] != 'I') and (bytes[0] != 'M' or bytes[1] != 'M'))
    {
        fail InvalidFormatError{"Olympus sensor has an invalid TIFF header"}
    }

    var reader = Reader{bytes: bytes, littleEndian: bytes[0] == 'I'}
    let magic  = reader.read16(2)
    if magic != 0x5352 and magic != 0x4F52
    {
        fail UnsupportedFormatError{"Olympus sensor needs an ORF container"}
    }

    let root = try reader.readDirectory(reader.read32(4))
    let make = try readTiffRawText(ref reader, root.make)
    if
        (not Utf8.startsWith(make, "OLYMP", .Latin1NoCase) and
         not Utf8.startsWith(make, "OM DIGITAL", .Latin1NoCase))
    {
        fail UnsupportedFormatError{"TIFF container has no supported Olympus sensor"}
    }

    let fields = try DngSensorIfd.open(ref reader, reader.read32(4))
    let width  = try fields.integer(256)
    let height = try fields.integer(257)
    if width < 2 or height < 2 or width > Swag.S32.Max / 2 or height > Swag.S32.Max
    {
        fail InvalidFormatError{"Olympus sensor dimensions are out of range"}
    }

    if try fields.integer(258) != 16 or
       try fields.integer(259) != 1 or
       try fields.integer(262) != 1 or
       try fields.integer(277, 1) != 1 or
       try fields.integer(284, 1) != 1
    {
        fail UnsupportedFormatError{"Olympus sensor needs its 16-bit-tagged predictive Bayer strip"}
    }

    let pixelWidth  = cast(s32, width)
    let pixelHeight = cast(s32, height)
    try options.checkImage(pixelWidth, pixelHeight, .Gray16)
    let cfa         = try readOlympusCfa(ref reader, ref root)
    let orientation = try reader.orientationOf(root)
    var result      = OlympusSensor{width: pixelWidth, height: pixelHeight, bits: 12, orientation: orientation ? orientation : 1, cfa: cfa}

    let offsets = try fields.field(273)
    let lengths = try fields.field(279)
    if offsets.count != 1 or lengths.count != 1
    {
        fail UnsupportedFormatError{"Olympus predictive sensor requires one strip"}
    }

    let offset = try offsets.readInteger(0)
    let length = try lengths.readInteger(0)
    if offset < reader.headerBytes or length < 8
    {
        fail InvalidFormatError{"Olympus sensor strip has an invalid range"}
    }

    let source = try reader.checkedRange(offset, length)
    if not options.decodePixels
    {
        return #move result
    }

    let count = cast(u64, width) * height
    result.samples.reserve(count)
    result.samples.resizeUninitialized(count)
    let target = result.samples.toSlice()
    var table: [4096] u16
    table[0] = 0x0C0C
    var entry = 0_u32
    for n in 0_u32 until 13
    {
        let i = 12 - n
        for 2048_u32 >> i
        {
            entry        += 1
            table[entry] = cast(u16, ((i + 1) << 8) | i)
        }
    }

    var bits = OlympusBitReader{bytes: source, bit: 56}
    for row in height
    {
        let rowLine   = target[cast(u64, row) * width until cast(u64, row + 1) * width]
        let northLine = row >= 2 ? target[cast(u64, row - 2) * width until cast(u64, row - 1) * width] : target
        var carryEven = OlympusCarryState{}
        var carryOdd  = OlympusCarryState{}
        for pair in width >> 1
        {
            let evenCol = pair * 2
            try decodeOlympusParitySample(ref bits, table, ref carryEven, rowLine, northLine, row, evenCol)
            let oddCol = evenCol + 1
            try decodeOlympusParitySample(ref bits, table, ref carryOdd, rowLine, northLine, row, oddCol)
        }

        if width & 1
        {
            let tailCol = width - 1
            try decodeOlympusParitySample(ref bits, table, ref carryEven, rowLine, northLine, row, tailCol)
        }
    }

    return #move result
}

internal func isOrfInterlacedSensor(reader: *const Reader, root: *const Directory)->bool fail
{
    return root.exifDirectory and
           root.stripOffsets and
           root.stripLengths and
           try reader.scalar(root.compression) == 1 and
           try reader.scalar(root.bitsPerSample) == 12 and
           try reader.scalar(root.photometric) == 2 and
           try reader.scalar(root.samplesPerPixel) == 1
}

private func readOrfCalibration(reader: *const Reader, exif, note: DngSensorIfd, layout: *DngSensorPreview) fail
{
    let mosaic = try exif.field(0xA302)
    let matrix = try note.field(0x1011)
    let blacks = try note.field(0x1012)
    let red    = try note.field(0x1017)
    let blue   = try note.field(0x1018)
    if mosaic.kind != 7 or
       mosaic.count != 8 or
       reader.read16(mosaic.data) != 2 or
       reader.read16(mosaic.data + 2) != 2 or
       matrix.kind != 3 or
       matrix.count != 9 or
       blacks.kind != 3 or
       blacks.count != 4 or
       red.kind != 3 or
       not red.count or
       blue.kind != 3 or
       not blue.count
    {
        fail UnsupportedFormatError{"ORF sensor preview needs RGB Bayer calibration"}
    }

    var redPhase, bluePhase, greenCount: u32
    var white = 4095_u32
    for phase in 4_u32
    {
        let color = reader.bytes[mosaic.data + 4 + phase]
        switch color
        {
        case 0:
            redPhase = phase + 1

        case 1:
            if greenCount < 2
            {
                layout.channels[1 + greenCount] = phase
            }

            greenCount += 1

        case 2:
            bluePhase = phase + 1
        }

        let black = try blacks.readInteger(phase)
        if black >= 4095
        {
            fail InvalidFormatError{"ORF black level exceeds the twelve-bit sample range"}
        }

        layout.black[phase] = cast(f32, black)
        white = Math.min(white, 4095 - black)
    }

    if greenCount != 2 or not redPhase or not bluePhase or (redPhase - 1) ^ (bluePhase - 1) != 3
    {
        fail UnsupportedFormatError{"ORF sensor preview needs a diagonal RGB Bayer pattern"}
    }

    layout.channels[0]  = redPhase - 1
    layout.channels[3]  = bluePhase - 1
    layout.inverseRange = 1.0 / cast(f32, white)

    const Scale = 1.0_f32 / 256
    let balance = [cast(f32, try red.readInteger(0)) * Scale, 1.0_f32, cast(f32, try blue.readInteger(0)) * Scale]
    if balance[0] <= 0 or balance[0] > 16 or balance[2] <= 0 or balance[2] > 16
    {
        fail InvalidFormatError{"ORF white balance exceeds the preview range"}
    }

    for channel in 3_u32
    {
        for input in 3_u32
        {
            let at = matrix.data + cast(u64, channel * 3 + input) * 2
            let coefficient = cast(s16, reader.read16(at))
            if coefficient < -4096 or coefficient > 4096
            {
                fail InvalidFormatError{"ORF color matrix exceeds the preview range"}
            }

            layout.toSrgb.m[input, channel] = cast(f32, coefficient) * Scale * balance[input]
        }
    }

    if Math.abs(layout.toSrgb.determinant()) < 0.00001
    {
        fail InvalidFormatError{"ORF color matrix is singular"}
    }
}

private func readOrfInterlacedRows(reader: *const Reader, root: *const Directory, layout: *DngSensorPreview) fail
{
    let rows    = try reader.scalar(root.rowsPerStrip)
    let offsets = try reader.values(root.stripOffsets)
    let lengths = try reader.values(root.stripLengths)
    if not rows or offsets.count != lengths.count
    {
        fail InvalidFormatError{"ORF sensor strips have inconsistent TIFF fields"}
    }

    let rowBytes   = cast(u64, layout.rawWidth) * 3 / 2
    let evenRows   = (layout.rawHeight + 1) / 2
    let oddRows    = layout.rawHeight / 2
    let evenStrips = (evenRows - 1) / rows + 1
    let oddStrips  = (oddRows - 1) / rows + 1
    if offsets.count != evenStrips + oddStrips
    {
        fail UnsupportedFormatError{"ORF sensor does not have two interlaced strip groups"}
    }

    let first  = cast(u64, reader.valueAt(offsets, 0))
    let second = first + ((evenRows * rowBytes + 2047) & ~2047_u64)
    if first < reader.headerBytes or second > Swag.U32.Max
    {
        fail InvalidFormatError{"ORF sensor strips exceed the TIFF offset range"}
    }

    layout.strips.resize(layout.rawHeight)
    layout.stripRows = 1
    for parity in 2_u32
    {
        let group       = parity ? evenStrips : 0_u32
        let groupRows   = parity ? oddRows : evenRows
        let groupStrips = parity ? oddStrips : evenStrips
        let origin      = parity ? second : first
        for stripe in groupStrips
        {
            let start  = stripe * rows
            let count  = Math.min(rows, groupRows - start)
            let offset = origin + start * rowBytes
            let length = count * rowBytes
            if reader.valueAt(offsets, group + stripe) != offset or
               reader.valueAt(lengths, group + stripe) != length or
               offset + length > Swag.U32.Max
            {
                fail UnsupportedFormatError{"ORF sensor strips do not match the interlaced packed layout"}
            }

            discard try reader.checkedRange(offset, length)
            layout.stripBytes += length
            for index in count
            {
                layout.strips[(start + index) * 2 + parity] = cast(u32, offset + index * rowBytes)
            }
        }
    }
}

internal func inspectOrfSensorPreview(bytes: [..] const u8, directory, orientation: u32)->DngSensorPreview fail
{
    var reader     = Reader{bytes, littleEndian: bytes[0] == 'I'}
    let root       = try reader.readDirectory(directory)
    let exifOffset = try reader.scalar(root.exifDirectory)
    let exifRoot   = try reader.readDirectory(exifOffset)
    let exif       = try DngSensorIfd.open(ref reader, exifOffset)
    if try exif.integer(0xA001) != 1
    {
        fail UnsupportedFormatError{"ORF sensor preview needs an sRGB camera profile"}
    }

    if not exifRoot.makerNote or reader.read16(exifRoot.makerNote + 2) != 7
    {
        fail UnsupportedFormatError{"ORF sensor preview needs an Olympus maker note"}
    }

    let field = try reader.entryData(exifRoot.makerNote, 1)
    const Signature: [6] u8 = ['O', 'L', 'Y', 'M', 'P', 0]
    if field.count < 14 or
       field.offset + 8 > Swag.U32.Max or
       not Slice.equals(bytes[field.offset until field.offset + Signature.count], Signature)
    {
        fail UnsupportedFormatError{"ORF sensor preview needs a legacy Olympus maker note"}
    }

    let note = try DngSensorIfd.open(ref reader, cast(u32, field.offset + 8))
    if cast(u64, note.count) * 12 > field.count - 14
    {
        fail InvalidFormatError{"ORF sensor maker note directory exceeds its declared bounds"}
    }

    var layout = DngSensorPreview{bits: 12, compression: 1, orientation: orientation}
    layout.rawWidth  = try reader.scalar(root.width)
    layout.rawHeight = try reader.scalar(root.height)
    let width  = try note.integer(0x102E)
    let height = try note.integer(0x102F)
    if width < 2 or
       height < 2 or
       width & 1 or
       height & 1 or
       layout.rawWidth & 1 or
       width > layout.rawWidth or
       height > layout.rawHeight or
       layout.rawWidth > 16_384 or
       layout.rawHeight > 16_384
    {
        fail UnsupportedFormatError{"ORF sensor dimensions are outside the Bayer preview range"}
    }

    // Center the maker-note dimensions on complete Bayer cells.
    layout.cropX  = (layout.rawWidth - width) / 4 * 2
    layout.cropY  = (layout.rawHeight - height) / 4 * 2
    layout.width  = width / 2
    layout.height = height / 2
    try readOrfCalibration(ref reader, exif, note, ref layout)
    try readOrfInterlacedRows(ref reader, ref root, ref layout)
    return layout
}
