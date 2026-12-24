//! Format: Calibrated Sony Bayer previews when no rendered image is stored.
//! Role: Uses the recorded crop and sensor calibration to render Bayer samples to sRGB.

#global namespace Raw

using Swag, Core, Core.Errors

// D65 XYZ-to-camera matrix for the ILCE-7M3, stored by columns for Math.Matrix3x3.
private const SonyA7IiiD65 = Math.Matrix3x3{m: [[0.7374, -0.5435, -0.1006],
                                                [-0.2389, 1.3162, 0.1795],
                                                [-0.0551, 0.2519, 0.6552]]}

// D65 XYZ-to-camera matrix for the ZV-E1.
private const SonyZvE1D65 = Math.Matrix3x3{m: [[0.6912, -0.4470, -0.0398],
                                               [-0.2127, 1.2175, 0.1478],
                                               [-0.0469, 0.2587, 0.6492]]}

// D65 XYZ-to-camera matrix for the ILCE-7RM3.
private const SonyA7rIiiD65 = Math.Matrix3x3{m: [[0.6640, -0.5238, -0.0993],
                                                 [-0.1847, 1.3010, 0.1673],
                                                 [-0.0503, 0.2474, 0.6527]]}

// D65 XYZ-to-camera matrix for the DSLR-A330.
private const SonyA330D65 = Math.Matrix3x3{m: [[0.9847, -0.8485, -0.0714],
                                               [-0.3091, 1.6346, 0.0595],
                                               [-0.0929, 0.2225, 0.7103]]}

// D65 XYZ-to-camera profiles for the Sony α7S and DSC-R1.
private const SonyA7sD65 = Math.Matrix3x3{m: [[0.5838, -0.3497, -0.0748],
                                              [-0.1430, 1.1477, 0.1885],
                                              [-0.0246, 0.2297, 0.5778]]}
private const SonyR1D65 = Math.Matrix3x3{m: [[0.8512, -0.8042, -0.1821],
                                             [-0.2641, 1.5670, 0.2117],
                                             [-0.0694, 0.2526, 0.7414]]}

internal func hasSonyPreviewProfile(reader: *const Reader, root: *const Directory)->bool fail
{
    if not try isSonyArw(reader, root)
    {
        return false
    }

    let model = try readTiffRawText(reader, root.model)
    return model == "ILCE-7M3" or
           model == "ILCE-7RM3" or
           model == "ZV-E1" or
           model == "ILCE-7S" or
           model == "DSC-R1" or
           model == "DSLR-A330"
}

private func applySonyPreviewCalibration(layout: *DngSensorPreview, profile: *const SonyCaptureCalibration, phase: u32, xyzToCamera: Math.Matrix3x3) fail
{
    let white = profile.white
    if white >= 1_u32 << 14
    {
        fail InvalidFormatError{"Sony ARW white level exceeds the calibrated sample range"}
    }

    var highest: u32
    for index in 4_u32
    {
        let level = profile.black[index ^ phase]
        if level >= white
        {
            fail InvalidFormatError{"Sony ARW black level meets or exceeds the white level"}
        }

        layout.black[index] = cast(f32, level)
        highest = Math.max(highest, level)
    }

    layout.inverseRange = 1.0 / cast(f32, white - highest)

    let red   = profile.gains[layout.channels[0] ^ phase]
    let green = profile.gains[layout.channels[1] ^ phase]
    let blue  = profile.gains[layout.channels[3] ^ phase]
    if green != profile.gains[layout.channels[2] ^ phase]
    {
        fail UnsupportedFormatError{"Sony ARW preview needs matching green gains"}
    }

    let neutral = Math.Vector3{cast(f32, green) / cast(f32, red), 1.0, cast(f32, green) / cast(f32, blue)}
    if Math.min(neutral.x, neutral.z) < 0.001 or Math.max(neutral.x, neutral.z) > 4.0
    {
        fail InvalidFormatError{"Sony ARW white balance is out of range"}
    }

    let cameraToXyz = try adaptDngColorMatrixToD50(xyzToCamera, neutral)
    layout.toSrgb = cameraXyzToSrgb(cameraToXyz, 1.0)
}

private func inspectSonyPreview(reader: *const Reader, sensor: *const SonySensorLayout, xyzToCamera: Math.Matrix3x3)->DngSensorPreview fail
{
    if sensor.cfa[0] != 0 or sensor.cfa[1] != 1 or sensor.cfa[2] != 1 or sensor.cfa[3] != 2
    {
        fail UnsupportedFormatError{"Sony sensor preview needs the camera's RGGB sample order"}
    }

    let fields = try DngSensorIfd.open(reader, sensor.directory)
    let origin = try fields.field(50719)
    let size   = try fields.field(50720)
    if origin.kind != 4 or origin.count != 2 or size.kind != 4 or size.count != 2
    {
        fail UnsupportedFormatError{"Sony ARW preview needs recorded crop coordinates"}
    }

    let x      = try origin.readInteger(0)
    let y      = try origin.readInteger(1)
    let width  = try size.readInteger(0)
    let height = try size.readInteger(1)
    if x > sensor.width or y > sensor.height or width > sensor.width - x or height > sensor.height - y
    {
        fail InvalidFormatError{"Sony ARW crop exceeds the sensor"}
    }

    if width < 2 or height < 2 or width & 1 or height & 1
    {
        fail UnsupportedFormatError{"Sony ARW preview needs an even crop at least two samples across"}
    }

    let phase  = (x & 1) | ((y & 1) << 1)
    var result = DngSensorPreview{rawWidth: sensor.width, rawHeight: sensor.height, bits: 16, compression: 1,
                                  width: width / 2, height: height / 2, cropX: x, cropY: y,
                                  orientation: sensor.orientation, littleEndian: true,
                                  channels: [phase, phase ^ 1, phase ^ 2, phase ^ 3]}
    let black   = try fields.field(0x7310)
    let balance = try fields.field(0x7313)
    let white   = try fields.integer(50717)
    let profile = try readSonyCalibrationValues(black, balance, white)
    try applySonyPreviewCalibration(ref result, ref profile, phase, xyzToCamera)
    return #move result
}

private func inspectSonyLegacyPreview(reader: *const Reader, root: *const Directory, sensor: *const SonySensorLayout, r1: bool)->DngSensorPreview fail
{
    let border = r1 ? 60_u32 : 32_u32
    if sensor.width < border + 2 or
       sensor.height < 2 or
       (sensor.width | sensor.height) & 1 or
       sensor.uncompressed != r1 or
       sensor.tiles.ranges.count or
       sensor.classic or
       sensor.srf
    {
        fail UnsupportedFormatError{"Sony sensor storage differs from its calibrated preview profile"}
    }

    let pattern: [4] u8 = r1 ? [1_u8, 0, 2, 1] : [0_u8, 1, 1, 2]
    for index in 4
    {
        if sensor.cfa[index] != pattern[index]
        {
            fail UnsupportedFormatError{"Sony sensor preview needs the camera's CFA order"}
        }
    }

    let channels: [4] u32 = r1 ? [1_u32, 0, 3, 2] : [0_u32, 1, 2, 3]
    var layout = DngSensorPreview{rawWidth: sensor.width, rawHeight: sensor.height, bits: 16, compression: 1,
                                  width: (sensor.width - border) / 2, height: sensor.height / 2,
                                  orientation: sensor.orientation, littleEndian: not r1, channels}
    let profile = try readSonyPrivateCalibration(reader, root, r1)
    let matrix  = r1 ? SonyR1D65 : SonyA7sD65
    try applySonyPreviewCalibration(ref layout, ref profile, 0, matrix)
    return #move layout
}

private func inspectSonyA330Preview(reader: *const Reader, root: *const Directory, sensor: *const SonySensorLayout)->DngSensorPreview fail
{
    if not sensor.classic or
       sensor.width != 3880 or
       sensor.height != 2608 or
       sensor.cfa[0] != 0 or
       sensor.cfa[1] != 1 or
       sensor.cfa[2] != 1 or
       sensor.cfa[3] != 2
    {
        fail UnsupportedFormatError{"Sony A330 sensor differs from its calibrated preview profile"}
    }

    // The camera profile excludes two right-edge samples and eight encoded border rows.
    var result = DngSensorPreview{rawWidth: sensor.width, rawHeight: sensor.height, bits: 16, compression: 1,
                                  width: 1939, height: 1300, orientation: sensor.orientation, littleEndian: true,
                                  channels: [0_u32, 1, 2, 3]}
    let profile = try readSonyPrivateCalibration(reader, root, false, 4095)
    try applySonyPreviewCalibration(ref result, ref profile, 0, SonyA330D65)
    return #move result
}

private func sonyPreviewSampleCount(width, height: u32, maxDecodedBytes: u64)->u64 fail
{
    let count = cast(u64, width) * height
    if maxDecodedBytes and count > maxDecodedBytes / 2
    {
        fail UnsupportedFormatError{"Sony ARW sensor samples exceed the decoded byte limit"}
    }

    return count
}

private func renderSonyPreview(bytes: [..] const u8, sensor: *const SonySensorLayout, crop: *const DngSensorPreview, options: DecodeOptions, step: u32)->Image fail
{
    var layout = deref crop
    layout.width  = (layout.width + step - 1) / step
    layout.height = (layout.height + step - 1) / step
    try options.checkImage(cast(s32, layout.width), cast(s32, layout.height), .RGB8)
    if not options.decodePixels
    {
        return try decodeDngSensorPreview([], ref layout, options)
    }

    if step > 1
    {
        discard try sonyPreviewSampleCount(sensor.width, 1, options.maxDecodedBytes)
        layout.rawWidth  = layout.width * 2
        layout.rawHeight = layout.height * 2
        layout.cropX     = 0
        layout.cropY     = 0
    }

    let count = try sonyPreviewSampleCount(layout.rawWidth, layout.rawHeight, options.maxDecodedBytes)
    var words: Array!{u16}
    words.reserve(count)
    if step > 1
    {
        try unpackReducedSonySensor(bytes, sensor, crop, step, layout.width, layout.height, words.storage())
    }
    else
    {
        try unpackSonySensor(bytes, sensor, words.storage())
    }

    let samples = Swag.makeSlice(cast([*] const u8, words.storage()), count * 2)
    layout.data.length = samples.count
    return try decodeDngSensorPreview(samples, ref layout, options)
}

private func renderSonyWholeSensorPreview(bytes: [..] const u8, sensor: *const SonySensorLayout, layout: *DngSensorPreview, options: DecodeOptions, rasterSide: u32, progress: SensorPreviewProgress)->Image fail
{
    var probeOptions = options
    probeOptions.decodePixels = false
    var image = try decodeDngSensorPreview([], layout, probeOptions, rasterSide)
    if not options.decodePixels
    {
        return #move image
    }

    let count = try sonyPreviewSampleCount(layout.rawWidth, layout.rawHeight, options.maxDecodedBytes)
    var words: Array!{u16}
    words.reserve(count)
    try unpackSonySensor(bytes, sensor, words.storage())
    let samples = Swag.makeSlice(cast([*] const u8, words.storage()), count * 2)
    layout.data.length = samples.count
    return try decodeDngSensorPreview(samples, layout, options, rasterSide, progress)
}

internal func developSonyPreview(bytes: [..] const u8, options: DecodeOptions, rasterSide: u32, progress: SensorPreviewProgress)->Preview fail
{
    var reader = Reader{bytes: bytes}
    let root   = try reader.readExifRoot()
    let sensor = try inspectSonySensor(ref reader, ref root)
    let model  = try readTiffRawText(ref reader, root.model)
    let zvE1   = model == "ZV-E1"
    let tiled  = sensor.tiles.ranges.count != 0
    let r1     = model == "DSC-R1"
    let a7rIii = model == "ILCE-7RM3"
    var crop: DngSensorPreview
    if model == "DSLR-A330"
    {
        crop = try inspectSonyA330Preview(ref reader, ref root, ref sensor)
    }
    else if r1 or model == "ILCE-7S"
    {
        crop = try inspectSonyLegacyPreview(ref reader, ref root, ref sensor, r1)
    }
    else
    {
        if tiled != zvE1 or (a7rIii and not sensor.uncompressed)
        {
            fail UnsupportedFormatError{"Sony sensor storage differs from its calibrated preview profile"}
        }

        let matrix = zvE1 ? SonyZvE1D65 : a7rIii ? SonyA7rIiiD65 : SonyA7IiiD65
        crop = try inspectSonyPreview(ref reader, ref sensor, matrix)
    }

    if tiled or sensor.classic
    {
        let encodedBytes = tiled ? sensor.tiles.encodedBytes : sensor.data.length
        return {image: try renderSonyWholeSensorPreview(bytes, ref sensor, ref crop, options, rasterSide, progress),
                orientation: crop.orientation, encodedBytes, format: .Developed}
    }

    if sensor.uncompressed
    {
        crop.data = sensor.data
        return {image: try decodeDngSensorPreview(bytes, ref crop, options, rasterSide, progress),
                orientation: crop.orientation, encodedBytes: sensor.data.length, format: .Developed}
    }

    let longest = Math.max(crop.width, crop.height)
    let step    = rasterSide ? Math.max(longest / rasterSide, 1_u32) : 1_u32
    let area    = cast(u64, crop.width) * crop.height
    if let publish = progress.onReady where options.decodePixels and
                                            progress.side and
                                            step == 1 and
                                            area >= progress.minFullPixels and
                                            not Swag.isCancelled()
    {
        let reduced = longest / progress.side
        if reduced > 1
        {
            try options.checkImage(cast(s32, crop.width), cast(s32, crop.height), .RGB8)
            discard try sonyPreviewSampleCount(crop.rawWidth, crop.rawHeight, options.maxDecodedBytes)
            var early = try renderSonyPreview(bytes, ref sensor, ref crop, options, reduced)
            publish(ref early, crop.orientation)
        }
    }

    return {image: try renderSonyPreview(bytes, ref sensor, ref crop, options, step),
            orientation: crop.orientation, encodedBytes: sensor.data.length, format: .Developed}
}
