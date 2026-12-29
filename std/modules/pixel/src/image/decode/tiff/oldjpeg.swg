//! Format: Tagged Image File Format (TIFF) decoder component.
//! Supported: Baseline JPEG strips of TIFF 6.0, with their tables in separate fields or in an interchange stream,
//! interleaved or in separate planes, and strips that are complete streams.
//! Role: This file rebuilds one complete JPEG stream from the fields and the strips of a page.
//
#global namespace Tiff
#global #[Swag.StrictSafety]

using Core, Core.Errors

private const TableIds    = 4_u32
private const LengthBytes = 16_u64

// Tables of the page. Components can share one by pointing to the same offset.
private struct TableSet
{
    offsets: [TableIds] u64
    count:   u32
}

private impl TableSet
{
    mtd add(offset: u64)->u32
    {
        for i in .count where .offsets[i] == offset
        {
            return i
        }

        .offsets[.count] = offset
        .count += 1
        return .count - 1
    }
}

private func beginSegment(output: *Array!{u8}, marker: u8, length: u64)
    where ends output
{
    output.add([0xFF_u8, marker, cast(u8, (length >> 8) & 0xFF), cast(u8, length & 0xFF)])
}

private func addHuffmanTables(output: *Array!{u8}, file: FileLayout, tables: TableSet, class: u8) fail
    where ends output
    where output apart from file
{
    const DefineHuffman = 0xC4_u8
    for id in tables.count
    {
        let lengths = try file.view(tables.offsets[id], LengthBytes)
        var symbols = 0_u64
        for length in lengths
        {
            symbols += length
        }

        let bytes = try file.view(tables.offsets[id], LengthBytes + symbols)
        beginSegment(output, DefineHuffman, 3 + bytes.count)
        output.add(class << 4 | cast(u8, id))
        output.add(bytes)
    }
}

private const StartOfImage  = 0xD8_u8
private const EndOfImage    = 0xD9_u8
private const StartOfScan   = 0xDA_u8
private const DefineRestart = 0xDD_u8

// Removes the end marker, or the restart marker that this page adds between strips.
private func scanBytes(strip: [..] const u8)->[..] const u8
{
    const FirstRestart = 0xD0
    let count = strip.count
    if count < 2 or strip[count - 2] != 0xFF
    {
        return strip
    }

    let marker = strip[count - 1]
    return marker >= FirstRestart and marker <= EndOfImage and marker != StartOfImage ? strip[until count - 2] : strip
}

private func startsWithMarker(bytes: [..] const u8, marker: u8)->bool => bytes.count >= 2 and bytes[0] == 0xFF and bytes[1] == marker

private struct Component
{
    id:     u8
    tables: u8     // Huffman tables for DC and AC coefficients.
    horizontal, vertical: u32
}

// Everything that precedes the entropy-coded data of a page.
private struct StreamHeader
{
    segments:   Array!{u8}             // Tables and frame.
    scan:       [..] const u8 = []     // Body of the scan segment.
    components: [3] Component
    count:      u32     // Components of the frame.
    interval:   u32
    hasAdobe:   bool     // An Adobe segment states the color transform.
}

private impl StreamHeader
{
    // Reads the marker segments at the start of `bytes`. Returns the offset of the data after them.
    mtd read(bytes: [..] const u8)->u64 fail
        where .scan keeps bytes
        where ends .segments
        where .segments apart from bytes
    {
        var offset = 0_u64
        while bytes.count - offset >= 2 and bytes[offset] == 0xFF
        {
            let marker = bytes[offset + 1]
            if marker == 0xFF
            {
                offset += 1
                continue
            }

            if marker == StartOfImage
            {
                offset += 2
                continue
            }

            if marker < 0xC0 or marker == EndOfImage or bytes.count - offset < 4
            {
                break
            }

            let size = cast(u64, bytes[offset + 2]) << 8 | bytes[offset + 3]
            if size < 2 or size > bytes.count - offset - 2
            {
                fail InvalidFormatError{"TIFF JPEG segment exceeds its stream"}
            }

            let segment = bytes[offset until offset + 2 + size]
            let body    = segment[4 until]
            offset += 2 + size
            switch marker
            {
            case StartOfScan:
                .scan = body
                return offset

            case DefineRestart:
                if body.count != 2
                {
                    fail InvalidFormatError{"TIFF JPEG restart interval has an invalid size"}
                }

                .interval = cast(u32, body[0]) << 8 | body[1]

            case 0xC0, 0xC1, 0xC2:
                try .readFrame(body)
                .segments.add(segment)

            default:
                .hasAdobe = .hasAdobe or marker == 0xEE
                .segments.add(segment)
            }
        }

        return offset
    }

    mtd readFrame(body: [..] const u8) fail
    {
        const FixedBytes = 6_u64
        let count = body.count < FixedBytes ? 0_u32 : cast(u32, body[5])
        if .count or not count or count > .components.count or body.count != FixedBytes + 3 * count
        {
            fail UnsupportedFormatError{"unsupported old-style JPEG layout in TIFF"}
        }

        .count = count
        for i in count
        {
            let entry      = body[FixedBytes + 3 * i until]
            let horizontal = cast(u32, entry[1] >> 4)
            let vertical   = cast(u32, entry[1] & 15)
            if not horizontal or horizontal > 4 or not vertical or vertical > 4
            {
                fail InvalidFormatError{"TIFF JPEG sampling factor is invalid"}
            }

            .components[i] = {entry[0], 0, horizontal, vertical}
        }
    }
}

// Tells whether an interchange stream has entropy-coded data after its headers.
func holdsJpegScan(interchange: [..] const u8)->bool fail
{
    var header: StreamHeader
    let end = try header.read(interchange)
    return header.scan.count != 0 and interchange.count - end > 2
}

impl BlockReader
{
    // Reads the frame and tables of a page that stores them in its fields.
    private mtd const readJpegFields(directory: *const Directory, header: *StreamHeader) fail
        where ends header.segments
        where header.segments apart from me, directory
    {
        const QuantizerBytes  = 64_u64
        const DefineQuantizer = 0xDB_u8
        const BaselineFrame   = 0xC0_u8
        const ExtendedFrame   = 0xC1_u8
        const BaselineProcess = 1
        let file       = .file
        let components = .samples.samples
        let quantizers = directory.find(TAG_JPEG_QUANTIZERS)
        let dcTables   = directory.find(TAG_JPEG_DC_TABLES)
        let acTables   = directory.find(TAG_JPEG_AC_TABLES)
        let process    = try directory.readScalar(file, TAG_JPEG_PROCESS, BaselineProcess)
        if not quantizers or
           not dcTables or
           not acTables or
           process != BaselineProcess or
           components > 3 or
           .width > Swag.U16.Max or
           .height > Swag.U16.Max
        {
            fail UnsupportedFormatError{"unsupported old-style JPEG layout in TIFF"}
        }

        var sets:      [3] TableSet
        var selectors: [3, 3] u8
        for field, kind in [quantizers, dcTables, acTables]
        {
            let offsets = try file.readValues(field)
            if offsets.count < components
            {
                fail InvalidFormatError{"TIFF JPEG tables are incomplete"}
            }

            for component in components
            {
                selectors[kind, component] = cast(u8, sets[kind].add(offsets.read(component)))
            }
        }

        var chroma: ChromaLayout
        chroma.horizontal, chroma.vertical = 1
        if .samples.photometric == PHOTO_YCBCR
        {
            chroma = try parseChroma(file, directory)
        }

        let output = ref header.segments
        for id in sets[0].count
        {
            beginSegment(output, DefineQuantizer, 3 + QuantizerBytes)
            output.add(cast(u8, id))
            output.add(try file.view(sets[0].offsets[id], QuantizerBytes))
        }

        try addHuffmanTables(output, file, sets[1], 0)
        try addHuffmanTables(output, file, sets[2], 1)

        // Baseline frames select at most two Huffman tables of each class.
        let extended = sets[1].count > 2 or sets[2].count > 2
        beginSegment(output, extended ? ExtendedFrame : BaselineFrame, 8 + 3 * cast(u64, components))
        output.add([8_u8, cast(u8, .height >> 8), cast(u8, .height & 0xFF), cast(u8, .width >> 8), cast(u8, .width & 0xFF), cast(u8, components)])
        for i in components
        {
            let target = ref header.components[i]
            target.id         = cast(u8, i + 1)
            target.tables     = (selectors[1, i] << 4) | selectors[2, i]
            target.horizontal = i ? 1_u32 : chroma.horizontal
            target.vertical   = i ? 1_u32 : chroma.vertical
            output.add([target.id, cast(u8, (target.horizontal << 4) | target.vertical), selectors[0, i]])
        }

        header.count    = components
        header.interval = try directory.readScalar(file, TAG_JPEG_RESTART, 0)
    }

    // Returns the restart interval of a scan whose strips each restart the predictors.
    private mtd const stripInterval(header: *const StreamHeader, scanned: u32, first: *const Component, rowsPerStrip: u64)->u64 fail
    {
        const BlockSide = 8_u64
        var horizontal, vertical = 1_u64
        for i in header.count
        {
            horizontal = Math.max(horizontal, cast(u64, header.components[i].horizontal))
            vertical   = Math.max(vertical, cast(u64, header.components[i].vertical))
        }

        // A scan of one component codes its blocks in rows, whatever its sampling.
        var width      = .width
        var unitWidth  = BlockSide * horizontal
        var unitHeight = BlockSide * vertical
        if scanned == 1
        {
            width      = (.width * first.horizontal + horizontal - 1) / horizontal
            unitWidth  = BlockSide
            unitHeight = unitHeight / first.vertical
        }

        let units = (width + unitWidth - 1) / unitWidth * (rowsPerStrip / unitHeight)
        if rowsPerStrip % unitHeight or
           not units or
           units > Swag.U16.Max or
           (header.interval and header.interval != units)
        {
            fail UnsupportedFormatError{"unsupported old-style JPEG layout in TIFF"}
        }

        return units
    }

    // Old pages can state the levels of their samples, which a JPEG stream cannot.
    mtd readJpegLevels(directory: *const Directory) fail
    {
        let stream = try .encodedBlock(0)
        var header: StreamHeader
        discard try header.read(stream)
        if .samples.photometric != PHOTO_YCBCR or header.hasAdobe or header.count != 3
        {
            return
        }

        let usual  = ChromaLayout{horizontal: 1, vertical: 1}
        var stated = usual
        try directory.readReals(.file, TAG_YCC_COEFFICIENTS, stated.coefficients)
        try directory.readReals(.file, TAG_REFERENCE_LEVELS, stated.levels)
        var isFinite = true
        for value in stated.coefficients
        {
            isFinite = isFinite and Math.isFinite(value)
        }

        for value in stated.levels
        {
            isFinite = isFinite and Math.isFinite(value)
        }

        if isFinite and
           stated.coefficients[1] and
           stated.levels[0] != stated.levels[1] and
           stated.levels[2] != stated.levels[3] and
           stated.levels[4] != stated.levels[5]
        {
            .chroma = stated
            for value, i in usual.coefficients
            {
                .leveled = .leveled or Math.abs(value - stated.coefficients[i]) > 0.001
            }

            for value, i in usual.levels
            {
                .leveled = .leveled or Math.abs(value - stated.levels[i]) > 0.5
            }
        }
    }

    // Finds how the JPEG data of a page is stored, and assembles a page that is not one stream already.
    // `rowsPerStrip` is the declared height of each strip, and `planes` counts the separate planes.
    mtd openOldJpeg(directory: *const Directory, interchange: [..] const u8, rowsPerStrip: u64, planes: u32) fail
        where ends .rebuilt
    {
        let strips = .offsets.count
        if not interchange.count and planes == 1
        {
            var complete = 0_u64
            for index in strips
            {
                complete += cast(u64, startsWithMarker(try .file.view(.offsets.read(index), .counts.read(index)), StartOfImage))
            }

            if complete == strips
            {
                // Each strip is a picture of its own rows.
                .blockHeight = strips == 1 ? .height : rowsPerStrip
                .rows        = (.height - 1) / .blockHeight + 1
                if strips != .rows
                {
                    fail InvalidFormatError{"invalid strip data"}
                }

                return
            }
        }

        .rebuilt = try .assembleJpeg(directory, interchange, rowsPerStrip, planes)
    }

    // Returns one complete stream for a page that has its tables, its frame and its scans in several places.
    private mtd const assembleJpeg(directory: *const Directory, interchange: [..] const u8, rowsPerStrip: u64, planes: u32)->Array!{u8} fail
        where result from nothing
    {
        let strips = .offsets.count
        var header: StreamHeader
        discard try header.read(interchange)
        let leading = try .file.view(.offsets.read(0), .counts.read(0))
        var skipped = header.scan.count ? 0_u64 : try header.read(leading)
        if not header.count
        {
            try .readJpegFields(directory, ref header)
        }

        let perPlane = strips / planes
        if strips % planes or
           (planes != 1 and header.count != planes) or
           (perPlane > 1 and perPlane != (.height + rowsPerStrip - 1) / rowsPerStrip)
        {
            fail UnsupportedFormatError{"unsupported old-style JPEG layout in TIFF"}
        }

        var output: #returntype
        output.add([0xFF_u8, StartOfImage])
        output.add(header.segments.toSlice())
        for plane in planes
        {
            let first = plane * perPlane
            if plane
            {
                // A later plane can start with its own scan segment.
                header.scan = []
                skipped     = try header.read(try .file.view(.offsets.read(first), .counts.read(first)))
            }

            let scanned  = planes == 1 ? header.count : 1_u32
            let source   = ref header.components[plane]
            let interval = perPlane > 1 ? try .stripInterval(ref header, scanned, source, rowsPerStrip) : cast(u64, header.interval)
            if interval
            {
                beginSegment(ref output, DefineRestart, 4)
                output.add([cast(u8, interval >> 8), cast(u8, interval & 0xFF)])
            }

            if header.scan.count
            {
                beginSegment(ref output, StartOfScan, 2 + header.scan.count)
                output.add(header.scan)
            }
            else
            {
                beginSegment(ref output, StartOfScan, 6 + 2 * cast(u64, scanned))
                output.add(cast(u8, scanned))
                for i in scanned
                {
                    let component = ref header.components[plane + i]
                    output.add([component.id, component.tables])
                }

                output.add([0_u8, 63, 0])
            }

            for index in perPlane
            {
                if index
                {
                    output.add([0xFF_u8, 0xD0 + cast(u8, (index - 1) % 8)])
                }

                let strip = try .file.view(.offsets.read(first + index), .counts.read(first + index))
                output.add(scanBytes(strip[(index ? 0_u64 : skipped) until]))
            }
        }

        output.add([0xFF_u8, EndOfImage])
        return output
    }
}
