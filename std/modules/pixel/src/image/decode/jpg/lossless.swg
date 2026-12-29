//! Format: Joint Photographic Experts Group (JPEG) decoder component.
//! Supported: Huffman-coded lossless frames of two to sixteen bits with any predictor and row-aligned restarts.
//! Role: This file reconstructs the samples of lossless scans from their prediction differences.
//
#global namespace Jpg
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors

internal const MaxLosslessCategory = 16

private
{
    // Adds the previous sample of the row to each difference.
    func addLeft(row: [..] u16)
    {
        var left = row[0]
        for ref value in row[1 to]
        {
            left        += #wrap deref value
            deref value = left
        }
    }

    func addAbove(row: [..] u16, stored: [..] const u16)
    {
        using Math.Simd
        let above = stored[until row.count]
        let whole = row.count & ~7_u64
        for var x = 0_u64; x < whole; x += 8
        {
            Slice.storeAt(row, x, Slice.loadAt!{U16x8}(row, x) + Slice.loadAt!{U16x8}(above, x))
        }

        for x in whole until row.count
        {
            row[x] += #wrap above[x]
        }
    }

    // Predictors three to seven read a sample of both rows.
    func addPrediction!{Predictor: s32}(row: [..] u16, stored: [..] const u16)
    {
        let above  = stored[until row.count]
        var left   = cast(s32, row[0])
        var corner = cast(s32, above[0])
        for x in 1 until row.count
        {
            let up = cast(s32, above[x])
            var prediction: s32
            #static switch Predictor
            {
            case 3:  prediction = corner
            case 4:  prediction = left + up - corner
            case 5:  prediction = left + ((up - corner) >> 1)
            case 6:  prediction = up + ((left - corner) >> 1)
            default: prediction = (left + up) >> 1
            }

            let value = cast #wrap(u16, prediction + row[x])
            row[x] = value
            left   = value
            corner = up
        }
    }

    // Replaces the differences of a row by its samples.
    func reconstructRow(row: [..] u16, above: [..] const u16, predictor: s32)
    {
        row[0] += #wrap above[0]
        switch predictor
        {
        case 1:  addLeft(row)
        case 2:  addAbove(row[1 to], above[1 to])
        case 3:  addPrediction!{3}(row, above)
        case 4:  addPrediction!{4}(row, above)
        case 5:  addPrediction!{5}(row, above)
        case 6:  addPrediction!{6}(row, above)
        default: addPrediction!{7}(row, above)
        }
    }
}

impl Decoder
{
    // The caller keeps the bit cursor in locals for a whole row. A code and its amplitude take at
    // most 31 bits, so one refill serves both.
    #[Swag.Inline]
    private mtd readDifference(table: *const HuffTables, bits: *u64, count: *s32)->u16
    {
        if deref count < 32
        {
            deref bits  |= cast(u64, .readBaselineEntropyWord()) << (32 - deref count)
            deref count += 32
        }

        var symbol = table.lookUp[deref bits >> (64 - HuffLookupBits)]
        var length = symbol >> 8
        if symbol < 0
        {
            length = HuffLookupBits
            while symbol < 0
            {
                symbol = table.tree[~symbol + (1 - cast(s32, (deref bits >> (63 - length)) & 1))]
                length += 1
            }
        }

        let category = symbol & 255
        let rest     = deref bits << length
        let value    = category == 0 ? 0 : category == MaxLosslessCategory ? 0x8000 : extendSign(cast(u32, rest >> (64 - category)), category)
        let consumed = length + (category & 15)
        deref bits  <<= consumed
        deref count -= consumed
        return cast #wrap(u16, value)
    }

    // Reads the differences of one row of units, in the order of the components of the scan.
    private mtd readDifferences(planes: *SamplePlanes, unitRow, columns: u64)
    {
        var rows:   [MaxComponents] [..] u16 = [[], [], [], []]
        var tables: [MaxComponents] s32
        var flat = true
        for index in .compsInScan
        {
            let component = .compList[index]
            let plane     = ref planes.planes[component]
            let down      = .compsInScan == 1 ? 1_u64 : cast(u64, .compSampV[component])
            rows[index]   = plane.samples.toSlice()[unitRow * down * plane.stride until (unitRow + 1) * down * plane.stride]
            tables[index] = .compDcTab[component]
            flat          = flat and (.compsInScan == 1 or (.compSampH[component] == 1 and down == 1))
        }

        var bits  = .entropyBits
        var count = .entropyCount
        defer
        {
            .entropyBits  = bits
            .entropyCount = count
        }

        if flat
        {
            for column in columns
            {
                for index in .compsInScan
                {
                    rows[index][column] = .readDifference(ref .h[tables[index]], ref bits, ref count)
                }
            }

            return
        }

        for column in columns
        {
            for index in .compsInScan
            {
                let component = .compList[index]
                let across    = cast(u64, .compSampH[component])
                let stride    = planes.planes[component].stride
                for y in cast(u64, .compSampV[component])
                {
                    for x in across
                    {
                        rows[index][y * stride + column * across + x] = .readDifference(ref .h[tables[index]], ref bits, ref count)
                    }
                }
            }
        }
    }

    private mtd decodeLosslessScan(planes: *SamplePlanes) fail
    {
        let predictor = .spectralStart
        let shift     = .successiveLow
        if predictor < 1 or predictor > 7 or .successiveHigh or shift >= .precision
        {
            fail InvalidFormatError{"JPEG lossless scan has an invalid predictor or point transform"}
        }

        // The tables of a lossless scan are those of DC coefficients.
        .spectralStart = 0
        .spectralEnd   = 0
        try .checkHuffTables()

        var columns = cast(u64, (.imageSizeX + planes.maxH - 1) / planes.maxH)
        var rows    = cast(u64, (.imageSizeY + planes.maxV - 1) / planes.maxV)
        if .compsInScan == 1
        {
            let component = .compList[0]
            columns = cast(u64, (.imageSizeX * .compSampH[component] + planes.maxH - 1) / planes.maxH)
            rows    = cast(u64, (.imageSizeY * .compSampV[component] + planes.maxV - 1) / planes.maxV)
        }

        if cast(u64, .restartInterval) % columns
        {
            fail UnsupportedFormatError{"JPEG lossless restart intervals must hold whole rows"}
        }

        .restartsLeft   = .restartInterval
        .nextRestartNum = 0
        .fixInBuffer()
        let initial = 1_u16 << (.precision - shift - 1)
        var first   = true
        for unitRow in rows
        {
            if unitRow % 64 == 0
            {
                try checkDecodeCancellation()
            }

            if .restartInterval
            {
                if .restartsLeft == 0
                {
                    try .restartProcess()
                    first = true
                }

                .restartsLeft -= cast(s32, columns)
            }

            .readDifferences(planes, unitRow, columns)
            for index in .compsInScan
            {
                let component = .compList[index]
                let plane     = ref planes.planes[component]
                let across    = .compsInScan == 1 ? 1_u64 : cast(u64, .compSampH[component])
                let down      = .compsInScan == 1 ? 1_u64 : cast(u64, .compSampV[component])
                for y in down
                {
                    let start = (unitRow * down + y) * plane.stride
                    let parts = Swag.splitAt(plane.samples.toSlice(), start)
                    let row   = parts.after[until columns * across]
                    if first and y == 0
                    {
                        // The first row of a segment has nothing above it.
                        row[0] += #wrap initial
                        addLeft(row)
                    }
                    else
                    {
                        reconstructRow(row, parts.before[start - plane.stride to], predictor)
                    }
                }
            }

            first = false
        }

        // Later rows predict from the values before this shift.
        for index in .compsInScan
        {
            let plane = ref planes.planes[.compList[index]]
            plane.shift = shift
            plane.ready = true
        }
    }

    // Decodes every scan of a lossless image. A probe reads the first header only.
    mtd decodeLosslessScans(planes: *SamplePlanes) fail
        where ends planes
        where ends .metadata
    {
        for component in .compsInFrame
        {
            let plane = ref planes.planes[component]
            let units = cast(u64, (.imageSizeX + planes.maxH - 1) / planes.maxH)
            let rows  = cast(u64, (.imageSizeY + planes.maxV - 1) / planes.maxV)
            plane.stride = units * cast(u64, .compSampH[component])
            if .decOptions.decodePixels
            {
                plane.samples.resize(plane.stride * rows * cast(u64, .compSampV[component]))
            }
        }

        while try .locateSosMarker()
        {
            if not .decOptions.decodePixels
            {
                return
            }

            try .decodeLosslessScan(planes)
            .primeMarkerBits()
        }

        if .lastMarkerSynthetic
        {
            fail InvalidFormatError{"JPEG data ends before the end-of-image marker"}
        }

        for component in .compsInFrame where not planes.planes[component].ready
        {
            fail InvalidFormatError{"JPEG lossless image does not store every component"}
        }
    }
}
