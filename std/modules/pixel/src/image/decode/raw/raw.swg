//! Format: Camera RAW files.
//! Supported: Embedded previews in CRW, CR2, CR3, NEF, NRW, ARW, SRF, SR2, RAF, PEF, ERF, ORF, RW2, RWL, SRW, MRW, X3F, 3FR, FFF, IIQ, DCR, KDC, and DNG.
//! Supported: Nikon, Pentax, Epson, Olympus, and Samsung maker notes, and Ricoh DNG private data with JPEG previews.
//! Role: Selects a stored JPEG or TIFF RGB preview and delegates pixel decoding.

#global namespace Raw
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors

private const DecoderFormat: ImageFormat = {"Camera RAW - Embedded preview", ".crw;.cr2;.cr3;.nef;.nrw;.arw;.srf;.sr2;.raf;.pef;.erf;.orf;.rw2;.rwl;.srw;.mrw;.x3f;.3fr;.fff;.iiq;.dcr;.kdc;.dng"}

// Describes where a decoded camera RAW preview gets its pixels.
public enum PreviewFormat
{
    JPEG          // Rendered JPEG with the camera's color conversion.
    TiffRgb       // Rendered 8-bit RGB image stored as uncompressed TIFF strips.
    Developed     // sRGB rendered from calibrated camera sensor samples.
    Kodak         // Display RGB rendered from a stored Kodak DCR preview.
}

// Owns a decoded preview of a camera RAW file.
public struct Preview
{
    public
    {
        image:        Image             // Preview in its stored pixel orientation.
        orientation:  u32 = 1           // EXIF orientation from 1 to 8, where 1 is upright.
        encodedBytes: u64               // Encoded bytes of the selected preview or sensor strip.
        format:       PreviewFormat     // Provenance of the preview pixels.
    }
}

// Requests a reduced image during development of a supported sensor preview.
public struct SensorPreviewProgress
{
    public
    {
        side:          u32 = 640     // Target for the longer side, in pixels.
        minFullPixels: u64           // Minimum area of the full preview, in pixels.
        onReady:       maybe func||(*Image, u32)     // Receives the reduced image and its EXIF orientation.
    }
}

// Reports whether the filename extension selects the built-in camera RAW preview decoder.
public func matchesFileName(fileName: string)->bool => DecoderFormat.matches(fileName)

// Loads one preview from a supported camera RAW file.
//
// A zero `preferredSide` selects the largest JPEG preview, with a rendered TIFF RGB image as a
// fallback where supported. Otherwise selects the smallest preview
// whose longer side is at least `preferredSide` pixels, falling back to the largest. Sizes
// are compared by pixel area. `options` bounds the container size and selected image decode.
// Kodak DCR files also supply supported rendered RGB and YCbCr previews.
// Kodak KDC accepts stored JPEG and reduced uncompressed TIFF RGB previews.
// Epson R-D1 can develop a half-resolution preview using the camera calibration when its stored previews are absent.
// Pentax K10D and K-5 develop calibrated half-resolution previews when their stored previews are absent.
// Canon 350D, 5D Mark II, 5D Mark IV and 5DS develop calibrated half-resolution CR2 previews.
// Canon EOS 40D develops a calibrated sRAW preview at its stored dimensions.
// Panasonic DC-S5 can develop half-resolution previews from its format 7 sensor.
// Fujifilm XF10 RAF and Sony α7 III ARW can develop half-resolution previews when no stored JPEG is usable.
// Fujifilm X-Trans RAF develops one pixel for each 3x3 cell of the sensor.
// Sony ZV-E1 can develop a half-resolution preview using the camera calibration and tiled Bayer data.
// Sony α7S and DSC-R1 can develop half-resolution previews using their private camera calibration.
// Sony α7R III can develop a calibrated half-resolution preview from an uncompressed Bayer strip.
// Sony DSLR-A330 can develop a half-resolution preview from its column-predicted sensor.
// Legacy Olympus ORF can develop a half-resolution preview when only a thumbnail is stored.
// When a DNG has no usable stored image, supported Bayer or companded LinearRaw RGB data
// is rendered at half resolution. Calibrated Nikon Bayer development also covers Z6III HE/HE★ SDR,
// D6 packed 12/14-bit NEF, Z6 14-bit lossy NEF, and COOLPIX P1000 NRW without a stored preview.
// Nikon D4S sRGB small NEF develops its packed YCbCr image at the stored dimensions.
// A nonzero `rasterSide` lets a supported JPEG decode at reduced scale when its longer side
// can still reach that size. It also lets a supported sensor preview develop a smaller image.
// The integer step for a developed preview is the full preview's longer side divided by
// `rasterSide`, rounded down to at least one. Output dimensions round up. Each output
// pixel uses the central sample or Bayer block of its region, including partial regions
// at the edges. Each selected lossless JPEG block still needs to reconstruct its samples.
// The default uses the full preview.
// The result owns its image and reports the orientation separately for [[Pixel.Image.orient]].
// Fails with a file access error, `InvalidFormatError` for malformed data, or
// `UnsupportedFormatError` if the container or its previews cannot be decoded.
public func loadPreview(fileName: string, options: DecodeOptions = {}, preferredSide: u32 = 0, rasterSide: u32 = 0)->Preview fail
    where waits
{
    return try loadCameraPreview(fileName, options, preferredSide, rasterSide, {})
}

// Loads the full preview and may deliver an earlier result when developing Bayer data or Nikon small RAW.
//
// The callback in `progress` runs synchronously at most once on the calling thread. It can move
// the image out of its argument during the call. The pointer is valid for that call only.
// The callback runs when pixel decoding is enabled, the full
// area reaches `minFullPixels`, and the requested `side` yields a smaller image.
// A zero side disables early delivery.
// The returned [[Pixel.Raw.Preview]] has the same dimensions and pixels as [[Pixel.Raw.loadPreview]].
public func loadPreviewWithProgress(fileName: string, progress: SensorPreviewProgress, options: DecodeOptions = {})->Preview fail
    where waits
{
    return try loadCameraPreview(fileName, options, 0, 0, progress)
}

private func loadCameraPreview(fileName: string, options: DecodeOptions, preferredSide, rasterSide: u32, progress: SensorPreviewProgress)->Preview fail
{
    if not matchesFileName(fileName)
    {
        fail UnsupportedFormatError{"no matching camera RAW preview decoder"}
    }

    var file = try File.MappedFile.open(fileName)
    let size = try file.size()
    try checkInputSize(size, options)

    // Mapping is lazy. Selection visits container metadata and the declared preview ranges.
    let region  = try file.map(0, size)
    var preview = try decodePreview(region.bytes(), options.withoutDisplayColors(), preferredSide, rasterSide, progress)
    options.finishColors(ref preview.image)
    return #move preview
}

internal struct Decoder {}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => DecoderFormat

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        var preview = try decodePreview(buffer, options, 0)
        return #move preview.image
    }
}

internal func checkInputSize(size: u64, options: DecodeOptions) fail
{
    if options.maxInputBytes and size > options.maxInputBytes
    {
        fail UnsupportedFormatError{"camera RAW exceeds the encoded byte limit"}
    }
}

internal struct ByteRange
{
    offset, length: u64
}

internal struct Values
{
    offset: u64
    size:   u32
    count:  u32
}

internal struct Directory
{
    next: u32
    orientation, make, model, software, dngVersion, compression, photometric:       u64
    jpegOffset, jpegLength, stripOffsets, stripLengths, tileOffsets, tileLengths:   u64
    subDirectories, exifDirectory, makerNote, dngPrivateData:                       u64
    nikonPreviewDirectory, samsungPreviewDirectory, noteJpegOffset, noteJpegLength: u64
    subfileType, width, height, bitsPerSample, samplesPerPixel, rowsPerStrip:       u64
    planarConfiguration, predictor, sampleFormat, iccProfile, dngPreviewColorSpace: u64
    kodakDirectory, kodakExpansion, kodakBlockWidth, kodakBlockEnds:                u64
}

private struct DirectoryVisit
{
    offset, next, exif, subIndex: u32
    subDirectories: Values
}

internal struct JpegHeader
{
    width, height: u32
    exif:          ByteRange
    quantization:  bool
}

internal struct Candidate
{
    data:             ByteRange
    jpeg:             JpegHeader
    orientation:      u32
    tiffRgb:          TiffRgbPreview
    repairJpegStart:  bool
    epsonSensor:      bool
    dngSensorDirectory, dngProfileDirectory, orfSensorDirectory: u32
    nikonSensor, rafSensor, sonySensor, pentaxSensor, canonSensor, canonSmall, panasonicSensor: bool
    dngLinear:        bool
    kodakPreview:     KodakPreview
    kodakCalibration: KodakCalibration
}

internal struct Reader
{
    bytes:            [..] const u8
    littleEndian:     bool
    pentax:           bool
    nikon:            bool
    nikonScan:        bool
    nikonP7100:       bool
    samsung:          bool
    kodak:            bool
    orf:              bool
    epson:            bool
    allowTiffRgb:     bool
    iiq:              bool
    headerBytes:      u32 = 8
    preferredSide:    u32
    orientation:      u32
    candidate:        Candidate
    developDng:       bool
    dngSensorDirectory, dngSensorOrientation, dngSensorCount: u32
    dngSensorLinear:  bool
    tiffRgbPreview:   TiffRgbPreview
    kodakPreview:     KodakPreview
    invalidTiffRgb:   bool
    invalidJpeg:      bool
    remainingEntries: u64 = 65536
    visits:           HashTable!{u32, bool}     // Active directories are true, completed ones are false.
    stack:            Array!{DirectoryVisit}
}

internal impl Reader
{
    mtd const read16(offset: u64)->u32
        where never locks
        where never writes => Tiff.rd16(.bytes, offset, .littleEndian)
    mtd const read32(offset: u64)->u32
        where never locks
        where never writes => Tiff.rd32(.bytes, offset, .littleEndian)

    mtd const checkedRange(offset, length: u64)->[..] const u8 fail
        where never locks
    {
        if offset > .bytes.count or length > .bytes.count - offset
        {
            fail InvalidFormatError{"camera RAW reference exceeds the file"}
        }

        return .bytes[offset until offset + length]
    }

    mtd const entryData(entry: u64, size: u32)->Values fail
        where never locks
    {
        let count  = .read32(entry + 4)
        let length = cast(u64, count) * size
        let offset = length <= 4 ? entry + 8 : cast(u64, .read32(entry + 8))
        if length > 4 and offset < .headerBytes
        {
            fail InvalidFormatError{"camera RAW field overlaps the TIFF header"}
        }

        discard try .checkedRange(offset, length)
        return {offset, size, count}
    }

    mtd const values(entry: u64)->Values fail
        where never locks
    {
        if not entry
        {
            return {}
        }

        let kind = .read16(entry + 2)
        switch kind
        {
        case 3:     return try .entryData(entry, 2)
        case 4, 13: return try .entryData(entry, 4)
        default:    fail InvalidFormatError{"camera RAW offset or size is not a TIFF integer"}
        }
    }

    mtd const valueAt(values: Values, index: u32)->u32
        where never locks
        where never writes
    {
        let offset = values.offset + cast(u64, index) * values.size
        return values.size == 2 ? .read16(offset) : .read32(offset)
    }

    mtd const scalar(entry: u64)->u32 fail
        where never locks
    {
        if not entry
        {
            return 0
        }

        let field = try .values(entry)
        if field.count != 1
        {
            fail InvalidFormatError{"camera RAW TIFF field needs one value"}
        }

        return .valueAt(field, 0)
    }

    mtd readExifRoot()->Directory fail
    {
        discard try .checkedRange(0, 8)
        .littleEndian = .bytes[0] == 'I' and .bytes[1] == 'I'
        if not .littleEndian and (.bytes[0] != 'M' or .bytes[1] != 'M') or .read16(2) != 42
        {
            fail InvalidFormatError{"camera RAW EXIF record has an invalid TIFF header"}
        }

        return try .readDirectory(.read32(4))
    }

    mtd readDirectory(offset: u32)->Directory fail
        where never locks
    {
        if offset < .headerBytes
        {
            fail InvalidFormatError{"camera RAW directory overlaps the TIFF header"}
        }

        let start = cast(u64, offset)
        discard try .checkedRange(start, 2)
        let count   = .read16(start)
        let entries = start + 2
        discard try .checkedRange(entries, cast(u64, count) * 12 + 4)
        if count > .remainingEntries
        {
            fail UnsupportedFormatError{"camera RAW directory entries exceed the preview reader limit"}
        }

        .remainingEntries -= count
        var result: #returntype
        for index in count
        {
            let entry = entries + cast(u64, index) * 12
            var slot: maybe *u64
            switch .read16(entry)
            {
            case 3:      slot = ref result.noteJpegLength
            case 4:      slot = ref result.noteJpegOffset
            case 0x090D: slot = ref result.kodakExpansion
            case 17:     slot = ref result.nikonPreviewDirectory
            case 53:     slot = ref result.samsungPreviewDirectory
            case 254:    slot = ref result.subfileType
            case 256:    slot = ref result.width
            case 257:    slot = ref result.height
            case 258:    slot = ref result.bitsPerSample
            case 259:    slot = ref result.compression
            case 262:    slot = ref result.photometric
            case 271:    slot = ref result.make
            case 272:    slot = ref result.model
            case 273:    slot = ref result.stripOffsets
            case 274:    slot = ref result.orientation
            case 277:    slot = ref result.samplesPerPixel
            case 278:    slot = ref result.rowsPerStrip
            case 279:    slot = ref result.stripLengths
            case 284:    slot = ref result.planarConfiguration
            case 305:    slot = ref result.software
            case 317:    slot = ref result.predictor
            case 324:    slot = ref result.tileOffsets
            case 325:    slot = ref result.tileLengths
            case 330:    slot = ref result.subDirectories
            case 339:    slot = ref result.sampleFormat
            case 513:    slot = ref result.jpegOffset
            case 514:    slot = ref result.jpegLength
            case 0x8290: slot = ref result.kodakDirectory
            case 34665:  slot = ref result.exifDirectory
            case 34675:  slot = ref result.iccProfile
            case 37500:  slot = ref result.makerNote
            case 50706:  slot = ref result.dngVersion
            case 50740:  slot = ref result.dngPrivateData
            case 50970:  slot = ref result.dngPreviewColorSpace
            case 65000:  slot = ref result.kodakBlockWidth
            case 65001:  slot = ref result.kodakBlockEnds
            }

            if slot and not deref slot
            {
                deref slot = entry
            }
        }

        let trailer = entries + cast(u64, count) * 12
        result.next = .read32(trailer)

        // Some Nikon JPEG preview directories omit the final YCbCrPositioning
        // entry from their count. A single inline SHORT precedes the zero link.
        if .nikon and
           result.jpegOffset and
           result.jpegLength and
           .bytes.count - trailer >= 16 and
           .read16(trailer) == 531 and
           .read16(trailer + 2) == 3 and
           .read32(trailer + 4) == 1 and
           (.read16(trailer + 8) == 1 or .read16(trailer + 8) == 2) and
           not .read16(trailer + 10) and
           not .read32(trailer + 12)
        {
            result.next = 0
        }

        return result
    }

    mtd isRaw(directory: Directory)->bool fail
    {
        if .headerBytes == 16
        {
            return true
        }

        if directory.dngVersion
        {
            if .read16(directory.dngVersion + 2) != 1 or .read32(directory.dngVersion + 4) != 4
            {
                fail InvalidFormatError{"camera RAW has an invalid DNG version field"}
            }

            .allowTiffRgb = .bytes[directory.dngVersion + 8] != 0
            return .allowTiffRgb
        }

        if directory.make and .read16(directory.make + 2) == 2
        {
            let field = try .entryData(directory.make, 1)
            let count = Math.min(cast(u64, field.count), 13)
            let make  = cast(string, .bytes[field.offset until field.offset + count])
            .pentax = Utf8.startsWith(make, "PENTAX", .Latin1NoCase)
            .nikon  = Utf8.startsWith(make, "NIKON", .Latin1NoCase)
            if .nikon and directory.software and .read16(directory.software + 2) == 2
            {
                let software = catch .entryData(directory.software, 1) orelse {}
                let name     = cast(string, .bytes[software.offset until software.offset + software.count])
                .nikonScan = Utf8.startsWith(name, "Nikon Scan ", .Latin1NoCase)
            }

            .samsung = Utf8.startsWith(make, "SAMSUNG", .Latin1NoCase)
            let eastman = Utf8.startsWith(make, "EASTMAN KODAK", .Latin1NoCase)
            .kodak        = eastman or Utf8.startsWith(make, "KODAK", .Latin1NoCase)
            .allowTiffRgb = eastman or Utf8.startsWith(make, "Hasselblad", .Latin1NoCase) or .nikon
            .epson        = Utf8.startsWith(make, "SEIKO EPSON", .Latin1NoCase) or Utf8.startsWith(make, "EPSON", .Latin1NoCase)
            return .allowTiffRgb or
                   .pentax or
                   .nikon or
                   .samsung or
                   .kodak or
                   .epson or
                   Utf8.startsWith(make, "SONY", .Latin1NoCase)
        }

        return false
    }

    mtd const orientationOf(directory: Directory)->u32 fail
    {
        let value = try .scalar(directory.orientation)
        return value <= 8 ? value : 0
    }

    mtd consider(range: ByteRange, orientation: u32, interchange: bool) fail
        where ends .candidate
    {
        let bytes = try .checkedRange(range.offset, range.length)
        if range.length > Swag.S32.Max
        {
            return
        }

        let jpeg = catch inspectJpeg(bytes)
        {
            .invalidJpeg = true
            return
        }

        var length = range.length
        let nikonExtendedJpeg = .nikonP7100 and interchange
        if jpeg.width and (nikonExtendedJpeg or not hasEoi(bytes, maxZeroPadding: .samsung ? 512 : 16))
        {
            if .candidate.data.length and not betterPreview(jpeg, .candidate.jpeg, .preferredSide)
            {
                return
            }

            length = nikonExtendedJpeg ? jpegStreamEnd(bytes) :
                     .nikon and interchange ? nikonJpegEnd(bytes) : 0
            if not length or jpeg.exif.offset + jpeg.exif.length > length
            {
                .invalidJpeg = true
                return
            }
        }

        if not jpeg.width or (not interchange and not jpeg.quantization)
        {
            if interchange and not hasSoi(bytes)
            {
                .invalidJpeg = true
            }

            return
        }

        if not .candidate.data.length or betterPreview(jpeg, .candidate.jpeg, .preferredSide)
        {
            .candidate = {{range.offset, length}, jpeg, orientation}
        }
    }

    mtd considerStrips(offsetField, lengthField: u64, orientation: u32) fail
        where ends .candidate
    {
        let offsets = try .values(offsetField)
        let lengths = try .values(lengthField)
        if not offsets.count or offsets.count != lengths.count
        {
            fail InvalidFormatError{"camera RAW JPEG storage has mismatched offsets and sizes"}
        }

        let start = cast(u64, .valueAt(offsets, 0))
        let first = try .checkedRange(start, .valueAt(lengths, 0))
        if first.count >= 2 and not hasSoi(first)
        {
            return
        }

        if offsets.count > 65536
        {
            fail UnsupportedFormatError{"camera RAW JPEG storage exceeds the preview reader range limit"}
        }

        var end = start
        for index in offsets.count
        {
            let offset = cast(u64, .valueAt(offsets, index))
            let size   = cast(u64, .valueAt(lengths, index))
            let bytes  = try .checkedRange(offset, size)
            if offset < .headerBytes or not size
            {
                fail InvalidFormatError{"camera RAW JPEG storage has an invalid range"}
            }

            // Separate JPEG stripes or tiles have their own start marker.
            if offset != end or (index and hasSoi(bytes))
            {
                return
            }

            end = offset + size
        }

        let bytes = .bytes[start until end]
        if hasSoi(bytes)
        {
            try .consider({start, end - start}, orientation, false)
        }
    }

    mtd considerNoteJpeg(note: *const Reader, fileOffset, offset, length: u64, orientation: u32) fail
        where ends .candidate
    {
        if not offset and not length
        {
            return
        }

        if offset < note.headerBytes or not length
        {
            fail InvalidFormatError{"camera RAW maker note preview has an invalid range"}
        }

        discard try note.checkedRange(offset, length)
        try .consider({fileOffset + offset, length}, orientation, true)
    }

    mtd considerNikonPreview(entry: u64, orientation: u32) fail
        where ends .candidate
    {
        const Signature: [7] u8 = ['N', 'i', 'k', 'o', 'n', 0, 2]
        if .read16(entry + 2) != 7
        {
            return
        }

        let field = catch .entryData(entry, 1)
        {
            return
        }

        if field.count < Signature.count or not Slice.equals(.bytes[field.offset until field.offset + Signature.count], Signature)
        {
            return
        }

        // The Nikon type 3 header precedes a TIFF with its own offset base and byte order.
        if field.count < 18
        {
            fail InvalidFormatError{"camera RAW Nikon maker note has a truncated header"}
        }

        let base  = field.offset + 10
        let bytes = .bytes[base until field.offset + field.count]
        var note  = Reader{bytes: bytes, remainingEntries: .remainingEntries}
        defer .remainingEntries = note.remainingEntries
        note.littleEndian = bytes[0] == 'I' and bytes[1] == 'I'
        if not note.littleEndian and (bytes[0] != 'M' or bytes[1] != 'M') or note.read16(2) != 42
        {
            fail InvalidFormatError{"camera RAW Nikon maker note has an invalid TIFF header"}
        }

        let root   = try note.readDirectory(note.read32(4))
        let target = try note.scalar(root.nikonPreviewDirectory)
        if not target
        {
            return
        }

        // Nikon Scan and the COOLPIX P7100 may store the PreviewIFD or its JPEG beyond
        // the maker note. Both offsets still use the embedded TIFF header as their base.
        if .nikonScan or .nikonP7100
        {
            note.bytes = .bytes[base until .bytes.count]
        }

        let preview = try note.readDirectory(target)
        let offset  = try note.scalar(preview.jpegOffset)
        let length  = try note.scalar(preview.jpegLength)
        try .considerNoteJpeg(ref note, base, offset, length, orientation)
    }

    mtd considerPentaxPreview(entry: u64, orientation: u32) fail
        where ends .candidate
    {
        const Signature: [4] u8 = ['A', 'O', 'C', 0]
        if .read16(entry + 2) != 7
        {
            return
        }

        let field = catch .entryData(entry, 1)
        {
            return
        }

        if field.count < Signature.count or not Slice.equals(.bytes[field.offset until field.offset + Signature.count], Signature)
        {
            return
        }

        const HeaderBytes = 6_u32
        if field.count < HeaderBytes
        {
            fail InvalidFormatError{"camera RAW Pentax maker note has a truncated header"}
        }

        // The note has its own byte order, while its JPEG offset is relative to the TIFF file.
        let bytes = .bytes[field.offset until field.offset + field.count]
        var note  = Reader{bytes: bytes, headerBytes: HeaderBytes, remainingEntries: .remainingEntries}
        defer .remainingEntries = note.remainingEntries
        note.littleEndian = bytes[4] == 'I' and bytes[5] == 'I'
        if not note.littleEndian and (bytes[4] != 'M' or bytes[5] != 'M')
        {
            fail InvalidFormatError{"camera RAW Pentax maker note has an invalid byte order"}
        }

        let preview = try note.readDirectory(HeaderBytes)
        let offset  = try note.scalar(preview.noteJpegOffset)
        let length  = try note.scalar(preview.noteJpegLength)
        if not offset and not length
        {
            return
        }

        if offset < field.offset
        {
            fail InvalidFormatError{"camera RAW Pentax maker note preview has an invalid offset"}
        }

        try .considerNoteJpeg(ref note, field.offset, offset - field.offset, length, orientation)
    }

    mtd considerSamsungPreview(entry: u64, orientation: u32) fail
        where ends .candidate
    {
        if .read16(entry + 2) != 7
        {
            return
        }

        let field = catch .entryData(entry, 1)
        {
            return
        }

        const Version = "0100"
        if field.count < 14
        {
            return
        }

        let bytes = .bytes[field.offset until field.offset + field.count]
        var note  = Reader{bytes: bytes, littleEndian: bytes[2] == 1, headerBytes: 0, remainingEntries: .remainingEntries}
        defer .remainingEntries = note.remainingEntries
        if not note.read16(0) or
           note.read16(2) != 1 or
           note.read16(4) != 7 or
           note.read32(6) != Version.count or
           not Slice.equals(bytes[10 until 10 + Version.count], Version)
        {
            return
        }

        let root   = try note.readDirectory(0)
        let target = try note.scalar(root.samsungPreviewDirectory)
        if not target
        {
            return
        }

        let directorySize = 6_u64 + cast(u64, note.read16(0)) * 12
        if target < directorySize
        {
            fail InvalidFormatError{"camera RAW Samsung preview directory overlaps its maker note"}
        }

        // Samsung uses the note as an offset base, but may place the preview beyond its declared length.
        let previewOffset = field.offset + target
        if previewOffset > Swag.U32.Max
        {
            fail InvalidFormatError{"camera RAW Samsung preview directory exceeds the TIFF offset range"}
        }

        note.bytes       = .bytes
        note.headerBytes = .headerBytes
        let preview = try note.readDirectory(cast(u32, previewOffset))
        let offset  = try note.scalar(preview.jpegOffset)
        let length  = try note.scalar(preview.jpegLength)
        if not offset or not length
        {
            return
        }

        let previewOrientation = try note.orientationOf(preview)
        try .consider({field.offset + offset, length}, previewOrientation ? previewOrientation : orientation, true)
    }

    mtd considerRicohPreview(entry: u64, orientation: u32) fail
        where ends .candidate
    {
        const Signature: [6] u8 = ['R', 'I', 'C', 'O', 'H', 0]
        if .read16(entry + 2) != 1
        {
            return
        }

        let field = catch .entryData(entry, 1)
        {
            return
        }

        if field.count < Signature.count or not Slice.equals(.bytes[field.offset until field.offset + Signature.count], Signature)
        {
            return
        }

        // Ricoh DNGPrivateData stores an IFD immediately after its local byte order.
        if field.count < 8
        {
            fail InvalidFormatError{"camera RAW Ricoh private data has a truncated header"}
        }

        let bytes = .bytes[field.offset until field.offset + field.count]
        var note  = Reader{bytes: bytes, remainingEntries: .remainingEntries}
        defer .remainingEntries = note.remainingEntries
        note.littleEndian = bytes[6] == 'I' and bytes[7] == 'I'
        if not note.littleEndian and (bytes[6] != 'M' or bytes[7] != 'M')
        {
            fail InvalidFormatError{"camera RAW Ricoh private data has an invalid byte order"}
        }

        let preview = try note.readDirectory(8)
        let offset  = try note.scalar(preview.noteJpegOffset)
        let length  = try note.scalar(preview.noteJpegLength)
        try .considerNoteJpeg(ref note, field.offset, offset, length, orientation)
    }

    mtd considerOrfPreview(entry: u64, orientation: u32) fail
        where ends .candidate
    {
        if .read16(entry + 2) != 7
        {
            return
        }

        let field = try .entryData(entry, 1)
        .candidate = try selectOrfNotePreview(.bytes, {field.offset, field.count}, .littleEndian, orientation, .preferredSide, .candidate)
    }

    mtd visit(offset: u32, directory: Directory) fail
        where ends .stack
        where ends .candidate
        where ends .tiffRgbPreview
        where ends .visits
    {
        if .visits.count >= 1024
        {
            fail UnsupportedFormatError{"camera RAW directory count exceeds the preview reader limit"}
        }

        let orientation = try .orientationOf(directory)
        if directory.jpegOffset or directory.jpegLength
        {
            let start = try .scalar(directory.jpegOffset)
            let count = try .scalar(directory.jpegLength)
            if start or count
            {
                if start < .headerBytes or not count
                {
                    fail InvalidFormatError{"camera RAW JPEG preview has an invalid range"}
                }

                try .consider({start, count}, orientation, true)
            }
        }

        let compression = try .scalar(directory.compression)
        if compression == 6 or compression == 7
        {
            let photometric = try .scalar(directory.photometric)
            if photometric != 32803 and photometric != 34892
            {
                if directory.stripOffsets or directory.stripLengths
                {
                    try .considerStrips(directory.stripOffsets, directory.stripLengths, orientation)
                }

                if directory.tileOffsets or directory.tileLengths
                {
                    try .considerStrips(directory.tileOffsets, directory.tileLengths, orientation)
                }
            }
        }

        if directory.makerNote and not .iiq
        {
            if .orf
            {
                catch .considerOrfPreview(directory.makerNote, orientation) { .invalidJpeg = true }
            }
            else if .epson
            {
                catch considerEpsonPreview(me, directory.makerNote, orientation) { .invalidJpeg = true }
            }
            else if .pentax
            {
                catch .considerPentaxPreview(directory.makerNote, orientation) { .invalidJpeg = true }
            }
            else if .samsung
            {
                catch .considerSamsungPreview(directory.makerNote, orientation) { .invalidJpeg = true }
            }
            else
            {
                catch .considerNikonPreview(directory.makerNote, orientation) { .invalidJpeg = true }
            }
        }

        if directory.dngVersion and directory.dngPrivateData
        {
            catch .considerRicohPreview(directory.dngPrivateData, orientation) { .invalidJpeg = true }
        }

        let renderedRoot = .epson and offset == .read32(4)
        if (.allowTiffRgb or .iiq or renderedRoot) and
           directory.stripOffsets and
           directory.stripLengths and
           directory.photometric
        {
            var rgb: TiffRgbPreview
            catch
            {
                rgb = .iiq or renderedRoot ? try inspectTiffRgbPreview(me, ref directory, offset, orientation) :
                      try inspectReducedTiffRgbPreview(me, ref directory, offset, orientation)
            }
            {
                .invalidTiffRgb = true
            }

            if rgb.directory and
               (not .tiffRgbPreview.directory or
                betterPreview({rgb.width, rgb.height}, {.tiffRgbPreview.width, .tiffRgbPreview.height}, .preferredSide))
            {
                .tiffRgbPreview = rgb
            }
        }

        if .kodak
        {
            var preview: KodakPreview
            catch { preview = try inspectKodakPreview(me, ref directory, orientation) }
            {
                .invalidTiffRgb = true
            }

            if preview.data.length and
               (not .kodakPreview.data.length or
                betterPreview({preview.width, preview.height}, {.kodakPreview.width, .kodakPreview.height}, .preferredSide))
            {
                .kodakPreview = preview
            }
        }

        let sensorStorage = (directory.stripOffsets and directory.stripLengths) or
                            (directory.tileOffsets and directory.tileLengths)
        if .developDng and
           sensorStorage and
           (compression == 0 or compression == 1 or compression == 7)
        {
            let photometric = try .scalar(directory.photometric)
            if (photometric == 32803 or (photometric == 34892 and compression == 7)) and
               not try .scalar(directory.subfileType)
            {
                .dngSensorDirectory   = offset
                .dngSensorOrientation = orientation
                .dngSensorLinear      = photometric == 34892
                .dngSensorCount       += 1
            }
        }

        let exif     = try .scalar(directory.exifDirectory)
        let children = try .values(directory.subDirectories)
        if children.count > 1024
        {
            fail UnsupportedFormatError{"camera RAW SubIFD count exceeds the preview reader limit"}
        }

        discard .visits.add(offset, true)
        .stack.add({offset, directory.next, exif, 0, children})
    }

    mtd walk(offset: u32, directory: Directory) fail
        where ends .stack
        where ends .visits
        where ends .candidate
        where ends .tiffRgbPreview
    {
        try .visit(offset, directory)
        while .stack.count
        {
            let current = .stack.backPtr()
            var next: u32

            // A P7100 thumbnail can avoid the large JPEG scan if the maker-note
            // preview is checked first.
            if current.subIndex < current.subDirectories.count and not (.nikonP7100 and .preferredSide and current.exif)
            {
                next = .valueAt(current.subDirectories, current.subIndex)
                current.subIndex += 1
            }
            else if current.exif
            {
                next         = current.exif
                current.exif = 0
            }
            else if current.next
            {
                next         = current.next
                current.next = 0
            }
            else
            {
                .visits[current.offset] = false
                discard .stack.popBack()
            }

            if not next
            {
                continue
            }

            let visited = .visits.tryFind(next)
            if visited
            {
                if visited.value
                {
                    fail InvalidFormatError{"camera RAW directory references form a cycle"}
                }
            }
            else
            {
                try .visit(next, try .readDirectory(next))
            }
        }
    }
}

private func hasSoi(bytes: [..] const u8)->bool => bytes.count >= 2 and bytes[0] == 0xFF and bytes[1] == 0xD8

internal func hasEoi(bytes: [..] const u8, maxZeroPadding = 16_u64)->bool
{
    var end = bytes.count

    // TIFF byte counts can include zero padding after an aligned JPEG.
    while end and bytes.count - end < maxZeroPadding and not bytes[end - 1]
    {
        end -= 1
    }

    return end >= 2 and bytes[end - 2] == 0xFF and bytes[end - 1] == 0xD9
}

private func nikonJpegEnd(bytes: [..] const u8)->u64
{
    // Some Coolpix previews occupy a fixed-capacity field padded with 0xFF.
    // Look only at the tail of a candidate that can improve the selected geometry.
    const PaddingLimit = 512 * 1024
    var end        = bytes.count
    let lowerBound = end - Math.min(end, PaddingLimit)
    while end - lowerBound >= 8 and Slice.loadAt!{u64}(bytes, end - 8) == Swag.U64.Max
    {
        end -= 8
    }

    while end > lowerBound and bytes[end - 1] == 0xFF
    {
        end -= 1
    }

    return end >= 2 and bytes[end - 2] == 0xFF and bytes[end - 1] == 0xD9 ? end : 0
}

// Within entropy data, FF 00 stores a byte of sample data and cannot start a marker.
private func findJpegEntropyMarker(bytes: [..] const u8, start: u64)->u64
{
    alias Block = #simd [32] u8
    const Width = #sizeof(Block)
    var zero: Block
    let prefix = zero | 0xFF_u8
    var cursor = start
    while bytes.count - cursor > 2 * Width
    {
        let low      = Slice.loadAt!{Block}(bytes, cursor)
        let lowNext  = Slice.loadAt!{Block}(bytes, cursor + 1)
        let high     = Slice.loadAt!{Block}(bytes, cursor + Width)
        let highNext = Slice.loadAt!{Block}(bytes, cursor + Width + 1)
        let lowMask  = Swag.vecMask((low == prefix) & (lowNext != zero))
        let highMask = Swag.vecMask((high == prefix) & (highNext != zero))
        let mask     = cast(u64, lowMask) | (cast(u64, highMask) << Width)
        if mask
        {
            return cursor + Math.trailingZeros(mask)
        }

        cursor += 2 * Width
    }

    while bytes.count - cursor >= 2
    {
        if bytes[cursor] == 0xFF and bytes[cursor + 1] != 0
        {
            return cursor
        }

        cursor += 1
    }

    return bytes.count
}

// The P7100 can count opaque trailing data in its JPEG range. Walk markers instead
// of searching for FF D9, which may occur in marker payloads and in the trailer.
private func jpegStreamEnd(bytes: [..] const u8)->u64
{
    var cursor = 2_u64
    var inScan, sawScan: bool
    while cursor < bytes.count
    {
        if inScan
        {
            cursor = findJpegEntropyMarker(bytes, cursor)
        }
        else if bytes[cursor] != 0xFF
        {
            return 0
        }

        while cursor < bytes.count and bytes[cursor] == 0xFF
        {
            cursor += 1
        }

        if cursor == bytes.count
        {
            return 0
        }

        let marker = bytes[cursor]
        cursor += 1
        if inScan and (not marker or (marker >= 0xD0 and marker <= 0xD7))
        {
            continue
        }

        if marker == 0xD9
        {
            return sawScan ? cursor : 0
        }

        if marker < 0xC0 or (marker >= 0xD0 and marker <= 0xD8) or bytes.count - cursor < 2
        {
            return 0
        }

        let length = cast(u64, Tiff.rd16(bytes, cursor, false))
        if length < 2 or length > bytes.count - cursor
        {
            return 0
        }

        cursor  += length
        inScan  = marker == 0xDA
        sawScan = sawScan or inScan
    }

    return 0
}

internal func inspectJpeg(bytes: [..] const u8, expectedStartByte = 0xFF_u8, keepExifFromIncomplete = false)->JpegHeader fail
{
    const ExifSignature: [6] u8 = ['E', 'x', 'i', 'f', 0, 0]
    var result: #returntype
    if bytes.count < 2 or bytes[0] != expectedStartByte or bytes[1] != 0xD8
    {
        return result
    }

    var cursor = 2_u64
    while cursor < bytes.count and bytes[cursor] == 0xFF
    {
        while cursor < bytes.count and bytes[cursor] == 0xFF
        {
            cursor += 1
        }

        if bytes.count - cursor < 3
        {
            break
        }

        let marker = bytes[cursor]
        if not marker or (marker >= 0xD0 and marker <= 0xD9)
        {
            break
        }

        let length  = cast(u64, Tiff.rd16(bytes, cursor + 1, false))
        let segment = cursor + 1
        if length < 2 or length > bytes.count - segment
        {
            break
        }

        let payload = segment + 2
        if marker == 0xDA and result.width
        {
            return result
        }

        if marker >= 0xC0 and marker <= 0xCF and marker != 0xC4 and marker != 0xC8 and marker != 0xCC
        {
            // Lossless and arithmetic JPEG streams can contain the camera sensor data.
            if marker != 0xC0 and marker != 0xC1 and marker != 0xC2
            {
                return {}
            }

            if length < 8 or result.width
            {
                break
            }

            if bytes[payload] != 8
            {
                return {}
            }

            result.width  = Tiff.rd16(bytes, payload + 3, false)
            result.height = Tiff.rd16(bytes, payload + 1, false)
            let components = bytes[payload + 5]
            if not result.width or not result.height or length != 8 + cast(u64, components) * 3
            {
                break
            }

            if components != 1 and components != 3 and components != 4
            {
                return {}
            }
        }
        else if marker == 0xDB
        {
            result.quantization = true
        }
        else if marker == 0xE1 and
                length >= 8 and
                not result.exif.length and
                Slice.equals(bytes[payload until payload + ExifSignature.count], ExifSignature)
        {
            result.exif = {payload + 6, length - 8}
        }

        cursor = segment + length
    }

    if keepExifFromIncomplete
    {
        return {exif: result.exif}
    }

    fail InvalidFormatError{"camera RAW JPEG preview has a malformed header"}
}

internal func betterPreview(candidate, current: JpegHeader, preferredSide: u32)->bool
{
    let candidateFits = preferredSide and Math.max(candidate.width, candidate.height) >= preferredSide
    let currentFits   = preferredSide and Math.max(current.width, current.height) >= preferredSide
    if candidateFits != currentFits
    {
        return candidateFits
    }

    let candidateArea = cast(u64, candidate.width) * candidate.height
    let currentArea   = cast(u64, current.width) * current.height
    return candidateFits ? candidateArea < currentArea : candidateArea > currentArea
}

// A zero result means TIFF does not declare a usable orientation.
internal func readTiffOrientation(bytes: [..] const u8)->u32 fail
{
    var reader = Reader{bytes: bytes}
    let root   = try reader.readExifRoot()
    return try reader.orientationOf(root)
}

// Selects the JPEG referenced by IFD1, relative to the start of an EXIF TIFF record.
internal func readTiffJpegThumbnail(bytes: [..] const u8)->Candidate fail
{
    var reader = Reader{bytes: bytes}
    let root   = try reader.readExifRoot()
    if not root.next or root.next == reader.read32(4)
    {
        return {}
    }

    let directory = try reader.readDirectory(root.next)
    let offset    = try reader.scalar(directory.jpegOffset)
    let length    = try reader.scalar(directory.jpegLength)
    if offset < reader.headerBytes or not length
    {
        return {}
    }

    let orientation = try reader.orientationOf(directory)
    let inherited   = orientation ? orientation : try reader.orientationOf(root)
    try reader.consider({offset, length}, inherited, interchange: false)
    return reader.candidate
}

private func findTiffPreview(bytes: [..] const u8, preferredSide: u32)->Candidate fail
{
    var reader = Reader{bytes: bytes, preferredSide: preferredSide}
    discard try reader.checkedRange(0, 8)
    reader.littleEndian = bytes[0] == 'I' and bytes[1] == 'I'
    if not reader.littleEndian and (bytes[0] != 'M' or bytes[1] != 'M')
    {
        fail InvalidFormatError{"camera RAW has an invalid TIFF byte order"}
    }

    let magic = reader.read16(2)
    if magic == 43
    {
        fail UnsupportedFormatError{"BigTIFF camera RAW previews are unsupported"}
    }

    reader.orf = magic == 0x4F52 or magic == 0x5352
    if magic != 42 and not reader.orf
    {
        fail InvalidFormatError{"camera RAW has an invalid TIFF signature"}
    }

    var rawDirectory: u32
    let first = reader.read32(4)
    if not reader.orf and first >= 16 and bytes.count >= 10 and bytes[8] == 'C' and bytes[9] == 'R'
    {
        discard try reader.checkedRange(0, 16)
        if bytes[10] != 2 or bytes[11] != 0
        {
            fail UnsupportedFormatError{"unsupported Canon CR2 version"}
        }

        reader.headerBytes = 16
        rawDirectory       = reader.read32(12)
    }

    reader.iiq = hasIiqSignature(bytes)
    if reader.iiq
    {
        reader.headerBytes = IiqHeaderSize
    }

    let root = try reader.readDirectory(first)
    if not reader.orf and not reader.iiq and not try reader.isRaw(root)
    {
        fail UnsupportedFormatError{"TIFF container has no supported camera RAW signature"}
    }

    if reader.nikon
    {
        let model = catch readTiffRawText(ref reader, root.model) orelse ""
        reader.nikonP7100 = Latin1.compare(model, "COOLPIX P7100", ignoreCase: true) == 0
    }

    reader.developDng  = not reader.orf and not reader.iiq and reader.headerBytes == 8 and root.dngVersion != 0
    reader.orientation = try reader.orientationOf(root)
    if reader.iiq and not reader.orientation
    {
        reader.orientation = catch readIiqOrientation(bytes) orelse 0_u32
    }

    try reader.walk(first, root)
    if rawDirectory and not reader.visits.contains(rawDirectory)
    {
        try reader.walk(rawDirectory, try reader.readDirectory(rawDirectory))
    }

    var selected = reader.candidate
    let kodak    = reader.kodakPreview
    if kodak.data.length and
       (not selected.data.length or (preferredSide and betterPreview({kodak.width, kodak.height}, selected.jpeg, preferredSide)))
    {
        return {orientation: kodak.orientation ? kodak.orientation : reader.orientation,
                kodakPreview: kodak, kodakCalibration: try readKodakCalibration(ref reader, ref root)}
    }

    let rgb = reader.tiffRgbPreview
    if rgb.directory and
       (not selected.data.length or (preferredSide and betterPreview({rgb.width, rgb.height}, selected.jpeg, preferredSide)))
    {
        return {orientation: rgb.orientation ? rgb.orientation : reader.orientation, tiffRgb: rgb}
    }

    let previewSide = Math.max(selected.jpeg.width, selected.jpeg.height)
    if reader.orf and
       previewSide <= 160 and
       (not preferredSide or preferredSide > previewSide) and
       (catch isOrfInterlacedSensor(ref reader, ref root) orelse false)
    {
        selected.orfSensorDirectory = first
        selected.orientation        = selected.orientation ? selected.orientation : reader.orientation
        return selected
    }

    if not selected.data.length
    {
        if reader.dngSensorCount == 1
        {
            let orientation = reader.dngSensorOrientation ? reader.dngSensorOrientation : reader.orientation
            return {orientation: orientation, dngSensorDirectory: reader.dngSensorDirectory, dngProfileDirectory: first, dngLinear: reader.dngSensorLinear}
        }

        if reader.nikon and hasNikonPreviewProfile(try readTiffRawText(ref reader, root.model))
        {
            return {orientation: reader.orientation, nikonSensor: true}
        }

        if try hasSonyPreviewProfile(ref reader, ref root)
        {
            return {orientation: reader.orientation, sonySensor: true}
        }

        if reader.pentax and hasPentaxPreviewProfile(try readTiffRawText(ref reader, root.model))
        {
            return {orientation: reader.orientation, pentaxSensor: true}
        }

        if rawDirectory and hasCanonPreviewProfile(try readTiffRawText(ref reader, root.model))
        {
            return {orientation: reader.orientation, canonSensor: true}
        }

        if rawDirectory and try hasCanonSmallPreviewProfile(ref reader, ref root, rawDirectory)
        {
            return {orientation: reader.orientation, canonSmall: true}
        }

        if reader.epson and try hasEpsonPreviewProfile(ref reader, root.model)
        {
            return {orientation: reader.orientation, epsonSensor: true}
        }

        if reader.invalidJpeg or reader.invalidTiffRgb
        {
            fail InvalidFormatError{"camera RAW declares a malformed embedded preview"}
        }

        fail UnsupportedFormatError{"camera RAW has no supported embedded preview"}
    }

    if not selected.orientation
    {
        selected.orientation = reader.orientation
    }

    return selected
}

private func findPreview(bytes: [..] const u8, preferredSide: u32)->Candidate fail
{
    if hasCrwSignature(bytes)
    {
        return try findCrwPreview(bytes, preferredSide)
    }

    if hasCr3Brand(bytes)
    {
        return try findCr3Preview(bytes, preferredSide)
    }

    if hasRafSignature(bytes)
    {
        return try findRafPreview(bytes, preferredSide)
    }

    if hasRw2Magic(bytes)
    {
        return try findRw2Preview(bytes, preferredSide)
    }

    if hasMrwSignature(bytes)
    {
        return try findMrwPreview(bytes, preferredSide)
    }

    if hasX3fSignature(bytes)
    {
        return try findX3fPreview(bytes, preferredSide)
    }

    return try findTiffPreview(bytes, preferredSide)
}

private func decodePreview(bytes: [..] const u8, options: DecodeOptions, preferredSide: u32, rasterSide: u32 = 0, progress: SensorPreviewProgress = {})->Preview fail
{
    try checkInputSize(bytes.count, options)
    let selected = try findPreview(bytes, preferredSide)
    if selected.kodakPreview.data.length
    {
        return {image: try decodeKodakPreview(bytes, ref selected.kodakPreview, ref selected.kodakCalibration, options),
                orientation: selected.orientation ? selected.orientation : 1,
                encodedBytes: selected.kodakPreview.data.length,
                format: .Kodak}
    }

    if selected.tiffRgb.directory
    {
        return {image: try decodeTiffRgbPreview(bytes, selected.tiffRgb, options),
                orientation: selected.orientation ? selected.orientation : 1,
                encodedBytes: selected.tiffRgb.encodedBytes,
                format: .TiffRgb}
    }

    if selected.orfSensorDirectory
    {
        var preview:     Preview
        var sensorError: Swag.Error
        catch
        {
            let sensor = try inspectOrfSensorPreview(bytes, selected.orfSensorDirectory, selected.orientation)
            preview = {image: try decodeDngSensorPreview(bytes, ref sensor, options, rasterSide, progress),
                       orientation: selected.orientation ? selected.orientation : 1,
                       encodedBytes: sensor.stripBytes, format: .Developed}
        } into sensorError

        if preview.format == .Developed
        {
            return #move preview
        }

        let cause = sensorError.value()
        if not selected.data.length or not (cause is UnsupportedFormatError or cause is InvalidFormatError)
        {
            try sensorError.raise()
        }
    }

    if selected.rafSensor
    {
        return try developRafPreview(bytes, options, rasterSide, progress)
    }

    if selected.panasonicSensor
    {
        return try developPanasonicPreview(bytes, options, rasterSide, progress)
    }

    if selected.nikonSensor
    {
        return try developNikonPreview(bytes, options, rasterSide, progress)
    }

    if selected.sonySensor
    {
        return try developSonyPreview(bytes, options, rasterSide, progress)
    }

    if selected.pentaxSensor
    {
        return try developPentaxPreview(bytes, options, rasterSide, progress)
    }

    if selected.canonSensor
    {
        return try developCanonPreview(bytes, options, rasterSide, progress)
    }

    if selected.canonSmall
    {
        return try developCanonSmallPreview(bytes, options, rasterSide)
    }

    if selected.epsonSensor
    {
        return try developEpsonPreview(bytes, options, rasterSide, progress)
    }

    if selected.dngSensorDirectory
    {
        let reader = Reader{bytes: bytes, littleEndian: bytes[0] == 'I'}
        if selected.dngLinear
        {
            let sensor = try inspectDngLinearPreview(ref reader, selected.dngProfileDirectory, selected.dngSensorDirectory)
            return {image: try decodeDngLinearPreview(bytes, ref sensor, options, rasterSide),
                    orientation: selected.orientation ? selected.orientation : 1,
                    encodedBytes: sensor.blocks.encodedBytes,
                    format: .Developed}
        }

        let sensor = try inspectDngSensorPreview(ref reader, selected.dngProfileDirectory, selected.dngSensorDirectory, selected.orientation)
        return {image: try decodeDngSensorPreview(bytes, ref sensor, options, rasterSide, progress),
                orientation: selected.orientation ? selected.orientation : 1,
                encodedBytes: sensor.data.length + sensor.blocks.encodedBytes + sensor.stripBytes,
                format: .Developed}
    }

    let offset = selected.data.offset
    let length = selected.data.length
    if offset > bytes.count or length < 2 or length > bytes.count - offset
    {
        fail InvalidFormatError{"camera RAW preview is outside the file"}
    }

    let stored = bytes[offset until offset + length]
    if not selected.repairJpegStart
    {
        return try decodeStoredJpeg(stored, selected, options, rasterSide)
    }

    var repaired: Array!{u8}
    repaired.add(stored)
    repaired[0] = 0xFF
    return try decodeStoredJpeg(repaired.toSlice(), selected, options, rasterSide)
}

// Decodes the JPEG that a file stores as its preview.
private func decodeStoredJpeg(jpeg: [..] const u8, selected: *const Candidate, options: DecodeOptions, rasterSide: u32)->Preview fail
    where result from nothing
{
    var result: #returntype
    if rasterSide and options.decodePixels
    {
        let longest = Math.max(selected.jpeg.width, selected.jpeg.height)
        let factor  = (longest + 7) / 8 >= rasterSide ? 8_u32 : (longest + 3) / 4 >= rasterSide ? 4_u32 : 0_u32
        if factor
        {
            discard try Jpg.decodeReduced(ref result.image, jpeg, factor, options)
        }
    }

    if not result.image.isValid()
    {
        result.image = #move try Jpg.decode(jpeg, options)
    }

    result.encodedBytes = selected.data.length
    if selected.orientation
    {
        result.orientation = selected.orientation
    }
    else if selected.jpeg.exif.length
    {
        let exif = selected.jpeg.exif
        if exif.offset <= jpeg.count and exif.length <= jpeg.count - exif.offset
        {
            let embedded = catch readTiffOrientation(jpeg[exif.offset until exif.offset + exif.length]) { return #move result }
            if embedded
            {
                result.orientation = embedded
            }
        }
    }

    return #move result
}
