#global namespace Compress.Filters
#global #[Swag.StrictSafety, Swag.NeverLocks]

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
            var source = Math.readLittleEndian!{u32}(data.buffer + at + 1)
            var dest   = 0_u32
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

            // The top byte extends the sign of a 25-bit offset.
            let sign = (dest >> 24) & 1
            Math.writeLittleEndian!{u32}(data.buffer + at + 1, (dest & 0x00FF_FFFF) | (sign * 0xFF00_0000))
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
        let word = Math.readLittleEndian!{u32}(data.buffer + at)
        if (word >> 24) == 0xEB
        {
            let dest = ((word << 2) - #wrap (cast #wrap (u32, at) + #wrap 8)) >> 2
            Math.writeLittleEndian!{u32}(data.buffer + at, 0xEB00_0000 | (dest & 0x00FF_FFFF))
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
        // Each half word holds eleven bits of the target.
        let pair = Math.readLittleEndian!{u32}(data.buffer + at)
        if (pair & 0xF800_F800) == 0xF800_F000
        {
            let source = ((pair & 0x7FF) << 11) | ((pair >> 16) & 0x7FF)
            let dest   = ((source << 1) - #wrap (cast #wrap (u32, at) + #wrap 4)) >> 1
            let link   = 0xF800_F000 | ((dest >> 11) & 0x7FF) | ((dest & 0x7FF) << 16)
            Math.writeLittleEndian!{u32}(data.buffer + at, link)
            at += 2
        }

        at += 2
    }
}

// PowerPC `bl` instructions (big endian).
public func powerPc(data: [..] u8)
{
    const TargetMask = 0x03FF_FFFC_u32
    var at = 0_u64
    while at + 4 <= data.count
    {
        let word = Math.readBigEndian!{u32}(data.buffer + at)
        if (word & ~TargetMask) == 0x4800_0001
        {
            let dest = (word & TargetMask) - #wrap cast #wrap (u32, at)
            Math.writeBigEndian!{u32}(data.buffer + at, 0x4800_0001 | (dest & TargetMask))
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
        // The filter converts only the targets whose top bits extend a sign.
        let word = Math.readBigEndian!{u32}(data.buffer + at)
        if (word >> 22) == 0x100 or (word >> 22) == 0x1FF
        {
            let dest = ((word << 2) - #wrap cast #wrap (u32, at)) >> 2
            let sign = (0_u32 - #wrap ((dest >> 22) & 1)) << 22
            Math.writeBigEndian!{u32}(data.buffer + at, 0x4000_0000 | (sign & 0x3FFF_FFFF) | (dest & 0x3F_FFFF))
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
        let word     = Math.readLittleEndian!{u32}(data.buffer + at)
        let position = cast #wrap (u32, at)
        if (word >> 26) == 0x25
        {
            let dest = word - (position >> 2)
            Math.writeLittleEndian!{u32}(data.buffer + at, 0x9400_0000 | (dest & 0x03FF_FFFF))
        }
        else if (word & 0x9F00_0000) == 0x9000_0000
        {
            let source = ((word >> 29) & 3) | ((word >> 3) & 0x1F_FFFC)
            if ((source + 0x20000) & 0x1C0000) == 0
            {
                let dest = source - #wrap (position >> 12)
                let sign = (0_u32 - #wrap (dest & 0x20000)) & 0xE0_0000
                let page = (word & 0x9000_001F) | ((dest & 3) << 29) | ((dest & 0x3FFFC) << 3) | sign
                Math.writeLittleEndian!{u32}(data.buffer + at, page)
            }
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
