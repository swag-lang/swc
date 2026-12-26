using Swag, Core

// Long records hold an advance and a bearing. The remaining glyphs store a bearing alone and
// reuse the last advance.
private func metricBytes(glyphCount, longMetricCount: u32)->u64 =>
    cast(u64, longMetricCount) * 4 + cast(u64, glyphCount - longMetricCount) * 2

func parseHorizontalMetrics(faceData: *FaceImpl) fail
{
    let glyphCount      = faceData.face.glyphCount
    let longMetricCount = cast(u32, faceData.numLongMetrics)
    if not longMetricCount or longMetricCount > glyphCount
    {
        try fault(.InvalidHorizontalMetrics)
    }

    let hmtx = try getTableSlice(faceData, TAG_HMTX, .MissingHmtx)
    if hmtx.count < metricBytes(glyphCount, longMetricCount)
    {
        try fault(.InvalidHorizontalMetrics)
    }

    faceData.horizontalMetrics = hmtx
}

// Validates the packed vertical advances and top side bearings.
func buildVerticalGlyphMetrics(faceData: *FaceImpl) fail
{
    // Both tables are optional, but each one is meaningless without the other.
    if not findTable(faceData, TAG_VHEA).tag and not findTable(faceData, TAG_VMTX).tag
    {
        return
    }

    let vhea = try getTableSlice(faceData, TAG_VHEA, .InvalidVerticalMetrics)
    let vmtx = try getTableSlice(faceData, TAG_VMTX, .InvalidVerticalMetrics)
    if vhea.count < 36
    {
        try fault(.InvalidVerticalMetrics)
    }

    let longMetricCount = cast(u32, peekU16(vhea, 34))
    let glyphCount      = faceData.face.glyphCount
    if not longMetricCount or longMetricCount > glyphCount
    {
        try fault(.InvalidVerticalMetrics)
    }

    if vmtx.count < metricBytes(glyphCount, longMetricCount)
    {
        try fault(.InvalidVerticalMetrics)
    }

    faceData.verticalMetrics = faceData.fontSource.cachedVerticalMetrics(vmtx, glyphCount, longMetricCount)
    if not faceData.verticalMetrics
    {
        let allocator = unwrap Swag.getContext().allocator
        faceData.verticalMetrics     = VerticalMetricTable.create(vmtx, glyphCount, longMetricCount, allocator)
        faceData.ownsVerticalMetrics = true
    }
}

func decodeVerticalMetrics(vmtx: [..] const u8, glyphCount, longMetricCount: u32, allocator: maybe IAllocator = null)->Array!{GlyphVerticalMetrics}
{
    var result: #returntype
    result.setAllocator(allocator)
    let metrics     = result.emplaceAddress(glyphCount)
    var entry       = vmtx.buffer
    var firstScalar = 0_u32

    // Each long record consists of two contiguous 16-bit values. Convert four records
    // at once when their native layout matches the packed table.
    #static if #sizeof(GlyphVerticalMetrics) == 4
    {
        let blocks      = longMetricCount / 4
        var destination = cast([*] u16, metrics)
        for blocks
        {
            Math.Simd.store(destination, Math.bigEndianToNative(Math.Simd.load(cast([*] const u16, entry))))
            destination += 8
            entry       += 16
        }

        firstScalar = blocks * 4
    }

    for index in firstScalar until longMetricCount
    {
        let advance = Math.readBigEndian!{u16}(entry)
        let bearing = Math.readBigEndian!{s16}(entry + 2)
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
        var destination = cast([*] u16, metrics + longMetricCount)
        for blocks
        {
            let bearings = Math.bigEndianToNative(Math.Simd.load(cast([*] const u16, entry)))
            Math.Simd.store(destination, Swag.vecInterleaveLo(advances, bearings))
            Math.Simd.store(destination + 8, Swag.vecInterleaveHi(advances, bearings))
            destination += 16
            entry       += 16
        }

        firstShort += blocks * 8
    }

    for index in firstShort until glyphCount
    {
        metrics[index].set(lastAdvance, Math.readBigEndian!{s16}(entry))
        entry += 2
    }

    return result
}

// Retains validated vertical metrics in their packed form until a caller needs
// stable addresses for the individual entries.
struct VerticalMetricTable
{
    late bytes:     [..] const u8
    late allocator: IAllocator
    glyphCount:     u32
    longCount:      u32
    lastAdvance:    u16
    values:         Array!{GlyphVerticalMetrics}
    ready:          Swag.AtomicFlag
    lock:           Swag.Mutex
}

impl VerticalMetricTable
{
    func create(bytes: [..] const u8, glyphCount, longCount: u32, allocator: IAllocator)->*VerticalMetricTable
        where result from nothing
    {
        let table = Memory.new!{VerticalMetricTable}(allocator)
        table.bytes       = bytes
        table.allocator   = allocator
        table.glyphCount  = glyphCount
        table.longCount   = longCount
        table.lastAdvance = Math.readBigEndian!{u16}(bytes.buffer + cast(u64, longCount - 1) * 4)
        return table
    }

    #[Swag.Inline]
    mtd const glyph(glyphIndex: u32)->GlyphVerticalMetrics
    {
        var result: #returntype
        if glyphIndex < .longCount
        {
            let entry = .bytes.buffer + cast(u64, glyphIndex) * 4
            result.set(Math.readBigEndian!{u16}(entry), Math.readBigEndian!{s16}(entry + 2))
        }
        else
        {
            let entry = .bytes.buffer + cast(u64, .longCount) * 4 + cast(u64, glyphIndex - .longCount) * 2
            result.set(.lastAdvance, Math.readBigEndian!{s16}(entry))
        }

        return result
    }

    mtd entries()->[..] const GlyphVerticalMetrics
    {
        if not .ready.isRaised()
        {
            Sync.scopedLock(ref .lock)
            if not .ready.isRaised()
            {
                .values = decodeVerticalMetrics(.bytes, .glyphCount, .longCount, .allocator)
                .ready.raise()
            }
        }

        return .values.toSlice()
    }
}
