#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag, Core

// Lookup type of a pair-adjustment subtable, and of the extension wrapper that
// lets a lookup live beyond the 64K a 16-bit offset reaches.
const GPOS_LOOKUP_PAIR         = 2_u16
const GPOS_LOOKUP_EXTENSION    = 9_u16
const GPOS_LOOKUP_BITMAP_WORDS = 1_u64 << 10

// Byte size of a value record, one two-byte field per set bit of its format.
func valueRecordSize(valueFormat: u16)->u64 => cast(u64, Math.countOnes(valueFormat)) * 2

// Byte offset of the horizontal advance inside a value record, or -1 when the
// format declares none. Fields appear in value-format bit order, two bytes each,
// so only the two placement fields can precede the advance.
func xAdvanceOffset(valueFormat: u16)->s32
{
    if (valueFormat & 0x0004) == 0
    {
        return -1
    }

    return cast(s32, Math.countOnes(valueFormat & 0x0003)) * 2
}

// Returns the offset of the record whose first field is `glyph`, or zero when there is none.
private func findGlyphRecord(table: [..] const u8, records: u64, count: u16, recordSize: u64, glyph: u16)->u64
{
    var left  = 0_u32
    var right = cast(u32, count)
    while left < right
    {
        let mid    = left + (right - left) / 2
        let record = records + cast(u64, mid) * recordSize
        let key    = peekU16(table, record)
        if glyph == key
        {
            return record
        }

        if glyph < key
        {
            right = mid
        }
        else
        {
            left = mid + 1
        }
    }

    return 0
}

// Returns the offset of the range record that covers `glyph`, or zero when none does.
//
// Coverage and class definitions share this record: a first glyph, a last glyph and a value.
private func findGlyphRange(table: [..] const u8, ranges: u64, count, glyph: u16)->u64
{
    var left  = 0_u32
    var right = cast(u32, count)
    while left < right
    {
        let mid   = left + (right - left) / 2
        let range = ranges + cast(u64, mid) * 6
        if glyph < peekU16(table, range)
        {
            right = mid
        }
        else if glyph > peekU16(table, range + 2)
        {
            left = mid + 1
        }
        else
        {
            return range
        }
    }

    return 0
}

// Returns the coverage index of 'glyph', or -1 when the table does not cover it.
// Both coverage formats are sorted, so both are binary-searched.
func coverageIndex(table: [..] const u8, offset: u64, glyph: u16)->s32
{
    let format  = peekU16(table, offset)
    let count   = peekU16(table, offset + 2)
    let records = offset + 4
    if format == 1
    {
        let record = findGlyphRecord(table, records, count, 2, glyph)
        return record ? cast(s32, (record - records) / 2) : -1
    }

    // Each range names the coverage index its first glyph carries.
    let range = format == 2 ? findGlyphRange(table, records, count, glyph) : 0
    return range ? cast(s32, peekU16(table, range + 4)) + (glyph - peekU16(table, range)) : -1
}

// Returns the class of 'glyph' in a class-definition table. Class zero is the
// implicit class of every glyph the table does not list.
func glyphClass(table: [..] const u8, offset: u64, glyph: u16)->u16
{
    let format = peekU16(table, offset)
    if format == 1
    {
        let startGlyph = peekU16(table, offset + 2)
        let count      = peekU16(table, offset + 4)
        if glyph < startGlyph or cast(u32, glyph) - startGlyph >= count
        {
            return 0
        }

        return peekU16(table, offset + 6 + cast(u64, glyph - startGlyph) * 2)
    }

    let range = format == 2 ? findGlyphRange(table, offset + 4, peekU16(table, offset + 2), glyph) : 0
    return range ? peekU16(table, range + 4) : 0
}

// Collects every lookup index the GPOS 'kern' feature references.
//
// A font declares the feature once per script and language system, so the same
// indices arrive many times over; the result holds each of them once.
func collectKernLookups(table: [..] const u8, featureListOffset: u64)->Array!{u64}
{
    var result: #returntype
    result.resize(GPOS_LOOKUP_BITMAP_WORDS)

    let featureCount = peekU16(table, featureListOffset)
    for index in featureCount
    {
        let record = featureListOffset + 2 + cast(u64, index) * 6
        if peekU32(table, record) != TAG_KERN
        {
            continue
        }

        let feature     = featureListOffset + cast(u64, peekU16(table, record + 4))
        let lookupCount = peekU16(table, feature + 2)
        for idx in lookupCount
        {
            let lookupIndex = peekU16(table, feature + 4 + cast(u64, idx) * 2)
            result[lookupIndex / 64] |= 1_u64 << (lookupIndex % 64)
        }
    }

    return result
}

func hasKernLookup(bitmap: [..] const u64, lookupIndex: u16)->bool =>
    (bitmap[lookupIndex / 64] & (1_u64 << (lookupIndex % 64))) != 0

// Collects the pair-adjustment subtables the GPOS 'kern' feature reaches.
//
// Only the lookups that feature names are kept, so mark attachment and contextual
// positioning are left to a future shaper. A face declaring none keeps an empty
// list and falls back to the legacy 'kern' table.
func parseGpos(face: *Face) fail
    where ends face.gposPairLookups
    where ends face.gposPairSubtables
{
    let place = try findTableRange(face, TAG_GPOS)
    let table = place.of(face.fontBytes())
    if table.count < 10
    {
        return
    }

    let featureListOffset = cast(u64, peekU16(table, 6))
    let lookupListOffset  = cast(u64, peekU16(table, 8))
    let lookupCount       = peekU16(table, lookupListOffset)
    let kernLookups       = collectKernLookups(table, featureListOffset)

    // Feature records can list lookups in an order different from the LookupList.
    // The table's lookup order determines how positioning adjustments accumulate.
    for lookupIndex in lookupCount
    {
        if not hasKernLookup(kernLookups.toSlice(), lookupIndex)
        {
            continue
        }

        let lookupRecord  = lookupListOffset + 2 + cast(u64, lookupIndex) * 2
        let lookup        = lookupListOffset + cast(u64, peekU16(table, lookupRecord))
        let lookupType    = peekU16(table, lookup)
        let subTableCount = peekU16(table, lookup + 4)
        let firstSubtable = face.gposPairSubtables.count

        for index in subTableCount
        {
            var subTable = lookup + cast(u64, peekU16(table, lookup + 6 + cast(u64, index) * 2))
            var kind     = lookupType

            // An extension subtable names the real type and a 32-bit offset to it,
            // measured from the extension subtable itself.
            if kind == GPOS_LOOKUP_EXTENSION
            {
                kind     = peekU16(table, subTable + 2)
                subTable += cast(u64, peekU32(table, subTable + 4))
            }

            if kind == GPOS_LOOKUP_PAIR
            {
                face.gposPairSubtables.add(cast(u32, subTable))
            }
        }

        let pairSubtableCount = face.gposPairSubtables.count - firstSubtable
        if pairSubtableCount
        {
            face.gposPairLookups.add({
                firstSubtable: firstSubtable,
                subtableCount: cast(u32, pairSubtableCount)})
        }
    }

    if not face.gposPairSubtables.isEmpty()
    {
        face.gposTable = place
    }
}

// Returns the advance one pair-adjustment subtable states for two glyphs, when it covers the pair.
//
// A covered pair whose value record declares no horizontal advance still matches, with zero.
private func pairAdjustment(table: [..] const u8, subTable: u64, leftGlyph, rightGlyph: u16)->struct {value: s16, matched: bool}
{
    let coverage = coverageIndex(table, subTable + peekU16(table, subTable + 2), leftGlyph)
    if coverage < 0
    {
        return {0, false}
    }

    let valueFormat1 = peekU16(table, subTable + 4)
    let valueFormat2 = peekU16(table, subTable + 6)
    let valueSize    = valueRecordSize(valueFormat1) + valueRecordSize(valueFormat2)
    var values       = 0_u64
    switch peekU16(table, subTable)
    {
    case 1:

        // One explicit pair set per covered first glyph, sorted by second glyph.
        if cast(u32, coverage) < peekU16(table, subTable + 8)
        {
            let pairSet = subTable + peekU16(table, subTable + 10 + cast(u64, coverage) * 2)
            let record  = findGlyphRecord(table, pairSet + 2, peekU16(table, pairSet), 2 + valueSize, rightGlyph)
            values = record ? record + 2 : 0
        }

    case 2:

        // A class matrix defines an adjustment for every covered class pair.
        let class1      = glyphClass(table, subTable + peekU16(table, subTable + 8), leftGlyph)
        let class2      = glyphClass(table, subTable + peekU16(table, subTable + 10), rightGlyph)
        let class1Count = peekU16(table, subTable + 12)
        let class2Count = peekU16(table, subTable + 14)
        if class1 < class1Count and class2 < class2Count
        {
            values = subTable + 16 + (cast(u64, class1) * class2Count + class2) * valueSize
        }
    }

    if not values
    {
        return {0, false}
    }

    let advance = xAdvanceOffset(valueFormat1)
    return {advance < 0 ? 0 : peekS16(table, values + cast(u64, advance)), true}
}

// Returns the horizontal advance the GPOS 'kern' feature adds between two glyphs,
// in font design units.
//
// Subtables within one lookup are alternatives; adjustments from separate lookups add.
func lookupGposKerning(face: *const Face, leftGlyph, rightGlyph: u16)->s16
{
    let table = face.gposTable.of(face.fontBytes())
    if not table.count
    {
        return 0
    }

    var total = 0_s32
    for lookup in face.gposPairLookups
    {
        for index in lookup.subtableCount
        {
            let subTable = face.gposPairSubtables[lookup.firstSubtable + index]
            let match    = pairAdjustment(table, subTable, leftGlyph, rightGlyph)
            if match.matched
            {
                total += match.value
                break
            }
        }
    }

    return cast(s16, Math.clamp(total, Swag.S16.Min, Swag.S16.Max))
}
