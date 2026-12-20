#global namespace Compress.Filters

// Decoders for the branch-call-jump (BCJ) and delta filters that 7z and xz place in front of a
// compressor. Each one rewrites `data` in place, undoing the conversion of relative branch
// targets to absolute ones that the encoder applied. Positions count from the start of `data`.

private func test86(value: u8)->bool => value == 0 or value == 0xFF

// x86 `CALL` and `JMP` (opcodes E8 and E9).
public func x86(data: [..] u8)
{
    const AllowedStatus: [8] bool = [true, true, true, false, true, false, false, false]
    const BitNumber:     [8] u32  = [0, 1, 2, 2, 3, 3, 3, 3]

    var previousMask = 0_u32
    var previousPos  = 0xFFFF_FFFB_u32
    var at = 0_u64
    while at + 5 <= data.count
    {
        if data[at] != 0xE8 and data[at] != 0xE9
        {
            at += 1
            continue
        }

        let here   = cast #wrap (u32, at)
        let offset = here - #wrap previousPos
        previousPos = here
        if offset > 5
        {
            previousMask = 0
        }
        else
        {
            for offset
            {
                previousMask &= 0x77
                previousMask <<= 1
            }
        }

        let top = data[at + 4]
        if test86(top) and AllowedStatus[(previousMask >> 1) & 7] and (previousMask >> 1) < 0x10
        {
            var source = cast(u32, data[at + 1]) |
                         (cast(u32, data[at + 2]) << 8) |
                         (cast(u32, data[at + 3]) << 16) |
                         (cast(u32, top) << 24)
            var dest = 0_u32
            while true
            {
                dest = source - #wrap (here + #wrap 5)
                if previousMask == 0
                {
                    break
                }

                let slot  = BitNumber[previousMask >> 1] * 8
                let value = cast(u8, (dest >> (24 - slot)) & 0xFF)
                if not test86(value)
                {
                    break
                }

                source = dest ^ ((1_u32 << (32 - slot)) - 1)
            }

            data[at + 4] = cast(u8, ~(((dest >> 24) & 1) - #wrap 1) & 0xFF)
            data[at + 3] = cast(u8, (dest >> 16) & 0xFF)
            data[at + 2] = cast(u8, (dest >> 8) & 0xFF)
            data[at + 1] = cast(u8, dest & 0xFF)
            at += 5
            previousMask = 0
        }
        else
        {
            at += 1
            previousMask |= 1
            if test86(top)
            {
                previousMask |= 0x10
            }
        }
    }
}

// ARM `BL` instructions.
public func arm(data: [..] u8)
{
    var at = 0_u64
    while at + 4 <= data.count
    {
        if data[at + 3] == 0xEB
        {
            let source = (cast(u32, data[at]) | (cast(u32, data[at + 1]) << 8) | (cast(u32, data[at + 2]) << 16)) << 2
            let dest   = (source - #wrap (cast #wrap (u32, at) + #wrap 8)) >> 2
            data[at]     = cast(u8, dest & 0xFF)
            data[at + 1] = cast(u8, (dest >> 8) & 0xFF)
            data[at + 2] = cast(u8, (dest >> 16) & 0xFF)
        }

        at += 4
    }
}

// ARM Thumb `BL` instruction pairs.
public func armThumb(data: [..] u8)
{
    var at = 0_u64
    while at + 4 <= data.count
    {
        if (data[at + 1] & 0xF8) == 0xF0 and (data[at + 3] & 0xF8) == 0xF8
        {
            let source = ((cast(u32, data[at + 1]) & 7) << 19) |
                         (cast(u32, data[at]) << 11) |
                         ((cast(u32, data[at + 3]) & 7) << 8) |
                         cast(u32, data[at + 2])
            let dest = ((source << 1) - #wrap (cast #wrap (u32, at) + #wrap 4)) >> 1
            data[at + 1] = cast(u8, 0xF0 | ((dest >> 19) & 7))
            data[at]     = cast(u8, (dest >> 11) & 0xFF)
            data[at + 3] = cast(u8, 0xF8 | ((dest >> 8) & 7))
            data[at + 2] = cast(u8, dest & 0xFF)
            at           += 2
        }

        at += 2
    }
}

// PowerPC `bl` instructions (big endian).
public func powerPc(data: [..] u8)
{
    var at = 0_u64
    while at + 4 <= data.count
    {
        if (data[at] >> 2) == 0x12 and (data[at + 3] & 3) == 1
        {
            let source = ((cast(u32, data[at]) & 3) << 24) |
                         (cast(u32, data[at + 1]) << 16) |
                         (cast(u32, data[at + 2]) << 8) |
                         (cast(u32, data[at + 3]) & ~3_u32)
            let dest = source - #wrap cast #wrap (u32, at)
            data[at]     = cast(u8, 0x48 | ((dest >> 24) & 3))
            data[at + 1] = cast(u8, (dest >> 16) & 0xFF)
            data[at + 2] = cast(u8, (dest >> 8) & 0xFF)
            data[at + 3] = cast(u8, (data[at + 3] & 3) | (dest & 0xFC))
        }

        at += 4
    }
}

// SPARC `call` instructions (big endian).
public func sparc(data: [..] u8)
{
    var at = 0_u64
    while at + 4 <= data.count
    {
        if (data[at] == 0x40 and (data[at + 1] & 0xC0) == 0) or (data[at] == 0x7F and (data[at + 1] & 0xC0) == 0xC0)
        {
            var source = (cast(u32, data[at]) << 24) |
                         (cast(u32, data[at + 1]) << 16) |
                         (cast(u32, data[at + 2]) << 8) |
                         cast(u32, data[at + 3])
            source <<= 2
            var dest = (source - #wrap cast #wrap (u32, at)) >> 2
            dest = (((0_u32 - #wrap ((dest >> 22) & 1)) << 22) & 0x3FFF_FFFF) |
                   (dest & 0x3F_FFFF) |
                   0x4000_0000
            data[at]     = cast(u8, dest >> 24)
            data[at + 1] = cast(u8, (dest >> 16) & 0xFF)
            data[at + 2] = cast(u8, (dest >> 8) & 0xFF)
            data[at + 3] = cast(u8, dest & 0xFF)
        }

        at += 4
    }
}

// ARM64 `BL` and `ADRP` instructions.
public func arm64(data: [..] u8)
{
    var at = 0_u64
    while at + 4 <= data.count
    {
        var instruction = cast(u32, data[at]) |
                          (cast(u32, data[at + 1]) << 8) |
                          (cast(u32, data[at + 2]) << 16) |
                          (cast(u32, data[at + 3]) << 24)
        let position = cast #wrap (u32, at)
        var changed  = false
        if (instruction >> 26) == 0x25
        {
            let dest = instruction - (position >> 2)
            instruction = 0x9400_0000 | (dest & 0x03FF_FFFF)
            changed     = true
        }
        else if (instruction & 0x9F00_0000) == 0x9000_0000
        {
            let source = ((instruction >> 29) & 3) | ((instruction >> 3) & 0x1F_FFFC)
            if ((source + 0x20000) & 0x1C0000) == 0
            {
                let dest = source - #wrap (position >> 12)
                instruction &= 0x9000_001F
                instruction |= (dest & 3) << 29
                instruction |= (dest & 0x3FFFC) << 3
                instruction |= (0_u32 - #wrap (dest & 0x20000)) & 0xE0_0000
                changed     = true
            }
        }

        if changed
        {
            data[at]     = cast(u8, instruction & 0xFF)
            data[at + 1] = cast(u8, (instruction >> 8) & 0xFF)
            data[at + 2] = cast(u8, (instruction >> 16) & 0xFF)
            data[at + 3] = cast(u8, instruction >> 24)
        }

        at += 4
    }
}

// The delta filter: each byte was stored as its difference from the byte `distance` earlier.
public func delta(data: [..] u8, distance: u64)
{
    var at = distance
    while at < data.count
    {
        data[at] = cast(u8, (cast(u32, data[at]) + cast(u32, data[at - distance])) & 0xFF)
        at       += 1
    }
}
