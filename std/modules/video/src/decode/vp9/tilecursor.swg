#global #[Swag.StrictSafety]
#global namespace Vp9
#global internal

using Core.Errors

// Tiles divide superblock-aligned geometry. The picture edges clip the final superblocks.
#[Swag.Inline]
func tileSuperblockRange(index, tiles, superblocks: u32)->struct {first: u32, end: u32}
{
    return {first: index * superblocks / tiles, end: (index + 1) * superblocks / tiles}
}

struct TileSpan
{
    offset: u64
    size:   u64
}

struct TileCursor
{
    offset:    u64
    remaining: u32
}

impl TileCursor
{
    // Non-final tiles carry a four-byte big-endian size. The last consumes the remaining packet.
    mtd next(packet: [..] const u8)->TileSpan fail
    {
        if not .remaining or .offset >= packet.count
        {
            fail InvalidFormatError{"VP9 tile cursor has no tile data"}
        }

        var start = .offset
        var size  = packet.count - start
        if .remaining > 1
        {
            if size < 4
            {
                fail InvalidFormatError{"VP9 tile size is truncated"}
            }

            size = 0
            for byte in 4_u64
            {
                size = (size << 8) | packet[start + byte]
            }

            start += 4
        }

        if not size or size > packet.count - start
        {
            fail InvalidFormatError{"VP9 tile size needs to fit the packet payload"}
        }

        .offset    = start + size
        .remaining -= 1
        return TileSpan{offset: start, size: size}
    }
}
