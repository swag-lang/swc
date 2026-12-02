//! Format: Interlaced packed 12-bit sensor data in legacy Olympus ORF files.
//! Role: Builds a calibrated half-resolution Bayer preview when the camera stores only a thumbnail.

#global namespace Raw

using Core, Core.Errors

internal func isOrfInterlacedSensor(reader: const *Reader, root: const *Directory)->bool fail
{
    return root.exifDirectory and
           root.stripOffsets and
           root.stripLengths and
           try reader.scalar(root.compression) == 1 and
           try reader.scalar(root.bitsPerSample) == 12 and
           try reader.scalar(root.photometric) == 2 and
           try reader.scalar(root.samplesPerPixel) == 1
}

private func readOrfCalibration(reader: const *Reader, exif, note: DngSensorIfd, layout: *DngSensorPreview) fail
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

private func readOrfInterlacedRows(reader: const *Reader, root: const *Directory, layout: *DngSensorPreview) fail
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

internal func inspectOrfSensorPreview(bytes: const [..] u8, directory, orientation: u32)->DngSensorPreview fail
{
    var reader     = Reader{bytes, littleEndian: bytes[0] == 'I'}
    let root       = try reader.readDirectory(directory)
    let exifOffset = try reader.scalar(root.exifDirectory)
    let exifRoot   = try reader.readDirectory(exifOffset)
    let exif       = try DngSensorIfd.open(&reader, exifOffset)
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
       Memory.compare(bytes.buffer + field.offset, Signature.buffer, Signature.count)
    {
        fail UnsupportedFormatError{"ORF sensor preview needs a legacy Olympus maker note"}
    }

    let note = try DngSensorIfd.open(&reader, cast(u32, field.offset + 8))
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
    try readOrfCalibration(&reader, exif, note, &layout)
    try readOrfInterlacedRows(&reader, &root, &layout)
    return layout
}
