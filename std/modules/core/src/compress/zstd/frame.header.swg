#global #[Swag.StrictSafety]
#global namespace Compress.Zstd
#global internal

using Core.Errors

const Magic                  = 0xFD2FB528_u32
const MaxBlock               = 128_u64 * 1024

struct FrameHeader
{
    consumed: u64
    window:   u64
    size:     u64
    known:    bool
    checksum: bool
}

struct BlockHeader
{
    kind: u32
    size: u64
    end:  u64
    last: bool
}

func readHeader(frame: [..] const u8)->FrameHeader fail
{
    if frame.count < 5
    {
        fail InvalidFormatError{"truncated Zstandard frame header"}
    }

    let flags = frame[4]
    if flags & 8
    {
        fail InvalidFormatError{"Zstandard frame header has a reserved bit set"}
    }

    let single          = (flags & 32) != 0
    let sizeFlag        = flags >> 6
    let sizeWidth       = sizeFlag ? 1_u32 << sizeFlag : (single ? 1_u32 : 0)
    let dictionaryFlag  = flags & 3
    let dictionaryWidth = dictionaryFlag == 3 ? 4_u32 : cast(u32, dictionaryFlag)
    let headerSize      = 5_u64 + (single ? 0 : 1) + dictionaryWidth + sizeWidth
    if headerSize > frame.count
    {
        fail InvalidFormatError{"truncated Zstandard frame header fields"}
    }

    var cursor = 5_u64
    var window = 0_u64
    if not single
    {
        let windowByte = frame[cursor]
        cursor += 1
        let base = 1_u64 << (10 + (windowByte >> 3))
        window = base + ((base >> 3) * (windowByte & 7))
    }

    if dictionaryWidth and readLittle(frame[cursor until], dictionaryWidth)
    {
        fail UnsupportedFormatError{"Zstandard frame requires an external dictionary"}
    }

    cursor += dictionaryWidth
    var size = Swag.U64.Max
    if sizeWidth
    {
        size = readLittle(frame[cursor until], sizeWidth)
        if sizeWidth == 2
        {
            size += 256
        }
    }

    if single
    {
        window = size
    }

    return {consumed: headerSize, window: window, size: size, known: sizeWidth != 0, checksum: (flags & 4) != 0}
}

#[Swag.Inline]
func readBlockHeader(frame: [..] const u8, cursor, maxBlock: u64)->BlockHeader fail
{
    if frame.count - cursor < 3
    {
        fail InvalidFormatError{"truncated Zstandard block header"}
    }

    let field  = cast(u32, readLittle(frame[cursor until], 3))
    let kind   = (field >> 1) & 3
    let size   = cast(u64, field >> 3)
    let stored = kind == 1 ? 1_u64 : size
    if kind == 3 or size > maxBlock or stored > frame.count - cursor - 3
    {
        fail InvalidFormatError{"invalid Zstandard block type or size"}
    }

    return {kind: kind, size: size, end: cursor + 3 + stored, last: (field & 1) != 0}
}

// Read the frame boundary and check the upper bound before reserving a destination.
func scanFrame!{TrackExact: bool}(frame: [..] const u8, header: FrameHeader, capacity: u64)->struct {consumed: u64, size: u64, inexact: bool} fail
{
    let maxBlock = Math.min(MaxBlock, header.window)
    var cursor   = header.consumed
    var required = header.known ? header.size : 0_u64
    var size     = required
    var inexact  = not header.known and not TrackExact
    if size > capacity
    {
        return {consumed: 0, size: 0, inexact: false}
    }

    for
    {
        let block = try readBlockHeader(frame, cursor, maxBlock)
        let bound = block.kind == 2 ? maxBlock : block.size
        if header.known
        {
            required -= Math.min(required, bound)
        }
        else
        {
            if bound > capacity - size
            {
                return {consumed: 0, size: 0, inexact: false}
            }

            size += bound
            #static if TrackExact
            {
                // Stored and run-length blocks provide exact sizes.
                inexact = inexact or block.kind == 2
            }
        }

        cursor = block.end
        if block.last
        {
            break
        }
    }

    if required
    {
        fail InvalidFormatError{"Zstandard frame decoded size mismatch"}
    }

    if header.checksum
    {
        if frame.count - cursor < 4
        {
            fail InvalidFormatError{"truncated Zstandard frame checksum"}
        }

        cursor += 4
    }

    return {consumed: cursor, size: size, inexact: inexact}
}
