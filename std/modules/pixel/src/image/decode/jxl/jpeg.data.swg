//! Format: JPEG reconstruction data of JPEG XL files (ISO/IEC 18181-2, jbrd box).
//! Role: Reads the markers, tables, and scans of the JPEG that a file was made from.

#global #[Swag.StrictSafety]
#global namespace Jxl
#global private

using Swag, Core, Core.Errors

const MaxMarkers       = 16384_u64
const MaxScans         = 1024_u64     // Every scan visits the whole picture.
const MaxBlockIndex    = 3_u32 << 26
const EndSymbol        = 256_u32     // Closes the symbols of a Huffman code.
const AppHeaderBytes   = 3_u64       // Marker byte and size.
internal const IccTag  = "ICC_PROFILE\0"
internal const ExifTag = "Exif\0\0"
internal const XmpTag  = "http://ns.adobe.com/xap/1.0/\0"

internal const MarkerFrame        = 0xC0_u32
internal const MarkerExtended     = 0xC1_u32
internal const MarkerProgressive  = 0xC2_u32
internal const MarkerHuffman      = 0xC4_u32
internal const MarkerRestart      = 0xD0_u32
internal const MarkerEnd          = 0xD9_u32
internal const MarkerScan         = 0xDA_u32
internal const MarkerQuantization = 0xDB_u32
internal const MarkerInterval     = 0xDD_u32
internal const MarkerApp          = 0xE0_u32
internal const MarkerComment      = 0xFE_u32
internal const MarkerGap          = 0xFF_u32     // Stands for bytes outside any segment.

// Tells where the content of an application segment is stored.
internal enum JpegSegmentKind
{
    Stored
    Icc
    Exif
    Xmp
}

internal struct JpegSegment
{
    kind:  JpegSegmentKind
    size:  u64
    bytes: Array!{u8}     // Everything after the 0xFF of the marker.
}

internal struct JpegQuantTable
{
    isWide: bool
    index:  u32
    isLast: bool     // Whether the table closes its segment.
}

internal struct JpegHuffmanCode
{
    slot:    u32     // Table index, plus 16 for the tables of high frequencies.
    isLast:  bool
    counts:  [17] u32
    symbols: Array!{u16}
}

internal struct JpegComponent
{
    id:    u32
    table: u32     // Position of its quantization table in the list.
}

internal struct JpegZeroRun
{
    block: u32
    count: u32
}

internal struct JpegScan
{
    count:      u32
    components: [3] u32
    highTables: [3] u32
    lowTables:  [3] u32
    first:      u32     // Spectral selection.
    last:       u32
    high:       u32     // Successive approximation.
    low:        u32
    resets:     Array!{u32}             // Blocks before which a run of empty blocks ends early.
    zeroRuns:   Array!{JpegZeroRun}     // Blocks that end with superfluous runs of zeros.
}

internal struct JpegData
{
    markers:    Array!{u8}
    apps:       Array!{JpegSegment}
    comments:   Array!{JpegSegment}
    gaps:       Array!{JpegSegment}     // Bytes between the segments.
    tables:     Array!{JpegQuantTable}
    components: Array!{JpegComponent}
    codes:      Array!{JpegHuffmanCode}
    scans:      Array!{JpegScan}
    tail:       Array!{u8}
    interval:   u32
    hasPadding: bool
    padding:    Array!{u8}     // Holds the bits that fill the last byte of every scan segment.
    firstPad:   u64            // Bits of `padding` before the first of them.
    lastPad:    u64
}

impl JpegData
{
    // Reads the content of a jbrd box: a bit field, then the bytes of the segments in a Brotli stream.
    internal mtd read(source: [..] const u8) fail
        where ends me
    {
        var input = BitInput{source: source}
        let gray  = try input.read(1) != 0
        try .readMarkers(ref input)
        try .readSegments(ref input)
        try .readTables(ref input, gray)
        try .readCodes(ref input)
        for ref scan in .scans
        {
            try .readScan(ref input, scan)
        }

        if .markers.contains(cast(u8, MarkerInterval))
        {
            .interval = try input.read(16)
        }

        for ref scan in .scans
        {
            try readScanBlocks(ref input, scan)
        }

        const TailTiers: [4] Tier = [{0, 0}, {8, 1}, {16, 257}, {22, 65793}]
        for ref gap in .gaps
        {
            gap.size = try input.read(16)
        }

        let tail = try input.tier(TailTiers)
        .hasPadding = try input.read(1) != 0
        if .hasPadding
        {
            let count = try input.read(24)
            let start = input.offset >> 3
            .firstPad = input.offset & 7
            .lastPad  = .firstPad + count
            try skipBits(ref input, count)
            .padding.add(source[start until (input.offset + 7) >> 3])
        }

        try input.align()
        try .readPayloads(source[input.offset >> 3 to], tail)
    }

    mtd readMarkers(input: *BitInput) fail
    {
        var marker: u32
        while marker != MarkerEnd
        {
            if .markers.count >= MaxMarkers
            {
                fail UnsupportedFormatError{"JPEG reconstruction data has too many markers"}
            }

            marker = 0xC0 + try input.read(6)
            .markers.add(cast(u8, marker))
            if marker & 0xF0 == MarkerApp
            {
                .apps.add({})
            }
            else if marker == MarkerComment
            {
                .comments.add({})
            }
            else if marker == MarkerScan
            {
                .scans.add({})
            }
            else if marker == MarkerGap
            {
                .gaps.add({})
            }
        }

        if not .scans.count
        {
            fail InvalidFormatError{"JPEG reconstruction data has no scan"}
        }

        if .scans.count > MaxScans
        {
            fail UnsupportedFormatError{"JPEG reconstruction data has too many scans"}
        }
    }

    mtd readSegments(input: *BitInput) fail
    {
        const Kinds:     [4] JpegSegmentKind = [.Stored, .Icc, .Exif, .Xmp]
        const KindTiers: [4] Tier = [{0, 0}, {0, 1}, {1, 2}, {2, 4}]
        for ref segment in .apps
        {
            let kind = try input.tier(KindTiers)
            if kind >= Kinds.count
            {
                fail InvalidFormatError{"JPEG reconstruction data has an unknown segment kind"}
            }

            segment.kind = Kinds[kind]
            segment.size = 1 + try input.read(16)
        }

        for ref segment in .comments
        {
            segment.size = 1 + try input.read(16)
        }
    }

    mtd readTables(input: *BitInput, gray: bool) fail
    {
        const TableTiers:   [4] Tier = [{0, 1}, {0, 2}, {0, 3}, {0, 4}]
        const Standard:     [3] u32  = [1, 2, 3]
        const RedGreenBlue: [3] u32  = ['R', 'G', 'B']
        let count = try input.tier(TableTiers)
        if count == 4
        {
            fail InvalidFormatError{"JPEG reconstruction data has too many quantization tables"}
        }

        for _ in count
        {
            .tables.add({isWide: try input.read(1) != 0, index: try input.read(2), isLast: try input.read(1) != 0})
        }

        let naming     = try input.read(2)
        let components = naming == 3 ? try input.tier(TableTiers) : (naming ? 3 : 1)
        if components != (gray ? 1 : 3)
        {
            fail InvalidFormatError{"JPEG reconstruction data has an invalid component count"}
        }

        for i in components
        {
            .components.add({id: naming == 3 ? try input.read(8) : (naming == 2 ? RedGreenBlue[i] : Standard[i])})
        }

        for ref component in .components
        {
            component.table = try input.read(2)
            if component.table >= .tables.count
            {
                fail InvalidFormatError{"JPEG reconstruction data names an unknown quantization table"}
            }
        }
    }

    mtd readCodes(input: *BitInput) fail
    {
        const CodeTiers:   [4] Tier = [{0, 4}, {3, 2}, {4, 10}, {6, 26}]
        const CountTiers:  [4] Tier = [{0, 0}, {0, 1}, {3, 2}, {8, 0}]
        const SymbolTiers: [4] Tier = [{2, 0}, {2, 4}, {4, 8}, {8, 1}]
        const MaxLowSymbol = 11_u32
        for _ in try input.tier(CodeTiers)
        {
            var code:  JpegHuffmanCode
            var total: u32
            let isHigh = try input.read(1)
            code.slot   = (isHigh << 4) | (try input.read(2))
            code.isLast = try input.read(1) != 0
            for ref count in code.counts
            {
                deref count = try input.tier(CountTiers)
                total       += deref count
            }

            if total > EndSymbol + 1
            {
                fail InvalidFormatError{"JPEG reconstruction data has an oversized Huffman code"}
            }

            var used: [EndSymbol + 1] bool
            for _ in total
            {
                let symbol = try input.tier(SymbolTiers)
                if symbol > EndSymbol or
                   used[symbol] or
                   (not isHigh and symbol > MaxLowSymbol and symbol != EndSymbol)
                {
                    fail InvalidFormatError{"JPEG reconstruction data has an invalid Huffman symbol"}
                }

                used[symbol] = true
                code.symbols.add(cast(u16, symbol))
            }

            // The code of all ones is reserved. An empty list stands for a segment without tables.
            if total and code.symbols[total - 1] != EndSymbol
            {
                fail InvalidFormatError{"JPEG reconstruction data has an unfinished Huffman code"}
            }

            .codes.add(#move code)
        }
    }

    mtd readScan(input: *BitInput, scan: *JpegScan) fail
    {
        const ComponentTiers: [4] Tier = [{0, 1}, {0, 2}, {0, 3}, {0, 4}]
        const PassTiers:      [4] Tier = [{0, 0}, {0, 1}, {0, 2}, {3, 3}]
        scan.count = try input.tier(ComponentTiers)
        if scan.count > .components.count
        {
            fail InvalidFormatError{"JPEG reconstruction scan has too many components"}
        }

        scan.first = try input.read(6)
        scan.last  = try input.read(6)
        scan.low   = try input.read(4)
        scan.high  = try input.read(4)
        for i in scan.count
        {
            scan.components[i] = try input.read(2)
            scan.highTables[i] = try input.read(2)
            scan.lowTables[i]  = try input.read(2)
            if scan.components[i] >= .components.count
            {
                fail InvalidFormatError{"JPEG reconstruction scan names an unknown component"}
            }
        }

        discard try input.tier(PassTiers)     // The last pass of the picture that the scan needs.
    }

    // Collects the stored bytes, and prepares the headers of the segments that come from elsewhere.
    mtd readPayloads(source: [..] const u8, tail: u32) fail
    {
        var total = cast(u64, tail)
        for app in .apps where app.kind == .Stored
        {
            total += app.size
        }

        for comment in .comments
        {
            total += comment.size
        }

        for gap in .gaps
        {
            total += gap.size
        }

        let stored = try Compress.Brotli.decompress(source, total)
        if stored.count != total
        {
            fail InvalidFormatError{"JPEG reconstruction data is incomplete"}
        }

        var bytes   = stored.toSlice()
        var profile = 0_u8
        for ref app in .apps
        {
            if app.kind == .Stored
            {
                bytes = try takeSegment(app, bytes)
                continue
            }

            let tag = app.kind == .Icc ? IccTag : (app.kind == .Exif ? ExifTag : XmpTag)
            app.bytes.add(cast(u8, MarkerApp + (app.kind == .Icc ? 2 : 1)))
            app.bytes.add(cast(u8, (app.size - 1) >> 8))
            app.bytes.add(cast(u8, (app.size - 1) & 0xFF))
            app.bytes.add(cast([..] const u8, tag))
            if app.kind == .Icc
            {
                profile += #wrap 1
                app.bytes.add(profile)
                app.bytes.add(0)
            }

            if app.bytes.count > app.size
            {
                fail InvalidFormatError{"JPEG reconstruction segment is smaller than its header"}
            }
        }

        for ref app in .apps where app.kind == .Icc
        {
            app.bytes[app.bytes.count - 1] = profile
        }

        for ref comment in .comments
        {
            bytes = try takeSegment(comment, bytes)
        }

        for ref gap in .gaps
        {
            gap.bytes.add(bytes[until gap.size])
            bytes = bytes[gap.size to]
        }

        .tail.add(bytes)
    }
}

func takeSegment(segment: *JpegSegment, bytes: [..] const u8)->[..] const u8 fail
    where result from bytes
    where ends segment.bytes
{
    let source = bytes[until segment.size]
    if source.count < AppHeaderBytes or Math.readBigEndian!{u16}(source, 1) != source.count - 1
    {
        fail InvalidFormatError{"JPEG reconstruction segment has a wrong size"}
    }

    segment.bytes.add(source)
    return bytes[segment.size to]
}

func skipBits(input: *BitInput, count: u32) fail
{
    if count > input.remaining()
    {
        fail InvalidFormatError{"JPEG XL bitstream is truncated"}
    }

    input.offset += count
}

// Reads the blocks of a scan that a plain encoder would have written differently.
func readScanBlocks(input: *BitInput, scan: *JpegScan) fail
{
    const CountTiers: [4] Tier = [{0, 0}, {2, 1}, {4, 4}, {16, 20}]
    const BlockTiers: [4] Tier = [{0, 0}, {3, 1}, {5, 9}, {28, 41}]
    const RunTiers:   [4] Tier = [{0, 1}, {2, 2}, {4, 5}, {8, 20}]
    const MaxRuns = 4_u32

    // Returns the block at the coded distance from `next`, the first possible one.
    func readBlock(input: *BitInput, next: u32)->u32 fail
    {
        let block = next + try input.tier(BlockTiers)
        if block >= MaxBlockIndex
        {
            fail InvalidFormatError{"JPEG reconstruction scan names an invalid block"}
        }

        return block
    }

    var next = 0_u32
    for _ in try input.tier(CountTiers)
    {
        let block = try readBlock(input, next)
        scan.resets.add(block)
        next = block + 1
    }

    next = 0
    for _ in try input.tier(CountTiers)
    {
        let count = try input.tier(RunTiers)
        let block = try readBlock(input, next)
        if count > MaxRuns
        {
            fail InvalidFormatError{"JPEG reconstruction scan has too many runs of zeros"}
        }

        scan.zeroRuns.add({block, count})
        next = block + 1
    }
}
