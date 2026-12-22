//! Format: AV1 loop filter.
//! Role: Smooths the samples on both sides of a transform edge.
//
#global namespace Av1
#global internal

using Core, Core.Math

// How many samples a filter reads on both sides of an edge together.
enum LoopFilterLength: u8
{
    Taps4      // Sides of 4 samples.
    Taps6      // Chroma, sides of 8 samples or more.
    Taps8      // Luma, sides of 8 samples.
    Taps14     // Luma, sides of 16 samples or more.
}

// What an edge filter level allows, in samples of eight bits.
struct LoopThresholds
{
    inside: u8     // Between neighbours on one side.
    edge:   u8     // Across the edge.
    high:   u8     // Above it, only the nearest samples change.
}

func loopThresholds(level, sharpness: u32)->LoopThresholds
{
    let reduced = level >> (sharpness > 4 ? 2_u8 : (sharpness > 0 ? 1_u8 : 0_u8))
    let inside  = max(1_u32, sharpness ? min(reduced, 9 - sharpness) : reduced)
    return {inside: cast(u8, inside), edge: cast(u8, 2 * (level + 2) + inside), high: cast(u8, level >> 4)}
}

// Eight lines across an edge, which lies between the entries 7 and 8.
private alias EdgeLanes = [16] Simd.S16x8

// Loads or stores eight samples of a line: a whole vector of words.
#[Swag.Inline]
private func loadEight!{T}(source: [*] const T)->Simd.S16x8
{
    #static if T == u8
    {
        return cast #bit(Simd.S16x8, Simd.widenLow(cast #bit(Simd.U8x16, Simd.splat(cast([*] const u64, source)[0]))))
    }
    else
    {
        return cast #bit(Simd.S16x8, Simd.load(source))
    }
}

#[Swag.Inline]
private func storeEight!{T}(destination: [*] T, lanes: Simd.S16x8)
{
    #static if T == u8
    {
        Simd.storeLow8(destination, Simd.packUnsigned(lanes, lanes))
    }
    else
    {
        Simd.store(destination, cast #bit(Simd.U16x8, lanes))
    }
}

#[Swag.Inline]
private func loadFour!{T}(source: [*] const T)->Simd.S16x8
{
    #static if T == u8
    {
        return cast #bit(Simd.S16x8, Simd.widenLow(cast #bit(Simd.U8x16, Simd.splat(cast([*] const u32, source)[0]))))
    }
    else
    {
        return cast #bit(Simd.S16x8, Simd.splat(cast([*] const u64, source)[0]))
    }
}

#[Swag.Inline]
private func storeFour!{T}(destination: [*] T, lanes: Simd.S16x8)
{
    #static if T == u8
    {
        Simd.storeLow4(destination, Simd.packUnsigned(lanes, lanes))
    }
    else
    {
        Simd.storeLow8(cast([*] u8, destination), cast #bit(Simd.U8x16, lanes))
    }
}

#[Swag.Inline]
private func distance(first, second: Simd.S16x8)->Simd.S16x8 => abs(first - second)

// Replaces the `Taps` samples on each side of the edge by their mean with as many neighbours, where
// those up to `Twice` away count double and those beyond the filter repeat its last one.
#[Swag.Inline]
private func smoothEdge!{Taps: u32, Twice: bool, Shift: u8}(at: *EdgeLanes, mask: Simd.U16x8)
{
    let source = deref at
    let first  = cast #bit(Simd.U16x8, source[7 - Taps])
    var box    = cast #bit(Simd.U16x8, source[8]) + (1_u16 << (Shift - 1))
    for index in Taps
    {
        box += first + cast #bit(Simd.U16x8, source[8 - Taps + index])
    }

    for index in 8 - Taps until 8 + Taps
    {
        let middle = cast #bit(Simd.U16x8, source[index])
        let near   = Twice ? middle + cast #bit(Simd.U16x8, source[index - 1]) + cast #bit(Simd.U16x8, source[index + 1]) : middle
        (deref at)[index] = Simd.select(mask, cast #bit(Simd.S16x8, (box + near) >> Shift), source[index])
        box += cast #bit(Simd.U16x8, source[min(index + 1 + Taps, 8 + Taps)]) - cast #bit(Simd.U16x8, source[max(index, 7) - Taps])
    }
}

// Filters eight lines. Returns false when none changes.
private func filterLanes!{Length: LoopFilterLength}(at: *EdgeLanes, thresholds: LoopThresholds, bitDepth: u32)->bool
{
    let unit = 1_s32 << (bitDepth - 8)
    let p1   = (deref at)[6]
    let p0   = (deref at)[7]
    let q0   = (deref at)[8]
    let q1   = (deref at)[9]

    let near  = max(distance(p1, p0), distance(q1, q0))
    var rough = near
    var flat  = near
    #static if Length != .Taps4
    {
        let p2 = (deref at)[5]
        let q2 = (deref at)[10]
        rough = max(rough, max(distance(p2, p1), distance(q2, q1)))
        flat  = max(flat, max(distance(p2, p0), distance(q2, q0)))
    }

    #static if Length == .Taps8 or Length == .Taps14
    {
        let p3 = (deref at)[4]
        let q3 = (deref at)[11]
        rough = max(rough, max(distance(p3, (deref at)[5]), distance(q3, (deref at)[10])))
        flat  = max(flat, max(distance(p3, p0), distance(q3, q0)))
    }

    let across  = distance(p0, q0) * 2 + (distance(p1, q1) >> 1)
    let changed = (rough <= Simd.splat(cast(s16, thresholds.inside * unit))) & (across <= Simd.splat(cast(s16, thresholds.edge * unit)))
    if not Simd.anyTrue(changed)
    {
        return false
    }

    let even   = Length == .Taps4 ? changed & cast(Simd.U16x8, Simd.splat(0_u16)) : changed & (flat <= Simd.splat(cast(s16, unit)))
    let narrow = changed & ~even
    if Simd.anyTrue(narrow)
    {
        let half    = Simd.splat(cast(s16, 128 * unit))
        let lowest  = Simd.splat(cast(s16, -128 * unit))
        let highest = Simd.splat(cast(s16, 128 * unit - 1))
        let sharp   = near > Simd.splat(cast(s16, thresholds.high * unit))
        let outward = Simd.select(sharp, max(min(p1 - q1, highest), lowest), Simd.splat(0_s16))
        let base    = max(min(outward + (q0 - p0) * 3, highest), lowest)
        let first   = min(base + 4, highest) >> 3
        let second  = min(base + 3, highest) >> 3
        let outer   = Simd.select(sharp, Simd.splat(0_s16), (first + 1) >> 1)

        // The samples move around the middle of their range, which bounds them like the depth does.
        let top = highest + half
        let low = Simd.splat(0_s16)
        (deref at)[8] = Simd.select(narrow, max(min(q0 - first, top), low), q0)
        (deref at)[7] = Simd.select(narrow, max(min(p0 + second, top), low), p0)
        (deref at)[9] = Simd.select(narrow, max(min(q1 - outer, top), low), q1)
        (deref at)[6] = Simd.select(narrow, max(min(p1 + outer, top), low), p1)
    }

    if not Simd.anyTrue(even)
    {
        return true
    }

    #static if Length == .Taps6
    {
        smoothEdge!{2, true, 3}(at, even)
    }
    else if Length == .Taps8
    {
        smoothEdge!{3, false, 3}(at, even)
    }
    else if Length == .Taps14
    {
        var wide = max(distance((deref at)[1], p0), distance((deref at)[14], q0))
        wide = max(wide, max(distance((deref at)[2], p0), distance((deref at)[13], q0)))
        wide = max(wide, max(distance((deref at)[3], p0), distance((deref at)[12], q0)))
        let whole = even & (wide <= Simd.splat(cast(s16, unit)))
        if Simd.anyTrue(even & ~whole)
        {
            smoothEdge!{3, false, 3}(at, even & ~whole)
        }

        if Simd.anyTrue(whole)
        {
            smoothEdge!{6, true, 4}(at, whole)
        }
    }

    return true
}

private func filterEdgeLines!{T, Length: LoopFilterLength}(samples: [*] T, across, along: u32, count: u32, thresholds: LoopThresholds, bitDepth: u32)
{
    // The entries the filter reads, then those it may change.
    const Reach   = Length == .Taps4 ? 2_u32 : (Length == .Taps6 ? 3_u32 : (Length == .Taps8 ? 4_u32 : 7_u32))
    const Changed = Length == .Taps14 ? 6_u32 : max(Reach - 1, 2_u32)
    var done = 0_u32
    while done < count
    {
        let lanes  = min(count - done, 8_u32)
        let origin = samples + cast(u64, done) * along
        var at: EdgeLanes
        done += lanes
        if along == 1
        {
            for index in 8 - Reach until 8 + Reach
            {
                let line = origin + (cast(s64, index) - 8) * across
                at[index] = lanes == 8 ? loadEight!{T}(line) : loadFour!{T}(line)
            }

            if not filterLanes!{Length}(ref at, thresholds, bitDepth)
            {
                continue
            }

            for index in 8 - Changed until 8 + Changed
            {
                let line = origin + (cast(s64, index) - 8) * across
                if lanes == 8
                {
                    storeEight!{T}(line, at[index])
                }
                else
                {
                    storeFour!{T}(line, at[index])
                }
            }

            continue
        }

        // Lines along the rows turn into columns, eight samples of each at a time.
        const Whole = Length == .Taps14
        let left  = cast(*[8] Simd.U16x8, cast([*] Simd.S16x8, at.buffer) + (Whole ? 0_u32 : 4_u32))
        let right = cast(*[8] Simd.U16x8, cast([*] Simd.S16x8, at.buffer) + 8)
        for line in lanes
        {
            let start = origin + cast(u64, line) * along - (Whole ? 8 : 4)
            (deref left)[line] = cast #bit(Simd.U16x8, loadEight!{T}(start))
            #static if Whole
            {
                (deref right)[line] = cast #bit(Simd.U16x8, loadEight!{T}(start + 8))
            }
        }

        Simd.transpose8x8(left)
        #static if Whole
        {
            Simd.transpose8x8(right)
        }

        if not filterLanes!{Length}(ref at, thresholds, bitDepth)
        {
            continue
        }

        Simd.transpose8x8(left)
        #static if Whole
        {
            Simd.transpose8x8(right)
        }

        for line in lanes
        {
            let start = origin + cast(u64, line) * along - (Whole ? 8 : 4)
            storeEight!{T}(start, cast #bit(Simd.S16x8, (deref left)[line]))
            #static if Whole
            {
                storeEight!{T}(start + 8, cast #bit(Simd.S16x8, (deref right)[line]))
            }
        }
    }
}

// Filters `count` lines across an edge, a multiple of 4.
//
// `samples` addresses the first sample after the edge. `across` leads away from the edge to the next
// sample of a line and `along` to the next line: 1 and the stride for a vertical edge, the stride and
// 1 for a horizontal one. Eight samples of a line on both sides of a vertical edge are read and written
// back, or sixteen for the longest filter.
func filterLoopEdge!{T}(samples: [*] T, across, along: u32, count: u32, length: LoopFilterLength, thresholds: LoopThresholds, bitDepth: u32)
{
    switch length
    {
    case .Taps4:  filterEdgeLines!{T, .Taps4}(samples, across, along, count, thresholds, bitDepth)
    case .Taps6:  filterEdgeLines!{T, .Taps6}(samples, across, along, count, thresholds, bitDepth)
    case .Taps8:  filterEdgeLines!{T, .Taps8}(samples, across, along, count, thresholds, bitDepth)
    case .Taps14: filterEdgeLines!{T, .Taps14}(samples, across, along, count, thresholds, bitDepth)
    }
}
