#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag, Core

const MaxCff2CharstringStack = 513_u32

struct Cff2VariationData
{
    indices: FontRange     // Place of the region of each delta, in the bytes of the program.
    hasDefaultDeltas: bool
}

struct Cff2VariationStore
{
    activeRegions: Array!{bool}
    data: Array!{Cff2VariationData}
}

// Replaces the trailing defaults and deltas with their evaluated values. Each
// default is followed, in the delta section, by one delta per selected region.
func blendCff2Operands(block: [..] const u8, store: *const Cff2VariationStore, vsIndex: u32, stack: [..] f64)->u64 fail
{
    if not stack.count or vsIndex >= store.data.count
    {
        try fault(.BrokenTable)
    }

    let blendCount   = try cffUInt(stack[stack.count - 1])
    let data         = ref store.data[vsIndex]
    let regionCount  = data.indices.count / 2
    let operandCount = cast(u64, blendCount) * (regionCount + 1)
    if not blendCount or operandCount >= stack.count
    {
        try fault(.BrokenTable)
    }

    let first = stack.count - operandCount - 1
    let end   = first + blendCount
    if data.hasDefaultDeltas
    {
        let indices = data.indices.of(block)
        var delta   = end
        for index in first until end
        {
            for region in regionCount
            {
                let ordinal = readPackedOffset(indices, region * 2, 2)
                if store.activeRegions[ordinal]
                {
                    stack[index] += stack[delta + region]
                }
            }

            delta += regionCount
        }
    }

    return end
}

// A region at normalized zero either contributes its full delta or is inactive.
// An axis with a zero peak, an unordered triple or support on both sides of
// zero is nonparticipating under the OpenType variation scalar rules.
private func regionAtDefault(region: [..] const u8, axisCount: u32)->bool fail
{
    var active = true
    for axis in axisCount
    {
        let offset = cast(u64, axis) * 6
        let start  = peekS16(region, offset)
        let peak   = peekS16(region, offset + 2)
        let end    = peekS16(region, offset + 4)
        if Math.abs(cast(s32, start)) > 16_384 or
           Math.abs(cast(s32, peak)) > 16_384 or
           Math.abs(cast(s32, end)) > 16_384
        {
            try fault(.BrokenTable)
        }

        if peak and start <= peak and peak <= end and (start >= 0 or end <= 0)
        {
            active = false
        }
    }

    return active
}

private struct Cff2VariationLocation
{
    offset: u32
    index:  u32
}

// CFF2 stores region lists and their indices in the OpenType Item Variation
// Store layout. Its deltas live in the charstrings, so each item count is zero.
#[Swag.Propagate]
func readCff2VariationStore(block: [..] const u8, offset: u64)->Cff2VariationStore fail
{
    let encodedSize = readU16(block, offset)
    let start       = offset + 2
    let size        = encodedSize == Swag.U16.Max ? block.count - start : cast(u64, encodedSize)
    let store       = getSlice(block, start, size)
    if readU16(store, 0) != 1
    {
        fault(.BrokenTable)
    }

    let regionOffset = cast(u64, readU32(store, 2))
    let dataCount    = readU16(store, 6)
    let headerSize   = 8_u64 + cast(u64, dataCount) * 4
    assertRange(store, 0, headerSize)
    if regionOffset < headerSize
    {
        fault(.BrokenTable)
    }

    let axisCount   = readU16(store, regionOffset)
    let regionCount = readU16(store, regionOffset + 2)
    let regionSize  = cast(u64, axisCount) * 6
    let regions     = getSlice(store, regionOffset + 4, cast(u64, regionCount) * regionSize)
    var result: #returntype
    result.activeRegions.reserve(regionCount)
    for index in regionCount
    {
        let position = cast(u64, index) * regionSize
        result.activeRegions.add(regionAtDefault(regions[position until position + regionSize], axisCount))
    }

    var locations: Array!{Cff2VariationLocation}
    locations.reserve(dataCount)
    for index in dataCount
    {
        let position = readU32(store, 8 + cast(u64, index) * 4)
        if position < headerSize
        {
            fault(.BrokenTable)
        }

        locations.add({position, cast(u32, index)})
    }

    // An offset can be shared by several vsindex values. Visit each physical
    // record once and reject partially overlapping records.
    locations.sort(func(a, b) => a.offset <=> b.offset)
    result.data.resize(dataCount)
    let regionEnd = regionOffset + 4 + regions.count
    var previousOffset, previousEnd: u64
    var previous: Cff2VariationData
    for location in locations
    {
        let dataOffset = cast(u64, location.offset)
        if dataOffset == previousOffset
        {
            result.data[location.index] = previous
            continue
        }

        if dataOffset < previousEnd or
           readU16(store, dataOffset) != 0 or
           readU16(store, dataOffset + 2) != 0
        {
            fault(.BrokenTable)
        }

        let count   = readU16(store, dataOffset + 4)
        let indices = getSlice(store, dataOffset + 6, cast(u64, count) * 2)
        let dataEnd = dataOffset + 6 + indices.count
        if dataOffset < regionEnd and dataEnd > regionOffset
        {
            fault(.BrokenTable)
        }

        var hasDefaultDeltas = false
        for region in count
        {
            let ordinal = peekU16(indices, cast(u64, region) * 2)
            if ordinal >= regionCount
            {
                fault(.BrokenTable)
            }

            hasDefaultDeltas = hasDefaultDeltas or result.activeRegions[ordinal]
        }

        previous       = {{start + dataOffset + 6, indices.count}, hasDefaultDeltas}
        previousOffset = dataOffset
        previousEnd    = dataEnd
        result.data[location.index] = previous
    }

    return result
}

#[Swag.Propagate]
func parseCff2Font(table: FontTable)->CffFont fail
{
    let block = table.view()
    if readU16(block, 0) != 0x0200
    {
        fault(.Unimplemented)
    }

    let headerSize = cast(u64, readU8(block, 2))
    let topSize    = cast(u64, readU16(block, 3))
    if headerSize < 5 or not topSize
    {
        fault(.BrokenTable)
    }

    var result: #returntype
    result.table  = table
    result.isCff2 = true

    var top: CffDict
    top.decodeEntries!{true}(getSlice(block, headerSize, topSize))
    result.globalSubrs = readCffIndexWithCount!{4}(block, headerSize + topSize)
    let glyphOffset = top.unsigned(CFF_OP_CHARSTRINGS)
    let fdOffset    = top.unsigned(CFF_OP_FD_ARRAY)
    let vsOffset    = top.unsigned(CFF2_OP_VAR_STORE)
    let select      = top.unsigned(CFF_OP_FD_SELECT)
    let dataStart   = result.globalSubrs.end
    if glyphOffset < dataStart or
       fdOffset < dataStart or
       (vsOffset and vsOffset < dataStart) or
       (select and select < dataStart)
    {
        fault(.BrokenTable)
    }

    if top.has(CFF_OP_FONT_MATRIX)
    {
        let scale = top.value(CFF_OP_FONT_MATRIX, 0, 0)
        if scale <= 0 or
           top.value(CFF_OP_FONT_MATRIX, 3, 0) != scale or
           top.value(CFF_OP_FONT_MATRIX, 1, 1) or
           top.value(CFF_OP_FONT_MATRIX, 2, 1) or
           top.value(CFF_OP_FONT_MATRIX, 4, 1) or
           top.value(CFF_OP_FONT_MATRIX, 5, 1)
        {
            fault(.Unimplemented)
        }

        result.matrixScale = scale
    }

    result.charStrings = readCffIndexWithCount!{4}(block, glyphOffset)
    let fdArray = readCffIndexWithCount!{4}(block, fdOffset)
    if not result.charStrings.count() or
       result.charStrings.count() > Swag.U16.Max or
       not fdArray.count() or
       fdArray.count() > Swag.U16.Max + 1_u32 or
       (fdArray.count() != 1 and not select)
    {
        fault(.BrokenTable)
    }

    if vsOffset
    {
        result.variations = readCff2VariationStore(block, vsOffset)
    }

    result.fdPrivate.reserve(fdArray.count())
    var fd, privateDict: CffDict
    for index in fdArray.count()
    {
        fd.decodeEntries!{true}(fdArray.item(block, index))
        if fd.has(CFF_OP_FONT_MATRIX)
        {
            fault(.Unimplemented)
        }

        let length   = fd.unsigned(CFF_OP_PRIVATE)
        let position = fd.unsigned(CFF_OP_PRIVATE, 1)
        if length and position < dataStart
        {
            fault(.BrokenTable)
        }

        var privateData: CffPrivate
        if length
        {
            privateDict.decodeEntries!{true}(getSlice(block, position, length), ref result.variations, block)
            privateData.vsIndex = privateDict.unsigned(CFF2_OP_VSINDEX)
            let subrs = privateDict.unsigned(CFF_OP_SUBRS)
            if subrs
            {
                if subrs < length
                {
                    fault(.BrokenTable)
                }

                privateData.subrs = readCffIndexWithCount!{4}(block, cast(u64, position) + subrs)
            }
        }

        result.fdPrivate.add(privateData)
    }

    if select
    {
        result.fdSelect = readCffFdSelect(ref result, select)
    }

    return result
}
