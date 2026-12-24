//! Role: Develops Nikon Bayer or small RAW previews when no rendered preview is stored.
//! Supported: Nikon Z6III HE/HE★ SDR, Nikon D6 packed, Nikon Z6 Huffman, Nikon D3/D3S/D4 Huffman, COOLPIX P1000 NRW, and Nikon D4S sRGB small NEF.

#global namespace Raw

using Swag, Core, Core.Errors

// Nikon Z6III D65 ColorMatrix and white level in Adobe DNG conversion of HE/HE★ captures.
// Evidence: https://github.com/lukaj99/ticoraw/blob/v0.2.0/docs/compat.md.
private const NikonZ6IiiD65 = Math.Matrix3x3{m: [[1.1206, -0.4879, -0.0745],
                                                 [-0.4286, 1.2847, 0.1654],
                                                 [-0.0941, 0.2251, 0.7374]]}
private const NikonZ6IiiWhite = 15_892_u32

// Nikon COOLPIX P1000 D65 color matrix and white level verified with LibRaw 0.21.4 and RawSpeed.
private const NikonP1000D65 = Math.Matrix3x3{m: [[1.4294, -0.1628, -0.0014],
                                                 [-0.6116, 1.0219, 0.1158],
                                                 [-0.1333, 0.1637, 0.5022]]}
private const NikonP1000White = 4_095_u32

// D65 matrices and saturation for Nikon Z6 and D6 from the RawSpeed camera calibration table.
private const NikonZ6D65 = Math.Matrix3x3{m: [[0.9943, -0.5323, -0.1198],
                                              [-0.3269, 1.3269, 0.2083],
                                              [-0.0839, 0.2259, 0.7557]]}
private const NikonD6D65 = Math.Matrix3x3{m: [[0.9028, -0.6321, -0.1013],
                                              [-0.3423, 1.4265, 0.1683],
                                              [-0.1035, 0.2217, 0.6928]]}
private const NikonClassicWhite14 = 15_520_u32
private const NikonClassicWhite12 = 3_880_u32

private struct NikonLegacyBayer
{
    width, height, cropWidth: u32
    bits, compression, white: u32
    xyzToCamera: Math.Matrix3x3
}

// Full-frame compressed modes in the RawSpeed camera calibration table.
// Matrix constants use Core's row-vector convention.
private func nikonLegacyBayer(model: string)->NikonLegacyBayer
{
    switch model
    {
    case "NIKON D3": return {4288, 2844, 4282, 14, 4, 15892,
                             Math.Matrix3x3{m: [[0.8139, -0.8747, -0.1925], [-0.2171, 1.6541, 0.2008], [-0.0663, 0.2295, 0.8093]]}}

    case "NIKON D3S": return {4288, 2844, 4286, 12, 3, 3880,
                              Math.Matrix3x3{m: [[0.8828, -0.4874, -0.0660], [-0.2406, 1.2603, 0.1509], [-0.0694, 0.2541, 0.7587]]}}

    case "NIKON D4": return {4992, 3292, 4940, 12, 3, 3880,
                             Math.Matrix3x3{m: [[0.8598, -0.5618, -0.1002], [-0.2848, 1.3606, 0.1773], [-0.0857, 0.2195, 0.7137]]}}
    }

    return {}
}

internal func hasNikonPreviewProfile(model: string)->bool
{
    return model == "NIKON Z6_3" or
           model == "COOLPIX P1000" or
           model == "NIKON D6" or
           model == "NIKON Z 6" or
           model == "NIKON D4S" or
           nikonLegacyBayer(model).width != 0
}

private func nikonNeutralComponent(balance: *const DngSensorField, index: u32)->f32 fail
{
    let offset      = balance.data + cast(u64, index) * 8
    let numerator   = balance.reader.read32(offset)
    let denominator = balance.reader.read32(offset + 4)
    if not numerator or not denominator
    {
        fail InvalidFormatError{"Nikon white balance has a zero numerator or denominator"}
    }

    let neutral = cast(f32, denominator) / cast(f32, numerator)
    if neutral < 0.001 or neutral > 4
    {
        fail InvalidFormatError{"Nikon white balance is out of range"}
    }

    return neutral
}

private func checkNikonSdr(note: *const DngSensorIfd) fail
{
    let space = try note.integer(0x001E)
    if space != 1 and space != 2
    {
        fail UnsupportedFormatError{"Nikon sensor preview needs an SDR camera mode"}
    }

    let pictureControl = try note.field(0x0023)
    if pictureControl.kind != 7 or not pictureControl.count or pictureControl.count > 4096
    {
        fail UnsupportedFormatError{"Nikon sensor preview needs the camera picture-control mode"}
    }

    const Hlg = "(HLG)"
    let controls = note.reader.bytes.buffer + pictureControl.data
    if pictureControl.count >= Hlg.count
    {
        for index in pictureControl.count - Hlg.count + 1
        {
            if Memory.compare(controls + index, Hlg.buffer, Hlg.count) == 0
            {
                fail UnsupportedFormatError{"Nikon HLG sensor previews are unsupported"}
            }
        }
    }
}

private func nikonPreviewMatrix(note: *const DngSensorIfd, xyzToCamera: Math.Matrix3x3, gain: f32)->Math.Matrix3x3 fail
{
    let balance = try note.field(0x000C)
    if balance.kind != 5 or
       balance.count != 4 or
       try balance.readNumber(2) != 1 or
       try balance.readNumber(3) != 1
    {
        fail UnsupportedFormatError{"Nikon sensor preview needs red and blue camera white balance"}
    }

    let neutral     = Math.Vector3{try nikonNeutralComponent(ref balance, 0), 1.0, try nikonNeutralComponent(ref balance, 1)}
    let cameraToXyz = try adaptDngColorMatrixToD50(xyzToCamera, neutral)
    return cameraXyzToSrgb(cameraToXyz, gain)
}

private func readNikonCropAndBlack(note: *const DngSensorIfd, layout: *DngSensorPreview, white, blackShift: u32) fail
{
    let crop   = try note.field(0x0045)
    let blacks = try note.field(0x003D)
    if crop.kind != 3 or crop.count != 4 or blacks.kind != 3 or blacks.count != 4
    {
        fail UnsupportedFormatError{"Nikon sensor preview needs a camera crop and four black levels"}
    }

    let x = try crop.readInteger(0)
    let y = try crop.readInteger(1)
    let w = try crop.readInteger(2)
    let h = try crop.readInteger(3)
    if w < 2 or
       h < 2 or
       w & 1 or
       h & 1 or
       x > layout.rawWidth or
       y > layout.rawHeight or
       w > layout.rawWidth - x or
       h > layout.rawHeight - y
    {
        fail InvalidFormatError{"Nikon Bayer crop exceeds the sensor or has odd dimensions"}
    }

    layout.cropX  = x
    layout.cropY  = y
    layout.width  = w / 2
    layout.height = h / 2
    let phase = (x & 1) | ((y & 1) << 1)
    layout.channels = [phase, phase ^ 1, phase ^ 2, phase ^ 3]
    var highest: u32
    for index in 4_u32
    {
        let black = try blacks.readInteger(index ^ phase) >> blackShift
        if black >= white
        {
            fail InvalidFormatError{"Nikon black level meets or exceeds the white level"}
        }

        layout.black[index] = cast(f32, black)
        highest = Math.max(highest, black)
    }

    layout.inverseRange = 1.0 / cast(f32, white - highest)
}

private func readNikonP1000PreviewCalibration(note: *const DngSensorIfd, layout: *DngSensorPreview) fail
{
    const Signature = "NRW 0104"
    let values  = try note.field(0x0014)
    let profile = note.reader.bytes.buffer + values.data
    if values.kind != 7 or
       values.count < 34 or
       Memory.compare(profile, Signature.buffer, Signature.count)
    {
        fail UnsupportedFormatError{"Nikon P1000 sensor preview needs the NRW camera calibration block"}
    }

    let black = Tiff.rd16(profile + 0x20, true)
    if black >= NikonP1000White
    {
        fail InvalidFormatError{"Nikon black level meets or exceeds the white level"}
    }

    // Both LibRaw and RawSpeed identify the entire stored mosaic as the P1000 active area.
    layout.width    = layout.rawWidth / 2
    layout.height   = layout.rawHeight / 2
    layout.channels = [0, 1, 2, 3]
    for index in 4
    {
        layout.black[index] = cast(f32, black)
    }

    layout.inverseRange = 1.0 / cast(f32, NikonP1000White - black)
    layout.toSrgb       = try nikonPreviewMatrix(note, NikonP1000D65, 1.0)
}

internal func nikonCaptureOrientation(capture: [..] const u8, inherited: u32)->u32 fail
{
    // Nikon Capture edits can rotate the embedded JPEG and retain an unrotated Bayer strip.
    const CaptureId: [16] u8 = [0x40, 0xA9, 0x86, 0x7A, 0x1B, 0xE9, 0xD2, 0x11, 0xA9, 0x0A, 0, 0xAA, 0, 0xB1, 0xC1, 0xB7]
    if capture.count < 22 or
       capture.count > 1_048_576 or
       Memory.compare(capture.buffer, CaptureId.buffer, CaptureId.count) or
       Tiff.rd16(capture.buffer + 16, true) != 2
    {
        fail UnsupportedFormatError{"Nikon sensor preview needs a supported Capture edit record"}
    }

    var rotation, flipped: bool
    var degrees: u32
    var cursor = 22_u64
    while capture.count - cursor >= 22 and (not rotation or not flipped)
    {
        let record = capture.buffer + cursor
        let kind   = Tiff.rd32(record, true)
        let size   = Tiff.rd32(record + 18, true)
        cursor += 22
        if size < 4 or size - 4 > capture.count - cursor
        {
            fail InvalidFormatError{"Nikon Capture edit extends past its record"}
        }

        switch kind
        {
        case 0x76A43206:
            if size != 5 or flipped
            {
                fail InvalidFormatError{"Nikon Capture flip record is invalid"}
            }

            if capture[cursor]
            {
                fail UnsupportedFormatError{"Nikon sensor preview cannot apply a Capture flip"}
            }

            flipped = true

        case 0x76A43207:
            if size != 6 or rotation
            {
                fail InvalidFormatError{"Nikon Capture rotation record is invalid"}
            }

            degrees  = Tiff.rd16(capture.buffer + cursor, true)
            rotation = true
        }

        cursor += size - 4
    }

    if not rotation or not flipped or (degrees and inherited != 1)
    {
        fail UnsupportedFormatError{"Nikon sensor preview cannot resolve its Capture orientation"}
    }

    switch degrees
    {
    case 0:   return inherited
    case 90:  return 6
    case 180: return 3
    case 270: return 8
    }

    fail UnsupportedFormatError{"Nikon Capture rotation is not a quarter turn"}
}

private func readNikonLegacyCalibration(note: *const DngSensorIfd, layout: *DngSensorPreview, profile: NikonLegacyBayer) fail
{
    let crop = try note.field(0x001B)
    if crop.kind != 3 or
       crop.count != 7 or
       try crop.readInteger(0) or
       try crop.readInteger(1) != layout.rawWidth or
       try crop.readInteger(2) != layout.rawHeight or
       try crop.readInteger(3) != layout.rawWidth or
       try crop.readInteger(4) != layout.rawHeight or
       try crop.readInteger(5) or
       try crop.readInteger(6)
    {
        fail UnsupportedFormatError{"Nikon sensor preview needs the full recorded frame"}
    }

    let capture = try note.field(0x0E01)
    if capture.count
    {
        if capture.kind != 7
        {
            fail UnsupportedFormatError{"Nikon Capture edits need a binary record"}
        }

        let bytes = note.reader.bytes[capture.data until capture.data + capture.count]
        layout.orientation = try nikonCaptureOrientation(bytes, layout.orientation)
    }

    layout.cropX        = 2
    layout.width        = profile.cropWidth / 2
    layout.height       = layout.rawHeight / 2
    layout.channels     = [0, 1, 2, 3]
    layout.inverseRange = 1.0 / cast(f32, profile.white)
    layout.toSrgb       = try nikonPreviewMatrix(note, profile.xyzToCamera, 1.0)
}

private func inspectNikonPreview(reader: *Reader, root: *const Directory, model: string, encoded: *u64)->DngSensorPreview fail
{
    if not hasNikonPreviewProfile(model)
    {
        fail UnsupportedFormatError{"Nikon sensor preview has no validated camera profile"}
    }

    var note = try readNikonMakerNote(reader, root)
    if not note.bytes.count
    {
        fail UnsupportedFormatError{"Nikon sensor preview needs camera calibration metadata"}
    }

    let noteFields = try DngSensorIfd.open(ref note, note.read32(4))
    let he         = model == "NIKON Z6_3"
    let p1000      = model == "COOLPIX P1000"
    let d6         = model == "NIKON D6"
    let old        = nikonLegacyBayer(model)
    let directory  = try findNikonCfa(reader, root)
    let fields     = try DngSensorIfd.open(reader, directory)
    let cfa        = try readTiffBayerPattern(ref fields)
    let depth      = try fields.integer(258)
    let storage    = try fields.integer(259)
    if cfa[0] != 0 or cfa[1] != 1 or cfa[2] != 1 or cfa[3] != 2
    {
        fail UnsupportedFormatError{"Nikon sensor preview needs an RGGB Bayer mosaic"}
    }

    if p1000
    {
        if depth != 12 or storage != 1 or not reader.littleEndian
        {
            fail UnsupportedFormatError{"Nikon P1000 sensor preview needs word-packed NRW samples"}
        }
    }
    else
    {
        let mode       = try nikonCompressionKind(ref noteFields)
        let calibrated = old.width ? depth == old.bits and mode == old.compression :
                         he ? depth == 14 and (mode == 13 or mode == 14) :
                         d6 ? (depth == 12 and mode == 6) or (depth == 14 and mode == 10) :
                         depth == 14 and mode == 4
        if storage != 34713 or not calibrated
        {
            fail UnsupportedFormatError{"Nikon sensor preview has no calibration for this storage mode"}
        }
    }

    let width  = try fields.integer(256)
    let height = try fields.integer(257)
    let offset = try fields.integer(273)
    let size   = try fields.integer(279)
    if width < 64 or
       width > 65_535 or
       width & 1 or
       height < 2 or
       height > 65_535 or
       height & 1 or
       (he and (height & 3)) or
       offset < reader.headerBytes or
       not size or
       try fields.integer(278, height) < height
    {
        fail InvalidFormatError{"Nikon preview has invalid sensor geometry or strip storage"}
    }

    discard try reader.checkedRange(offset, size)
    if p1000 and (width != 4624 or height != 3470 or size != cast(u64, width) * height * 3 / 2)
    {
        fail UnsupportedFormatError{"Nikon P1000 sensor preview has no calibration for this geometry"}
    }

    if old.width ? width != old.width or height != old.height :
       (d6 and (width != 5584 or height != 3728)) or
       (not he and not p1000 and not d6 and (width != 6064 or height != 4040))
    {
        fail UnsupportedFormatError{"Nikon sensor preview has no calibration for this geometry"}
    }

    deref encoded = size

    var layout = DngSensorPreview{rawWidth: width, rawHeight: height, bits: 16, compression: 1,
                                  activeWidth: width, activeHeight: height, littleEndian: true,
                                  orientation: try reader.orientationOf(deref root)}
    if not layout.orientation
    {
        layout.orientation = 1
    }

    if p1000
    {
        try readNikonP1000PreviewCalibration(ref noteFields, ref layout)
    }
    else if old.width
    {
        try checkNikonSdr(ref noteFields)
        try readNikonLegacyCalibration(ref noteFields, ref layout, old)
    }
    else
    {
        let white  = he ? NikonZ6IiiWhite : depth == 12 ? NikonClassicWhite12 : NikonClassicWhite14
        let matrix = he ? NikonZ6IiiD65 : d6 ? NikonD6D65 : NikonZ6D65
        let gain   = he ? Math.exp2(0.25_f32) : 1.0_f32

        // The D6 writes black levels in 14-bit units even when storing 12-bit samples.
        try readNikonCropAndBlack(ref noteFields, ref layout, white, 14 - depth)
        try checkNikonSdr(ref noteFields)
        layout.toSrgb = try nikonPreviewMatrix(ref noteFields, matrix, gain)
    }

    return #move layout
}

internal func developNikonPreview(bytes: [..] const u8, options: DecodeOptions, rasterSide: u32, progress: SensorPreviewProgress)->Preview fail
{
    var reader = Reader{bytes: bytes}
    let root   = try reader.readExifRoot()
    let model  = try readTiffRawText(ref reader, root.model)
    if model == "NIKON D4S"
    {
        return try developNikonSmallRaw(ref reader, ref root, options, rasterSide, progress)
    }

    var encoded: u64
    var layout       = try inspectNikonPreview(ref reader, ref root, model, ref encoded)
    var probeOptions = options
    probeOptions.decodePixels = false
    var geometry = try decodeDngSensorPreview([], ref layout, probeOptions, rasterSide)
    if not options.decodePixels
    {
        return {image: #move geometry, orientation: layout.orientation, encodedBytes: encoded, format: .Developed}
    }

    // The RGB preview has its own pixel limit. The shared byte limit still bounds the full mosaic.
    var sampleOptions = options
    sampleOptions.maxPixels = 0
    let sensor  = try decodeNikonSensor(bytes, sampleOptions)
    let words   = sensor.samples.toSlice()
    let samples = Swag.makeSlice(cast([*] const u8, words.buffer), words.count * 2)
    layout.data.length = samples.count
    return {image: try decodeDngSensorPreview(samples, ref layout, options, rasterSide, progress),
            orientation: layout.orientation, encodedBytes: encoded, format: .Developed}
}
