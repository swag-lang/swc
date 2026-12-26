#global #[Swag.StrictSafety]

using Swag, Core

// Two full validation vectors plus the leading glyph.
private const PackedBaseMinimum = 17

func readColorGlyphLayers(faceData: *const FaceImpl, baseGlyph: u32, paletteIndex: u16)->Array!{ColorGlyphLayer} fail
{
    if baseGlyph >= faceData.face.glyphCount
    {
        try fault(.GlyphIndex)
    }

    var result: #returntype
    let colr = try findTableBytes(faceData, TAG_COLR)
    if not colr
    {
        return result
    }

    let records = try findColorLayerRecords(faceData, colr, baseGlyph)
    if not records
    {
        return result
    }

    let palette    = try openPalette(faceData, paletteIndex)
    let layerCount = cast(u32, records.count / 4)
    result.reserve(layerCount)
    for layerIndex in layerCount
    {
        let record = cast(u64, layerIndex) * 4
        let glyph  = Math.readBigEndian!{u16}(records, record)
        let entry  = Math.readBigEndian!{u16}(records, record + 2)
        if glyph >= faceData.face.glyphCount
        {
            try fault(.BrokenTable)
        }

        var layer: ColorGlyphLayer

        // The last index stands for the color of the text rather than for a palette entry.
        if entry == 0xFFFF
        {
            layer.init(glyph, entry, false, 0)
            result.add(layer)
            continue
        }

        if entry >= palette.count / 4
        {
            try fault(.BrokenTable)
        }

        // A palette stores each color as blue, green, red and alpha bytes.
        let argb = Math.readLittleEndian!{u32}(palette, cast(u64, entry) * 4)
        layer.init(glyph, entry, true, argb)
        result.add(layer)
    }

    return result
}

// Returns the four-byte layer records of a base glyph, or null when it has no color form.
private func findColorLayerRecords(faceData: *const FaceImpl, colr: [..] const u8, baseGlyph: u32)->maybe [..] const u8 fail
{
    // Both header versions describe the v0 layer records in their first 14 bytes.
    let version = try readU16(colr, 0)
    if version > 1
    {
        try fault(.Unimplemented)
    }

    let headerSize = version == 0 ? 14_u64 : 34_u64
    try assertRange(colr, 0, headerSize)
    let baseCount    = peekU16(colr, 2)
    let basesOffset  = peekU32(colr, 4)
    let layersOffset = peekU32(colr, 8)
    let layerCount   = peekU16(colr, 12)
    let bases        = try colorRecords(colr, headerSize, basesOffset, baseCount, 6)
    let layers       = try colorRecords(colr, headerSize, layersOffset, layerCount, 4)
    if baseCount and
       layerCount and
       basesOffset < layersOffset + layers.count and
       layersOffset < basesOffset + bases.count
    {
        try fault(.BrokenTable)
    }

    var selected: maybe [..] const u8
    if baseCount < PackedBaseMinimum
    {
        selected = try scanColorBases(bases, baseCount, faceData.face.glyphCount, baseGlyph)
    }
    else
    {
        // Concurrent first queries can validate the same immutable records independently.
        let validated = ref faceData.colorBaseGlyphsValidated
        if not validated.isRaised()
        {
            try validateColorBases(bases, baseCount, faceData.face.glyphCount)
            #[Swag.Trusted("A face is allocated, never constant, and the flag is atomic")]
            {
                cast #unconst (*Swag.AtomicFlag, validated).raise()
            }
        }

        selected = findColorBaseGlyph(bases, baseCount, baseGlyph)
    }

    if not selected
    {
        return null
    }

    let firstLayer = cast(u64, Math.readBigEndian!{u16}(selected, 2))
    let usedLayers = cast(u64, Math.readBigEndian!{u16}(selected, 4))
    if firstLayer + usedLayers > layerCount
    {
        try fault(.BrokenTable)
    }

    return layers[firstLayer * 4 until (firstLayer + usedLayers) * 4]
}

// Returns an array of fixed-size records, which cannot overlap the header unless it is empty.
private func colorRecords(table: [..] const u8, headerSize: u64, offset: u32, count: u16, recordSize: u64)->[..] const u8 fail
{
    if count and offset < headerSize
    {
        try fault(.BrokenTable)
    }

    return try getSlice(table, offset, cast(u64, count) * recordSize)
}

// Returns the four-byte color records of one palette.
private func openPalette(faceData: *const FaceImpl, paletteIndex: u16)->[..] const u8 fail
{
    let cpal    = try getTableSlice(faceData, TAG_CPAL, .BrokenTable)
    let version = try readU16(cpal, 0)
    if version > 1
    {
        try fault(.Unimplemented)
    }

    try assertRange(cpal, 0, 12)
    let entryCount   = peekU16(cpal, 2)
    let paletteCount = peekU16(cpal, 4)
    let colorCount   = peekU16(cpal, 6)
    if paletteIndex >= paletteCount
    {
        try fault(.InvalidArgument)
    }

    let indicesEnd = 12_u64 + cast(u64, paletteCount) * 2
    let headerSize = indicesEnd + (version == 0 ? 0 : 12)
    try assertRange(cpal, 0, headerSize)

    // CPAL v1 appends three offsets for optional palette metadata.
    if version == 1
    {
        let metadataSizes = [cast(u64, paletteCount) * 4,
                             cast(u64, paletteCount) * 2,
                             cast(u64, entryCount) * 2]
        for size, index in metadataSizes
        {
            let offset = peekU32(cpal, indicesEnd + cast(u64, index) * 4)
            if offset
            {
                if offset < headerSize
                {
                    try fault(.BrokenTable)
                }

                try assertRange(cpal, offset, size)
            }
        }
    }

    let colors     = try colorRecords(cpal, headerSize, peekU32(cpal, 8), colorCount, 4)
    let firstColor = peekU16(cpal, 12 + cast(u64, paletteIndex) * 2)
    return try getSlice(colors, cast(u64, firstColor) * 4, cast(u64, entryCount) * 4)
}

private func scanColorBases(records: [..] const u8, count: u16, glyphCount, baseGlyph: u32)->maybe [..] const u8 fail
{
    var selected:      maybe [..] const u8
    var previousGlyph: u16
    for index in count
    {
        let entry = cast(u64, index) * 6
        let glyph = Math.readBigEndian!{u16}(records, entry)
        if glyph >= glyphCount or (index and glyph <= previousGlyph)
        {
            try fault(.BrokenTable)
        }

        if glyph == baseGlyph
        {
            selected = records[entry until entry + 6]
        }

        previousGlyph = glyph
    }

    return selected
}

private func findColorBaseGlyph(records: [..] const u8, count: u16, baseGlyph: u32)->maybe [..] const u8
{
    var low  = 0_u64
    var high = cast(u64, count)
    while low < high
    {
        let index  = low + (high - low) / 2
        let record = records[index * 6 until index * 6 + 6]
        let glyph  = Math.readBigEndian!{u16}(record, 0)
        if glyph == baseGlyph
        {
            return record
        }

        if glyph < baseGlyph
        {
            low = index + 1
        }
        else
        {
            high = index
        }
    }

    return null
}

private func validateColorBases(records: [..] const u8, count: u16, glyphCount: u32) fail
{
    var previousGlyph = Math.readBigEndian!{u16}(records, 0)
    var entry         = 6_u64
    var remaining     = count - 1

    #static if Math.nativeToBigEndian(1_u16) != 1
    {
        // Gather the big-endian glyph indices out of eight six-byte records in 48 bytes.
        const ZeroByte = 0x80_u8
        const First    = cast(Math.Simd.U8x16, [1_u8, 0, 7, 6, 13, 12, ZeroByte, ZeroByte,
                                                ZeroByte, ZeroByte, ZeroByte, ZeroByte, ZeroByte, ZeroByte, ZeroByte, ZeroByte])
        const Middle = cast(Math.Simd.U8x16, [ZeroByte, ZeroByte, ZeroByte, ZeroByte, ZeroByte, ZeroByte, 3, 2,
                                              9, 8, 15, 14, ZeroByte, ZeroByte, ZeroByte, ZeroByte])
        const Last = cast(Math.Simd.U8x16, [ZeroByte, ZeroByte, ZeroByte, ZeroByte, ZeroByte, ZeroByte, ZeroByte, ZeroByte,
                                            ZeroByte, ZeroByte, ZeroByte, ZeroByte, 5, 4, 11, 10])
        var previous = Math.Simd.splat(previousGlyph)
        var unordered: Math.Simd.U16x8
        while remaining >= 8
        {
            let first          = Math.Simd.shuffle(Slice.loadAt!{Math.Simd.U8x16}(records, entry), First)
            let middle         = Math.Simd.shuffle(Slice.loadAt!{Math.Simd.U8x16}(records, entry + 16), Middle)
            let last           = Math.Simd.shuffle(Slice.loadAt!{Math.Simd.U8x16}(records, entry + 32), Last)
            let glyphs         = cast #bit(Math.Simd.U16x8, first | middle | last)
            let previousGlyphs = Math.Simd.align(previous, glyphs, 14)
            unordered |= glyphs <= previousGlyphs
            previous  = glyphs
            entry     += 48
            remaining -= 8
        }

        if Math.Simd.anyTrue(unordered)
        {
            try fault(.BrokenTable)
        }

        previousGlyph = previous[7]
    }

    for remaining
    {
        let glyph = Math.readBigEndian!{u16}(records, entry)
        if glyph <= previousGlyph
        {
            try fault(.BrokenTable)
        }

        previousGlyph = glyph
        entry         += 6
    }

    // A strictly increasing directory is bounded if its last glyph is valid.
    if previousGlyph >= glyphCount
    {
        try fault(.BrokenTable)
    }
}
