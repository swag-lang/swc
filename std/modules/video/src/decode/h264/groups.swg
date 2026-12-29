#global #[Swag.StrictSafety]
//! Format: H.264/AVC decoder component.
//! Supported: The slice groups of progressive and interlaced pictures, in all seven map types.
//! Not supported: The formats listed in `h264.swg`.
//! Role: This file reads how a picture set splits a picture into slice groups and maps its macroblocks to them.
//
#global namespace H264
#global internal

using Core, Core.Errors

const MaxSliceGroups = 8_u32

// How a picture set assigns the map units of a picture to slice groups, section 7.3.2.2. A map unit
// is one macroblock of a progressive picture or of a field, and a pair of them, one above the other,
// in the frames of a stream that can code fields.
struct SliceGroups
{
    count:       u32 = 1
    unitCount:   u32     // The map units of the pictures the set was read for.
    mapType:     u32
    runLength:   [MaxSliceGroups] u32     // Type 0: the units each group takes in turn.
    topLeft:     [MaxSliceGroups] u32     // Type 2: the first corner of each foreground rectangle.
    bottomRight: [MaxSliceGroups] u32
    direction:   u32            // Types 3 to 5: which way the first group grows.
    changeRate:  u32            // Types 3 to 5: the units it grows by.
    ids:         Array!{u8}     // Type 6: the group of each unit.
}

impl SliceGroups
{
    // Reads the groups of a picture set whose pictures have `unitCount` map units.
    mtd parse(bits: *BitReader, unitCount: u32) fail
        where ends .ids
    {
        .count     = bits.ue() + 1
        .unitCount = unitCount
        if .count == 1
        {
            return
        }

        .mapType = bits.ue()
        if .count > MaxSliceGroups or .mapType > 6 or (.evolves() and .count != 2)
        {
            fail InvalidFormatError{"H.264 picture set declares an unknown slice group map"}
        }

        switch .mapType
        {
        case 0:
            for group in .count
            {
                .runLength[group] = bits.ue() + 1
                if .runLength[group] > unitCount
                {
                    fail InvalidFormatError{"H.264 slice group run is longer than the picture"}
                }
            }

        case 2:
            for group in .count - 1
            {
                .topLeft[group]     = bits.ue()
                .bottomRight[group] = bits.ue()
                if .topLeft[group] > .bottomRight[group] or .bottomRight[group] >= unitCount
                {
                    fail InvalidFormatError{"H.264 slice group rectangle lies outside the picture"}
                }
            }

        case 3, 4, 5:
            .direction  = bits.bit()
            .changeRate = bits.ue() + 1
            if .changeRate > unitCount
            {
                fail InvalidFormatError{"H.264 slice group grows by more than the picture"}
            }

        case 6:
            if bits.ue() + 1 != unitCount
            {
                fail InvalidFormatError{"H.264 slice group map does not cover the picture"}
            }

            let width = .count > 4 ? 3_u32 : .count > 2 ? 2_u32 : 1_u32
            .ids.resize(unitCount)
            for ref id in .ids
            {
                deref id = cast(u8, bits.read(width))
                if deref id >= .count
                {
                    fail InvalidFormatError{"H.264 slice group map names an unknown group"}
                }
            }

        default:
            break
        }
    }

    // Reports whether each picture says how far its first group has grown.
    #[Swag.Inline]
    mtd const evolves()->bool => .count > 1 and .mapType >= 3 and .mapType <= 5

    // Returns how many bits a slice uses for its place in that growth.
    mtd const cycleBits()->u32
    {
        let steps = (.unitCount + .changeRate - 1) / .changeRate + 1
        var bits  = 0_u32
        while (1_u32 << bits) < steps
        {
            bits += 1
        }

        return bits
    }

    // Writes the group of every map unit, section 8.2.2. The picture is `width` units wide.
    mtd const map(result: *Array!{u8}, width: u32, cycle: u32)
        where ends result
    {
        let height = .unitCount / width
        result.resize(.unitCount)
        let grown     = cast(u32, Math.min(cast(u64, cycle) * .changeRate, cast(u64, .unitCount)))
        let upperLeft = .direction ? .unitCount - grown : grown
        switch .mapType
        {
        case 0:
            var index = 0_u32
            var group = 0_u32
            while index < .unitCount
            {
                for _ in .runLength[group]
                {
                    if index == .unitCount
                    {
                        break
                    }

                    result[index] = cast(u8, group)
                    index         += 1
                }

                group = group + 1 == .count ? 0 : group + 1
            }

        case 1:
            for index in .unitCount
            {
                result[index] = cast(u8, ((index % width + index / width * .count / 2) % .count))
            }

        case 2:
            Core.Slice.fill(result.toSlice(), cast(u8, .count - 1))
            var group = .count - 1
            while group > 0
            {
                // The first groups lie above the others.
                group -= 1
                let left  = .topLeft[group] % width
                let right = .bottomRight[group] % width
                for row in .topLeft[group] / width to .bottomRight[group] / width
                {
                    if left <= right
                    {
                        Core.Slice.fill(result.toSlice()[row * width + left until row * width + right + 1], cast(u8, group))
                    }
                }
            }

        case 3:
            .mapBox(result, cast(s32, width), cast(s32, height), grown)

        case 4:
            for index in .unitCount
            {
                result[index] = cast(u8, (index < upperLeft ? .direction : 1 - .direction))
            }

        case 5:
            var index = 0_u32
            for column in width
            {
                for row in height
                {
                    result[row * width + column] = cast(u8, (index < upperLeft ? .direction : 1 - .direction))
                    index += 1
                }
            }

        default:
            Core.Slice.copy(result.toSlice(), .ids.toSlice()[0 until .unitCount])
        }
    }

    // Grows the first group in a spiral from the middle of the picture, section 8.2.2.4.
    private mtd const mapBox(result: *Array!{u8}, width, height: s32, grown: u32)
    {
        Core.Slice.fill(result.toSlice(), 1_u8)
        let turn    = cast(s32, .direction)
        var x       = (width - turn) / 2
        var y       = (height - turn) / 2
        var left    = x
        var right   = x
        var top     = y
        var bottom  = y
        var stepX   = turn - 1
        var stepY   = turn
        var covered = 0_u32
        while covered < grown
        {
            let at = cast(u64, (y * width + x))
            if result[at]
            {
                result[at] = 0
                covered    += 1
            }

            if stepX == -1 and x == left
            {
                left  = Math.max(left - 1, 0)
                x     = left
                stepX = 0
                stepY = 2 * turn - 1
            }
            else if stepX == 1 and x == right
            {
                right = Math.min(right + 1, width - 1)
                x     = right
                stepX = 0
                stepY = 1 - 2 * turn
            }
            else if stepY == -1 and y == top
            {
                top   = Math.max(top - 1, 0)
                y     = top
                stepX = 1 - 2 * turn
                stepY = 0
            }
            else if stepY == 1 and y == bottom
            {
                bottom = Math.min(bottom + 1, height - 1)
                y      = bottom
                stepX  = 2 * turn - 1
                stepY  = 0
            }
            else
            {
                x += stepX
                y += stepY
            }
        }
    }
}
