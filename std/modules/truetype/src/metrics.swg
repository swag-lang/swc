#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag, Core

// Long records hold an advance and a bearing. The remaining glyphs store a bearing alone and
// reuse the last advance.
private func metricBytes(glyphCount, longMetricCount: u32)->u64 =>
    cast(u64, longMetricCount) * 4 + cast(u64, glyphCount - longMetricCount) * 2

func parseHorizontalMetrics(face: *Face) fail
{
    let glyphCount      = face.glyphCount
    let longMetricCount = cast(u32, face.numLongMetrics)
    if not longMetricCount or longMetricCount > glyphCount
    {
        try fault(.InvalidHorizontalMetrics)
    }

    let hmtx = try getTableRange(face, TAG_HMTX, .MissingHmtx)
    if hmtx.count < metricBytes(glyphCount, longMetricCount)
    {
        try fault(.InvalidHorizontalMetrics)
    }

    face.horizontalMetrics = hmtx
}

// Validates the packed vertical advances and top side bearings.
func buildVerticalGlyphMetrics(face: *Face) fail
    where locks FontSource
    where ends face.verticalMetrics
    where ends face.fontSource
{
    // Both tables are optional, but each one is meaningless without the other.
    if not findTable(face, TAG_VHEA).tag and not findTable(face, TAG_VMTX).tag
    {
        return
    }

    let vhea = try getTableSlice(face, TAG_VHEA, .InvalidVerticalMetrics)
    let vmtx = try getTableRange(face, TAG_VMTX, .InvalidVerticalMetrics)
    if vhea.count < 36
    {
        try fault(.InvalidVerticalMetrics)
    }

    let longMetricCount = cast(u32, peekU16(vhea, 34))
    let glyphCount      = face.glyphCount
    if not longMetricCount or longMetricCount > glyphCount
    {
        try fault(.InvalidVerticalMetrics)
    }

    if vmtx.count < metricBytes(glyphCount, longMetricCount)
    {
        try fault(.InvalidVerticalMetrics)
    }

    face.verticalMetrics = face.fontSource.cachedVerticalMetrics({face.fontData, vmtx}, glyphCount, longMetricCount)
}

// Returns the two 16-bit values of each entry, the advance first.
private func metricWords(metrics: [..] GlyphVerticalMetrics)->[..] u16
    where result from metrics
{
    #assert(#sizeof(GlyphVerticalMetrics) == 4)
    #[Swag.Trusted("Each entry is two 16-bit integers without padding, and any bits are valid for both")]
    {
        return Swag.makeSlice(cast([*] u16, metrics.buffer), metrics.count * 2)
    }
}

func decodeVerticalMetrics(vmtx: [..] const u8, glyphCount, longMetricCount: u32)->Array!{GlyphVerticalMetrics}
{
    var result: #returntype
    result.resize(glyphCount)
    let metrics     = result.toSlice()
    var entry       = 0_u64
    var firstScalar = 0_u32

    // Each long record consists of two contiguous 16-bit values. Convert four records
    // at once when their native layout matches the packed table.
    #static if #sizeof(GlyphVerticalMetrics) == 4
    {
        let blocks      = longMetricCount / 4
        let destination = metricWords(metrics)
        for block in blocks
        {
            let words = Math.bigEndianToNative(Slice.loadAt!{Math.Simd.U16x8}(vmtx, entry))
            Slice.storeAt(destination, cast(u64, block) * 8, words)
            entry += 16
        }

        firstScalar = blocks * 4
    }

    for index in firstScalar until longMetricCount
    {
        let advance = Math.readBigEndian!{u16}(vmtx, entry)
        let bearing = Math.readBigEndian!{s16}(vmtx, entry + 2)
        metrics[index].set(advance, bearing)
        entry += 4
    }

    // Short records reuse the last advance and supply their own top side bearing.
    let lastAdvance = metrics[longMetricCount - 1].advanceHeight
    var firstShort  = longMetricCount
    #static if #sizeof(GlyphVerticalMetrics) == 4
    {
        let advances    = Math.Simd.splat(lastAdvance)
        let blocks      = (glyphCount - longMetricCount) / 8
        let destination = metricWords(metrics[longMetricCount to])
        for block in blocks
        {
            let first    = cast(u64, block) * 16
            let bearings = Math.bigEndianToNative(Slice.loadAt!{Math.Simd.U16x8}(vmtx, entry))
            Slice.storeAt(destination, first, Swag.vecInterleaveLo(advances, bearings))
            Slice.storeAt(destination, first + 8, Swag.vecInterleaveHi(advances, bearings))
            entry += 16
        }

        firstShort += blocks * 8
    }

    for index in firstShort until glyphCount
    {
        metrics[index].set(lastAdvance, Math.readBigEndian!{s16}(vmtx, entry))
        entry += 2
    }

    return result
}

// Retains validated vertical metrics in their packed form until a caller needs
// stable addresses for the individual entries.
struct VerticalMetricTable
{
    table:       FontTable
    glyphCount:  u32
    longCount:   u32
    lastAdvance: u16
    #[Swag.Level("FontPart")]
    values: Swag.Once!{Array!{GlyphVerticalMetrics}}
}

impl VerticalMetricTable
{
    func create(table: FontTable, glyphCount, longCount: u32)->VerticalMetricTable
    {
        var result: #returntype
        result.table       = table
        result.glyphCount  = glyphCount
        result.longCount   = longCount
        result.lastAdvance = Math.readBigEndian!{u16}(table.view(), cast(u64, longCount - 1) * 4)
        return result
    }

    #[Swag.Inline]
    mtd const glyph(glyphIndex: u32)->GlyphVerticalMetrics
    {
        let bytes = .table.view()
        var result: #returntype
        if glyphIndex < .longCount
        {
            let entry = cast(u64, glyphIndex) * 4
            result.set(Math.readBigEndian!{u16}(bytes, entry), Math.readBigEndian!{s16}(bytes, entry + 2))
        }
        else
        {
            let entry = cast(u64, .longCount) * 4 + cast(u64, glyphIndex - .longCount) * 2
            result.set(.lastAdvance, Math.readBigEndian!{s16}(bytes, entry))
        }

        return result
    }

    mtd entries()->[..] const GlyphVerticalMetrics
        where locks FontPart
        where result from me
    {
        let values = .values.get(func|me|()->Array!{GlyphVerticalMetrics} =>
                                 decodeVerticalMetrics(me.table.view(), me.glyphCount, me.longCount))
        return values.toSlice()
    }
}
