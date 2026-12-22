//! Format: Tagged Image File Format (TIFF) decoder component.
//! Supported: Baseline JPEG strips of TIFF 6.0, with their quantization and Huffman tables in separate fields.
//! Role: This file rebuilds one complete JPEG stream from the fields and the strips of a page.
//
#global namespace Tiff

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
{
    output.add([0xFF_u8, marker, cast(u8, (length >> 8) & 0xFF), cast(u8, length & 0xFF)])
}

private func addHuffmanTables(output: *Array!{u8}, file: FileLayout, tables: TableSet, class: u8) fail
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

// Removes the end marker, or the restart marker that this page adds between strips.
private func scanBytes(strip: [..] const u8)->[..] const u8
{
    const FirstRestart = 0xD0
    const EndOfImage   = 0xD9
    let count = strip.count
    if count < 2 or strip[count - 2] != 0xFF
    {
        return strip
    }

    let marker = strip[count - 1]
    return marker >= FirstRestart and marker <= EndOfImage and marker != 0xD8 ? strip[until count - 2] : strip
}

impl BlockReader
{
    // Builds the stream of a page whose strips hold only entropy-coded data. `rowsPerStrip` is
    // the declared height of each strip.
    mtd rebuildOldJpeg(directory: *const Directory, rowsPerStrip: u64) fail
    {
        const QuantizerBytes  = 64_u64
        const DefineQuantizer = 0xDB_u8
        const BaselineFrame   = 0xC0_u8
        const ExtendedFrame   = 0xC1_u8
        const DefineRestart   = 0xDD_u8
        const StartOfScan     = 0xDA_u8
        const BaselineProcess = 1
        const McuSide         = 8_u64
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
           .planar or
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

        // Each strip restarts the predictors, exactly like a restart interval.
        let mcuHeight  = McuSide * chroma.vertical
        let mcusPerRow = (.width + McuSide * chroma.horizontal - 1) / (McuSide * chroma.horizontal)
        let strips     = .offsets.count
        var interval   = cast(u64, try directory.readScalar(file, TAG_JPEG_RESTART, 0))
        if strips > 1
        {
            let stripMcus = mcusPerRow * (rowsPerStrip / mcuHeight)
            if rowsPerStrip % mcuHeight or
               strips != (.height + rowsPerStrip - 1) / rowsPerStrip or
               stripMcus > Swag.U16.Max or
               (interval and interval != stripMcus)
            {
                fail UnsupportedFormatError{"unsupported old-style JPEG layout in TIFF"}
            }

            interval = stripMcus
        }

        let output = ref .rebuilt
        output.add([0xFF_u8, 0xD8])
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
        for component in components
        {
            let factors = component ? 0x11_u8 : cast(u8, (chroma.horizontal << 4) | chroma.vertical)
            output.add([cast(u8, component + 1), factors, selectors[0, component]])
        }

        if interval
        {
            beginSegment(output, DefineRestart, 4)
            output.add([cast(u8, interval >> 8), cast(u8, interval & 0xFF)])
        }

        beginSegment(output, StartOfScan, 6 + 2 * cast(u64, components))
        output.add(cast(u8, components))
        for component in components
        {
            output.add([cast(u8, component + 1), (selectors[1, component] << 4) | selectors[2, component]])
        }

        output.add([0_u8, 63, 0])
        for index in strips
        {
            if index
            {
                output.add([0xFF_u8, 0xD0 + cast(u8, (index - 1) % 8)])
            }

            output.add(scanBytes(try file.view(.offsets.read(index), .counts.read(index))))
        }

        output.add([0xFF_u8, 0xD9])
        .embedded = output.toSlice()
    }
}
