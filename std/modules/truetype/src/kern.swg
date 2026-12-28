#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag, Core

private func keepOrderedKernPairs(face: *Face, range: FontRange)->bool
{
    let pairs    = range.of(face.fontBytes())
    var previous = -1_s64
    var values   = 0_u16
    var pair     = 0_u64
    let count    = pairs.count / 6
    var checked  = 0_u64

    #static if Math.nativeToBigEndian(1_u16) != 1
    {
        const Keys       = cast(Math.Simd.U8x16, [3_u8, 2, 1, 0, 9, 8, 7, 6, 128, 128, 128, 128, 128, 128, 128, 128])
        const ValueBytes = cast(Math.Simd.U8x16, [0_u8, 0, 0, 0, 255, 255, 0, 0, 0, 0, 255, 255, 0, 0, 0, 0])
        const PriorLanes = cast(Math.Simd.U32x4, [0_u32, 4, 5, 6])
        var packedValues: Math.Simd.U8x16

        // Both loads stay inside five complete records and cover the first four.
        while count - checked >= 5
        {
            let first  = Slice.loadAt!{Math.Simd.U8x16}(pairs, pair)
            let second = Slice.loadAt!{Math.Simd.U8x16}(pairs, pair + 12)
            let low    = cast #bit(Math.Simd.U64x2, Math.Simd.shuffle(first, Keys))
            let high   = cast #bit(Math.Simd.U64x2, Math.Simd.shuffle(second, Keys))
            let keys   = cast #bit(Math.Simd.U32x4, Swag.vecInterleaveLo(low, high))
            let prior  = Math.Simd.permute2(Swag.vecSplat(checked ? cast(u32, previous) : 0_u32), keys, PriorLanes)
            if Swag.vecMask(keys <= prior) & (checked ? 15_u32 : 14_u32)
            {
                return false
            }

            packedValues |= first | second
            previous     = keys[3]
            pair         += 24
            checked      += 4
        }

        if Swag.vecMask((packedValues & ValueBytes) != Swag.vecSplat(0_u8))
        {
            values = 1
        }
    }

    for _ in checked until count
    {
        let key = cast(s64, Math.readBigEndian!{u32}(pairs, pair))
        if key <= previous
        {
            return false
        }

        previous = key
        values   |= Math.readBigEndian!{u16}(pairs, pair + 4)
        pair     += 6
    }

    if values
    {
        face.kernData = range
    }

    return true
}

private func addKernPairs(face: *Face, range: FontRange)
{
    let pairs = range.of(face.fontBytes())
    let count = pairs.count / 6
    face.kernPairs.reserve((face.kernPairs.count + count) * 2)
    var pair = 0_u64
    for _ in count
    {
        let value = Math.readBigEndian!{s16}(pairs, pair + 4)
        if value
        {
            let key = Math.readBigEndian!{u32}(pairs, pair)
            face.kernPairs.add(key, value)
        }

        pair += 6
    }
}

private func storeKernPairs(face: *Face, pairs: FontRange)
{
    if face.kernData.isEmpty() and face.kernPairs.isEmpty() and keepOrderedKernPairs(face, pairs)
    {
        return
    }

    // Preserve the last nonzero value when several records state the same pair.
    if not face.kernData.isEmpty()
    {
        addKernPairs(face, face.kernData)
        face.kernData = {}
    }

    addKernPairs(face, pairs)
}

// Parse the legacy 'kern' table, keeping horizontal format-0 subtables only.
// Missing or unsupported tables simply leave the kerning map empty.
func parseKern(face: *Face) fail
    where ends face.kernPairs
{
    let place = try findTableRange(face, TAG_KERN)
    let table = place.of(face.fontBytes())
    if table.count < 4
    {
        return
    }

    let nTables = try readU16(table, 2)
    var offset  = 4_u64

    for _ in nTables
    {
        if offset + 6 > table.count
        {
            break
        }

        let length     = try readU16(table, offset + 2)
        let coverage   = try readU16(table, offset + 4)
        let format     = coverage >> 8     // high byte: subtable format
        let horizontal = (coverage & 0x0001) != 0
        let minimum    = (coverage & 0x0002) != 0
        if not length
        {
            break
        }

        // A format-0 subtable needs its 14-byte header before any pair record.
        // Keep the pair scan inside the declared subtable, even when the next
        // subtable (or another table) gives the backing slice more bytes.
        if format == 0 and horizontal and not minimum and length >= 14
        {
            let declaredCount = try readU16(table, offset + 6)
            let pairCount     = Math.min(declaredCount, (length - 14) / 6)
            if pairCount
            {
                storeKernPairs(face, (try FontRange.inside(table, offset + 14, cast(u64, pairCount) * 6)).from(place))
            }
        }

        offset += length
    }
}

func lookupLegacyKerning(face: *const Face, key: u32)->s16
{
    if not face.kernData.isEmpty()
    {
        let pairs = face.kernData.of(face.fontBytes())
        var first = 0_u64
        var end   = pairs.count / 6
        while first < end
        {
            let middle = first + (end - first) / 2
            let pair   = middle * 6
            let value  = Math.readBigEndian!{u32}(pairs, pair)
            if key == value
            {
                return Math.readBigEndian!{s16}(pairs, pair + 4)
            }

            if key < value
            {
                end = middle
            }
            else
            {
                first = middle + 1
            }
        }

        return 0
    }

    return face.kernPairs.getOrDefault(key, 0)
}
