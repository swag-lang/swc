//! Format: Joint Photographic Experts Group (JPEG) decoder component.
//! Supported: Sequential, progressive and lossless grayscale, YCbCr, RGB, and CMYK or YCCK images.
//! Not supported: Arithmetic-coded lossless and hierarchical JPEG, and unsupported chroma sampling layouts.
//! Role: This file owns marker parsing, component metadata, and top-level decoding.
//
#global namespace Jpg
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors

private const DecoderFormat: ImageFormat = {"JPEG - Joint Photographic Experts Group", ".jpg;.jpeg;.jpe;.jfif;.jif;.jfi;.jps;.pjp;.pjpeg"}

// Reports whether the filename extension selects the built-in JPEG decoder.
public func matchesFileName(fileName: string)->bool => DecoderFormat.matches(fileName)

private
{
    // Marker lookahead may return four bytes before the current input window.
    internal const PushbackBytes   = 4
    internal const NoScan          = Swag.U32.Max
    internal const InBufSize       = 4096
    internal const MaxComponents   = 4
    internal const MaxQuantTables  = 4
    internal const MaxHuffTables   = 8
    internal const MaxBlocksPerMcu = 10
    internal const MaxCompsInScan  = 4
    internal const GrayScale       = 0
    internal const YH1V1           = 1
    internal const YH2V1           = 2
    internal const YH1V2           = 3
    internal const YH2V2           = 4
    internal const RGBH1V1         = 5
    internal const CmykH1V1        = 6
    internal const YGeneric        = 7
    internal const CmykGeneric     = 8
    internal const RgbGeneric      = 9
    const Failed                   = -1
    internal const ConstBits       = 13_u32
    internal const Pass1Bits       = 2_u32
    const Fix_0_298631336          = 2446
    const Fix_0_390180644          = 3196
    const Fix_0_541196100          = 4433
    const Fix_0_765366865          = 6270
    const Fix_0_899976223          = 7373
    const Fix_1_175875602          = 9633
    const Fix_1_501321110          = 12299
    const Fix_1_847759065          = 15137
    const Fix_1_961570560          = 16069
    const Fix_2_053119869          = 16819
    const Fix_2_562915447          = 20995
    const Fix_3_072711026          = 25172

    internal const HuffLookupBits        = 8
    const HuffLookupCount                = 1 << HuffLookupBits
    internal const BaselineAcLookupBits  = 10
    internal const BaselineAcLookupCount = 1 << BaselineAcLookupBits

    // Fixed-point chroma-to-colour coefficients, in 16.16. The rounding of each one is part of
    // the decoded value, so the scalar and vector paths must read them from here.
    internal const FixCrToR = cast(s32, ((1.40200 / 2) * (1 << 16) + 0.5))
    internal const FixCbToB = cast(s32, ((1.77200 / 2) * (1 << 16) + 0.5))
    internal const FixCrToG = cast(s32, -((0.71414 / 2) * (1 << 16) + 0.5))
    internal const FixCbToG = cast(s32, -((0.34414 / 2) * (1 << 16) + 0.5))

    // One decoding table of a scan.
    //
    // An eight-bit prefix indexes `lookUp`. Baseline AC instead uses a wider table whose
    // entries may also hold the signed coefficient and total bits of a short code plus its
    // amplitude. Both formats place the raw symbol and code length in the low bytes, and a
    // negative entry selects a subtree for a long code.
    internal struct HuffTables
    {
        lookUp:     [HuffLookupCount] s32
        baselineAc: [BaselineAcLookupCount] s32
        tree:       [512] s32
        ready:      bool
    }

    // The blocks of a component.
    internal struct CoeffBuf
    {
        first:     u64     // Its first block, among those of every component.
        blockNumX: s32
        blockNumY: s32
    }

    #[Swag.Incomplete]
    internal enum Marker
    {
        M_SOF0  = 0xC0
        M_SOF1  = 0xC1
        M_SOF2  = 0xC2
        M_SOF3  = 0xC3
        M_SOF5  = 0xC5
        M_SOF6  = 0xC6
        M_SOF7  = 0xC7
        M_JPG   = 0xC8
        M_SOF9  = 0xC9
        M_SOF10 = 0xCA
        M_SOF11 = 0xCB
        M_SOF13 = 0xCD
        M_SOF14 = 0xCE
        M_SOF15 = 0xCF
        M_DHT   = 0xC4
        M_DAC   = 0xCC
        M_RST0  = 0xD0
        M_RST1  = 0xD1
        M_RST2  = 0xD2
        M_RST3  = 0xD3
        M_RST4  = 0xD4
        M_RST5  = 0xD5
        M_RST6  = 0xD6
        M_RST7  = 0xD7
        M_SOI   = 0xD8
        M_EOI   = 0xD9
        M_SOS   = 0xDA
        M_DQT   = 0xDB
        M_DNL   = 0xDC
        M_DRI   = 0xDD
        M_DHP   = 0xDE
        M_EXP   = 0xDF
        M_APP0  = 0xE0
        M_APP15 = 0xEF
        M_JPG0  = 0xF0
        M_SOF55 = 0xF7     // The frame of a JPEG-LS image.
        M_JPG13 = 0xFD
        M_COM   = 0xFE
        M_TEM   = 0x01
        M_ERROR = 0x100
    }

    const ExtendOff: [17] s32 = [
        0,
        (-1 << 1) + 1, (-1 << 2) + 1, (-1 << 3) + 1, (-1 << 4) + 1,
        (-1 << 5) + 1, (-1 << 6) + 1, (-1 << 7) + 1, (-1 << 8) + 1,
        (-1 << 9) + 1, (-1 << 10) + 1, (-1 << 11) + 1, (-1 << 12) + 1,
        (-1 << 13) + 1, (-1 << 14) + 1, (-1 << 15) + 1, (-1 << 16) + 1]

    internal const ExtendTest: [17] s32 = [
        0, 0x0001, 0x0002, 0x0004, 0x0008, 0x0010, 0x0020,
        0x0040, 0x0080, 0x0100, 0x0200, 0x0400, 0x0800,
        0x1000, 0x2000, 0x4000, 0x8000]

    // Maps the wire zigzag order into the layout used by the first IDCT pass.
    internal const ZigzagToTransposed: [64] u32 = [
        0, 8, 1, 2, 9, 16, 24, 17, 10, 3, 4, 11, 18, 25, 32, 40,
        33, 26, 19, 12, 5, 6, 13, 20, 27, 34, 41, 48, 56, 49, 42, 35,
        28, 21, 14, 7, 15, 22, 29, 36, 43, 50, 57, 58, 51, 44, 37, 30,
        23, 31, 38, 45, 52, 59, 60, 53, 46, 39, 47, 54, 61, 62, 55, 63]

    #[Inline]
    {
        internal func descale(x: s32, n: u32)->s32 => cast(s32, ((x + (1_s32 << (n - 1))) >> n))
        internal func clamp(i: s32)->u8 => cast(u8, ((i & cast #bit (s32, 0xFFFFFF00)) ? ((~i >> 31) & 0xFF) : i))

        internal func extendSign(r: u32, s: s32)->s32
        {
            let value    = cast(s32, r)
            let negative = (value - ExtendTest[s]) >> 31
            return value + (negative & ExtendOff[s])
        }

        internal func rol(i, j: u32)->u32 => Math.rol(i, cast(u8, j & 31))
    }
}

// A caller cancelled the task that was decoding these pixels.
internal struct DecodeCancelledError
{
    using base: Swag.BaseError
}

internal func checkDecodeCancellation() fail
{
    if Swag.isCancelled()
    {
        fail DecodeCancelledError{"JPEG decoding stopped after a cancellation request"}
    }
}

// Tables and the DC predictor for one block position in a baseline MCU.
internal struct BaselineBlock
{
    dc, ac:    u32     // Their Huffman tables.
    quant:     u32
    component: u32
}

// What the workers of an image read of its decoder.
internal struct ScanTables
{
    h:              [MaxHuffTables] HuffTables
    quant:          [MaxQuantTables][64] s16
    mcuOrg:         [MaxBlocksPerMcu] u32
    blocksPerMcu:   u32
    baselineBlocks: [MaxBlocksPerMcu] BaselineBlock
    planes:         [MaxComponents] CoeffBuf
    coefficients:   Array!{s16}     // Sixty-four for each block, component after component.
}

// The frame and scan headers that the entropy-coded data of a scan depends on.
internal struct ScanState
{
    compSampH:       [MaxComponents] s32
    compSampV:       [MaxComponents] s32
    compList:        [MaxCompsInScan] u32
    compDcTab:       [MaxComponents] s32
    compAcTab:       [MaxComponents] s32
    compsInFrame:    s32
    compsInScan:     u32
    mcusPerRow:      s32
    mcusPerCol:      s32
    spectralStart:   s32
    spectralEnd:     s32
    successiveLow:   s32
    successiveHigh:  s32
    entropyStart:    s32
    progressiveFlag: bool     // Whether every scan fills coefficients before the first row renders.
    sequentialFlag:  bool     // Whether each of these scans holds complete blocks.
    arithmeticFlag:  bool
    conditioning:    ArithmeticConditioning
}

// Decodes baseline and progressive JPEG image data.
//
// The decoder is opaque and reusable only through its public decoding operations.
#[Opaque, Swag.ReflectPublic]
internal struct Decoder
{
    // Decoding state of one image: the entropy-coded bit cursor, the frame and scan tables,
    // and the coefficient and scanline buffers. Decode through the module entry points;
    // nothing here survives the call.

    private
    {
        #[Swag.View]
        stream: [..] const u8 = []

        imageSizeX:          s32
        imageSizeY:          s32
        streamSeek:          s32
        bitBuf:              u32
        entropyBits:         u64
        entropyCount:        s32
        bitSyntheticMask:    u32
        lastBitsSynthetic:   bool
        lastCharSynthetic:   bool
        lastMarkerSynthetic: bool
        bitsLeft:            s32
        inBufOfs:            u32     // Next byte of `inBuf`.
        inBufLeft:           s32
        temFlag:             s32
        eofReached:          s32
        totalBytesRead:      s32
        restartInterval:     s32
        scanType:            s32
        maxBlocksPerMcu:     s32
        maxMcuSizeX:         s32
        maxMcuSizeY:         s32
        maxMcusPerRow:       s32
        maxMcusPerCol:       s32
        maxBlocksPerRow:     s32
        totalLinesLeft:      s32
        mcuLinesLeft:        s32
        eobRun:              s32
        restartsLeft:        s32
        nextRestartNum:      s32

        destBytesPerPixel:        s32
        realDestBytesPerScanLine: s32
        destBytesPerScanLine:     s32

        acceptMetadata:       bool
        losslessFlag:         bool
        precision:            s32     // Bits of a stored sample.
        hasAdobeMarker:       bool
        scanHeaderReady:      bool
        mapCmyk:              bool
        simpleCmyk:           bool
        cmykMasks:            [4] u8
        cmykSamples:          [4][256] u8
        hasCmykColorKey:      bool
        cmykColorKeyCanMatch: bool
        cmykColorKeyMinimum:  [4] u8
        cmykColorKeyMaximum:  [4] u8
        hasJfifMarker:        bool
        adobeTransform:       u8

        inBuf:       [PushbackBytes + InBufSize + 128] u8
        compQuant:   [MaxComponents] u32
        compIdent:   [MaxComponents] s32
        compBlocksH: [MaxComponents] s32
        compBlocksV: [MaxComponents] s32
        blockMcuY:   [MaxComponents] s32
        lastDcVal:   [MaxComponents] s32

        huffNum:  [MaxHuffTables][17] u8      // Codes of each length.
        huffVal:  [MaxHuffTables][256] u8     // Their symbols.
        hasHuff:  [MaxHuffTables] bool        // Whether the stream defines the table.
        hasQuant: [MaxQuantTables] bool

        using tables: ScanTables
        using scan:   ScanState

        laneMcuRow: s32

        scanIndex:        u32 = NoScan     // Place of a queued scan.
        previousScan:     u32 = NoScan     // Place of the scan that this one refines.
        previousScanRows: bool             // Whether both scans have the same rows.

        nonzeroAc:  Array!{u64}     // Occupied AC positions in zigzag order for each block, while scans fill them.
        scanLine0:  Array!{u8}
        scanLine1:  Array!{u8}
        sampleBuf:  Array!{u8}
        decOptions: DecodeOptions
        metadata:   Array!{ImageMetadata}
        keepsInks:  bool     // The four channels hold the light that each ink leaves.
    }
}

impl Decoder
{
    // The other operations render eight-bit samples of the discrete cosine transform.
    mtd requireStandardFrame() fail
    {
        if .needsPlanes()
        {
            fail UnsupportedFormatError{"this operation reads eight-bit JPEG frames with a discrete cosine transform"}
        }
    }

    mtd init(buffer: [..] const u8, options: DecodeOptions) fail
        where .stream keeps buffer
        where ends .metadata
    {
        .decOptions = options
        .stream     = buffer

        .prepareInBuffer()
        .primeMarkerBits()
        try .locateSofMarker()
    }

    mtd start() fail
        where ends .metadata
        where ends .coefficients
        where ends .nonzeroAc
        where ends .scanLine0
        where ends .scanLine1
        where ends .sampleBuf
        where lends me
    {
        if .decOptions.keepJpegRgbSamples and .compsInFrame == 3
        {
            // APP14 can follow the frame marker. Resolve the first scan header before
            // choosing how to interpret the components.
            if not try .locateSosMarker()
            {
                fail InvalidFormatError{"unexpected marker"}
            }

            .scanHeaderReady = true
        }

        // A sequential image can store its components in separate scans, which leaves no complete row
        // before the last one. Its scans fill the coefficients of the image, like progressive ones.
        if not .progressiveFlag and .compsInFrame > 1
        {
            if not .scanHeaderReady and not try .locateSosMarker()
            {
                fail InvalidFormatError{"unexpected marker"}
            }

            .scanHeaderReady = true
            .sequentialFlag  = .compsInScan != .compsInFrame
            .progressiveFlag = .sequentialFlag
        }

        try .initFrame()

        // A geometry probe needs the frame and first scan headers. Pixels and metadata can
        // depend on later scans, so requests for either still read the progressive stream.
        if .progressiveFlag and (.decOptions.decodePixels or .decOptions.decodeMetadata)
        {
            try .initProgressive()
        }
        else
        {
            try .initFirstScan()
        }
    }

    // Decodes the next lines to `rows`, which end with the first of them. `Clip` tells that the last MCU goes past the end of a row.
    private mtd decodeRows!{Rgb: bool}(source: maybe *const ScanTables, lanes: maybe *const JoinedLanes, rows: Swag.Tile!{u8}, direct, clipTail: bool) fail
        where ends .metadata
        where .metadata apart from source, lanes, rows
    {
        for index in rows.count().reversed()
        {
            let row = rows[index]
            if not direct
            {
                Slice.copy(row, try .decodeScanLine!{Rgb}(source, lanes)[until row.count])
                continue
            }

            // One row of chroma samples can give two lines at once.
            try .prepareLine(source, lanes)
            if .isFirstOfPair()
            {
                if index
                {
                    .convertPair!{Rgb}(row, rows[index - 1], clipTail)
                }
                else
                {
                    .convertPair!{Rgb}(row, .scanLine1.toSlice(), clipTail)
                }
            }
            else if not .isSecondOfPair()
            {
                .convertLine!{Rgb}(row, clipTail)
            }

            .finishLine()
        }
    }

    // Decodes the next lines to `rows`, from the last one.
    mtd decodeGrayPixels(source: maybe *const ScanTables, lanes: maybe *const JoinedLanes, rows: Swag.Tile!{u8}) fail
        where ends .metadata
        where .metadata apart from source, lanes, rows
    {
        try .decodeRows!{false}(source, lanes, rows, .destBytesPerScanLine == .realDestBytesPerScanLine, false)
    }

    // Decodes the next lines as [[decodeGrayPixels]] does, with three or four bytes for each pixel.
    mtd decodePixels!{Rgb: bool}(source: maybe *const ScanTables, lanes: maybe *const JoinedLanes, rows: Swag.Tile!{u8}) fail
        where ends .metadata
        where .metadata apart from source, lanes, rows
    {
        if .compsInFrame == 1
        {
            for index in rows.count().reversed()
            {
                expandGrayRow(rows[index], try .decodeScanLine!{Rgb}(source, lanes), cast(u64, .imageSizeX))
            }

            return
        }

        // An interleaved 4:2:2 unit has both luma blocks and both chroma blocks ready together.
        if not .progressiveFlag and
           .scanType == YH2V1 and
           .maxMcuSizeY == 8 and
           .compsInScan == 3 and
           .blocksPerMcu == 4 and
           .mcusPerRow == .maxMcusPerRow and
           .compList[0] == 0 and
           .compList[1] == 1 and
           .compList[2] == 2
        {
            var left = rows.count()
            while left
            {
                let lines = Math.min(8, left)
                try .decodeNextRow!{1, true, Rgb}(source, ref rows, left, lines)
                .totalLinesLeft -= cast(s32, lines)
                left -= lines
            }

            if not .totalLinesLeft
            {
                try .findEoi()
            }

            return
        }

        // The specialized YCbCr converters stage only a partial MCU at the right edge.
        let clipTail = .maxMcusPerRow >= 4 and (.scanType == YH1V1 or .scanType == YH2V2)
        let isWide   = .destBytesPerScanLine != .realDestBytesPerScanLine
        try .decodeRows!{Rgb}(source, lanes, rows, clipTail or not isWide, clipTail and isWide)
    }

    // Returns the rows of a whole image, for the decoder that writes them all.
    mtd const wholeImage(pixels: [..] u8, keepGray: bool)->Swag.Tile!{u8}
        where result from pixels
    {
        let stride = .strideOf(keepGray)
        return Swag.tilesOf(pixels, stride, cast(u32, stride), cast(u32, .imageSizeY))[0]
    }
}

// Decodes JPEG pixel data into a tightly packed [[Pixel.PixelFormat.RGB8]] image.
//
// A matching destination reuses its pixel storage. Nonzero `expectedWidth` and
// `expectedHeight` require the corresponding dimensions in pixels before decoding starts.
// The input is borrowed for the call. If it overlaps the destination pixels, the
// decoder replaces the pixel storage after success. The operation discards image
// metadata and uses the default limits of
// [[Pixel.DecodeOptions]], and fails on invalid, truncated or unsupported input. If
// decoding fails after pixels have been written, a reused destination may be incomplete.
public func decodeRgbInto(target: *Image, bytes: [..] const u8, expectedWidth: s32 = 0, expectedHeight: s32 = 0) fail
    where ends target
    where lends target
    where lends bytes
{
    let options = DecodeOptions{decodeMetadata: false}
    if expectedWidth < 0 or expectedHeight < 0
    {
        fail BadParameterError{"expected JPEG dimensions must be nonnegative"}
    }

    if bytes.count > options.maxInputBytes
    {
        fail UnsupportedFormatError{"image exceeds the encoded byte limit"}
    }

    var decoder: Decoder
    try decoder.init(bytes, options)
    try decoder.requireStandardFrame()
    if (expectedWidth and expectedWidth != decoder.imageSizeX) or
       (expectedHeight and expectedHeight != decoder.imageSizeY)
    {
        fail InvalidFormatError{"JPEG dimensions do not match the expected image"}
    }

    try options.checkImage(decoder.imageSizeX, decoder.imageSizeY, .RGB8)
    try decoder.start()

    if target.width == decoder.imageSizeX and
       target.height == decoder.imageSizeY and
       target.pixelFormat == .RGB8 and
       target.isValid()
    {
        let source      = cast(u64, bytes.buffer)
        let destination = cast(u64, target.pixels.buffer)
        let overlaps    = source <= destination ? destination - source < bytes.count : source - destination < target.byteCount
        if not overlaps
        {
            let pixels = target.pixels.toSlice()
            if not try decoder.decodeParallel!{true}(pixels, bytes, false)
            {
                try decoder.decodePixels!{true}(null, null, decoder.wholeImage(pixels, false))
            }

            target.metadata.clear()
            return
        }
    }

    var result = Image.create(decoder.imageSizeX, decoder.imageSizeY, .RGB8)
    let pixels = result.pixels.toSlice()
    if not try decoder.decodeParallel!{true}(pixels, bytes, false)
    {
        try decoder.decodePixels!{true}(null, null, decoder.wholeImage(pixels, false))
    }

    deref target = #move result
}

// Converts the light that each ink leaves to colors, with the profile of the inks.
private func convertInks(source: *const Image, target: *Image, profile: *const Icc.Transform)
{
    const RowsPerBatch = 16_u64
    let stride = cast(u64, target.rowStride)
    let parts  = target.storedBands(RowsPerBatch)
    parallel for |source, parts, stride, profile| batch in parts.count()
    {
        let width = cast(u64, source.width)
        let light = parts[batch]
        for y in light.count / stride
        {
            let inks = source.pixels.toSlice()[(batch * RowsPerBatch + y) * cast(u64, source.rowStride) until]
            Icc.convertInkRow!{u8, false}(inks, light[y * stride until], width, 4, profile, isLight: true)
        }
    }
}

// Decodes a four-component JPEG whose samples are ink amounts to a BGR8 image, with the profile of the inks.
internal func decodeCmykProfiled(bytes: [..] const u8, profile: *const Icc.Transform)->Image fail
{
    var decoder: Decoder
    try decoder.init(bytes, {decodeMetadata: false})
    try decoder.requireStandardFrame()
    if decoder.compsInFrame != 4
    {
        fail InvalidFormatError{"JPEG frame must have four ink components"}
    }

    return try decoder.renderImage(bytes, profile)
}

private func decodeCmykImage(bytes: [..] const u8, ranges: [4] Math.Vector2, colorKey: [8] s64, hasColorKey: bool)->Image fail
{
    let options = DecodeOptions{decodeMetadata: false}
    if bytes.count > options.maxInputBytes
    {
        fail UnsupportedFormatError{"image exceeds the encoded byte limit"}
    }

    var decoder: Decoder
    try decoder.init(bytes, options)
    try decoder.requireStandardFrame()
    if decoder.compsInFrame != 4
    {
        fail InvalidFormatError{"JPEG frame must have four ink components"}
    }

    decoder.mapCmyk    = true
    decoder.simpleCmyk = true
    if hasColorKey
    {
        decoder.hasCmykColorKey      = true
        decoder.cmykColorKeyCanMatch = true
        for component in 4
        {
            let low  = colorKey[component * 2]
            let high = colorKey[component * 2 + 1]
            if low > 255 or high < 0 or low > high
            {
                decoder.cmykColorKeyCanMatch = false
                continue
            }

            decoder.cmykColorKeyMinimum[component] = cast(u8, Math.max(low, 0))
            decoder.cmykColorKeyMaximum[component] = cast(u8, Math.min(high, 255))
        }
    }

    for range, component in ranges
    {
        if not range.isFinite()
        {
            fail BadParameterError{"JPEG ink range endpoints must be finite"}
        }

        if range.x == 0 and range.y == 1
        {
            decoder.cmykMasks[component] = 255
        }
        else if range.x != 1 or range.y != 0
        {
            decoder.simpleCmyk = false
        }
    }

    if not decoder.simpleCmyk
    {
        for range, component in ranges
        {
            let minimum = cast(f64, range.x)
            let delta   = cast(f64, range.y) - minimum
            for sample in 256
            {
                let amount = Math.clamp(minimum + delta * (cast(f64, sample) / 255), 0, 1)
                decoder.cmykSamples[component][sample] = cast(u8, Math.round((1 - amount) * 255))
            }
        }
    }

    let format = decoder.hasCmykColorKey ? PixelFormat.BGRA8 : PixelFormat.BGR8
    try options.checkImage(decoder.imageSizeX, decoder.imageSizeY, format)
    try decoder.start()
    var result = Image.create(decoder.imageSizeX, decoder.imageSizeY, format)
    let pixels = result.pixels.toSlice()
    if not try decoder.decodeParallel!{false}(pixels, bytes, false)
    {
        try decoder.decodePixels!{false}(null, null, decoder.wholeImage(pixels, false))
    }

    return #move result
}

// Decodes a four-component JPEG into a tightly packed [[Pixel.PixelFormat.BGR8]] image.
//
// The four ranges map encoded C, M, Y, and K sample values to ink amounts. Each range's
// `x` is the amount at sample zero and `y` is the amount at sample 255. The amounts clamp
// to 0–1 before multiplying the light left by the color ink and the black ink. An Adobe
// YCCK transform is reversed before this mapping. Adobe ink inversion is left to the ranges.
// The input is borrowed for the call. The decoder discards metadata and uses the default
// [[Pixel.DecodeOptions]] limits. Invalid ranges, malformed data and non-CMYK frames fail.
public func decodeCmyk(bytes: [..] const u8, ranges: [4] Math.Vector2)->Image fail
{
    return try decodeCmykImage(bytes, ranges, [0, 0, 0, 0, 0, 0, 0, 0], false)
}

// Decodes a four-component JPEG and sets alpha to zero for samples inside the color key.
//
// `colorKey` contains four inclusive minimum/maximum pairs in C, M, Y, and K order. Values
// outside the byte range are clipped; a pair with no possible byte match makes every pixel
// opaque. Adobe YCCK samples are reversed before the key is compared. The key is applied before
// `ranges` map the ink channels. The result is a tightly packed BGRA8 image. The input is
// borrowed, metadata is discarded, and the default [[Pixel.DecodeOptions]] limits apply.
public func decodeCmykKeyed(bytes: [..] const u8, ranges: [4] Math.Vector2, colorKey: [8] s64)->Image fail
{
    return try decodeCmykImage(bytes, ranges, colorKey, true)
}

// JNG declares the geometry, color components, and scan type outside the JPEG payload.
internal func decodeJng(buffer: [..] const u8, width, height: s32, grayscale, progressive: bool, options: DecodeOptions, checkInterlace = true)->Image fail
{
    if buffer.count < 4 or
       buffer[0] != 0xFF or
       buffer[1] != 0xD8 or
       buffer[buffer.count - 2] != 0xFF or
       buffer[buffer.count - 1] != 0xD9
    {
        fail InvalidFormatError{"JNG image payload is not a complete JPEG"}
    }

    if buffer.count > Swag.S32.Max
    {
        fail UnsupportedFormatError{"JNG JPEG payload is too large"}
    }

    var jpegOptions = options
    jpegOptions.keepJpegGrayscale  = grayscale
    jpegOptions.keepJpegRgbSamples = false
    var decoder: Decoder
    try decoder.init(buffer, jpegOptions)
    try decoder.requireStandardFrame()
    if decoder.imageSizeX != width or
       decoder.imageSizeY != height or
       decoder.compsInFrame != (grayscale ? 1 : 3) or
       (checkInterlace and decoder.progressiveFlag != progressive)
    {
        fail InvalidFormatError{"embedded JPEG does not match the JNG header"}
    }

    return try decoder.renderImage(buffer)
}

impl Decoder
{
    // Reads the profile of a CMYK frame, and tells whether its colors can use it. The pixels become RGB in any case, so
    // the profile no longer describes them.
    private mtd readInkProfile(profile: *Icc.Transform)->bool fail
    {
        var result = false
        if .compsInFrame == 4 and not .losslessFlag
        {
            // Other records can follow the frame marker.
            if not .scanHeaderReady
            {
                if not try .locateSosMarker()
                {
                    fail InvalidFormatError{"unexpected marker"}
                }

                .scanHeaderReady = true
            }

            var bytes = catch Icc.profileBytes(.metadata.toSlice()) orelse {}
            if not bytes.isEmpty()
            {
                deref profile = catch Icc.Transform.parse(bytes.toSlice()) orelse {}
                result        = profile.space == .Cmyk and .decOptions.decodePixels and not .needsPlanes()
                Icc.removeProfile(ref .metadata)
                .metadata.add(Icc.inkProfileRecord(#move bytes))
            }
        }

        if not .decOptions.decodeMetadata
        {
            .metadata.clear()
        }

        return result
    }

    // Decodes the pixels. `inkProfile` converts the four inks of a file whose container holds their profile.
    mtd renderImage(buffer: [..] const u8, inkProfile: maybe *const Icc.Transform = null)->Image fail
        where ends .metadata
        where ends .coefficients
        where ends .nonzeroAc
        where ends .scanLine0
        where ends .scanLine1
        where ends .sampleBuf
        where lends me
        where lends buffer
    {
        let options = .decOptions
        var hasInks = inkProfile != null

        // The mask turns a stored sample into the light that its ink leaves. Adobe files already store that.
        var mask = 255_u8
        var profile: Icc.Transform
        if inkProfile
        {
            .metadata.clear()
        }
        else if try .readInkProfile(ref profile)
        {
            hasInks = true
            mask    = .hasAdobeMarker ? 0 : 255
        }

        if .needsPlanes()
        {
            return try .renderPlanes()
        }

        var format = options.keepJpegGrayscale and .compsInFrame == 1 ? PixelFormat.Gray8 : PixelFormat.BGR8
        if hasInks
        {
            format           = .BGRA8
            .mapCmyk         = true
            .simpleCmyk      = true
            .cmykMasks       = [mask, mask, mask, mask]
            .hasCmykColorKey = true
            .keepsInks       = true
        }

        var result: #returntype
        try options.checkImage(.imageSizeX, .imageSizeY, format)
        try .start()

        result.init(.imageSizeX, .imageSizeY, format)
        if not options.decodePixels
        {
            result.metadata = #move .metadata
            return result
        }

        result.allocPixels()

        let pixels   = result.pixels.toSlice()
        let keepGray = format == .Gray8
        if not try .decodeParallel!{false}(pixels, buffer, keepGray)
        {
            try .decodeLines!{false}(null, null, .wholeImage(pixels, keepGray), keepGray)
        }

        if hasInks
        {
            var colors = Image.create(.imageSizeX, .imageSizeY, .BGR8)
            if inkProfile
            {
                convertInks(ref result, ref colors, inkProfile)
            }
            else
            {
                convertInks(ref result, ref colors, ref profile)
            }

            result = #move colors
        }

        result.metadata = #move .metadata

        return result
    }
}

// Decodes owned pixels from JPEG bytes, enforcing the limits in `options`.
//
// Frames of more than eight bits per sample return [[Pixel.PixelFormat.Gray16]] or
// [[Pixel.PixelFormat.RGB16]], with their range scaled to sixteen bits. The other frames return
// [[Pixel.PixelFormat.BGR8]], or Gray8 when `options` asks for it.
public func decode(bytes: [..] const u8, options: DecodeOptions = {})->Image fail
    where waits =>
        try Image.decodeWith!{Decoder}(bytes, options)

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => DecoderFormat

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        // Readers reuse this object for the index probe and for subsequent reads.
        var decoder: Decoder
        try decoder.init(buffer, options)
        return try decoder.renderImage(buffer)
    }
}
