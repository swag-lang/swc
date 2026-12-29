//! Format: MPEG-1 and MPEG-2 video (ISO/IEC 11172-2 and 13818-2) decoder component.
//! Supported: Fixed and variable length codes of a padded access unit, and start codes.
//! Not supported: Payloads split over several buffers.
//! Role: This file owns bit reading and start code search.
//
#global #[Swag.StrictSafety]
#global namespace Mpeg2
#global internal

using Core, Core.Errors

// Start codes, Table 6-1. Every value from `CodeFirstSlice` to `CodeLastSlice` is a slice.
const CodePicture        = 0x00_u8
const CodeFirstSlice     = 0x01_u8
const CodeLastSlice      = 0xAF_u8
const CodeSequenceHeader = 0xB3_u8
const CodeExtension      = 0xB5_u8
const CodeUserData       = 0xB2_u8
const CodeGroup          = 0xB8_u8

const StartCodeSize = 4_u64

// Zero bytes a payload carries past its end.
//
// Zeros begin no code of the syntax, so a truncated element is found there before any read leaves
// the buffer. The last bits of the payload can still complete one code and its fixed fields, and
// each peek loads eight bytes.
const PayloadPadding = 64_u64

// Reads syntax elements most significant bit first from a payload followed by `PayloadPadding`.
//
// Peeks do not test the end. A caller tests `overran` after each bounded group of elements.
struct BitReader
{
    #[Swag.View]
    data:   [..] const u8
    bitPos: u64
    bitEnd: u64
}

impl BitReader
{
    func create(payload: [..] const u8, start, end: u64)->BitReader
        where result from payload
            => BitReader{payload, start * 8, end * 8}

    // The next 57 bits or more, left aligned.
    #[Swag.Inline]
    mtd const window()->u64
    {
        return Swag.byteSwap(Slice.loadAt!{u64}(.data, .bitPos >> 3)) << cast(u32, .bitPos & 7)
    }

    #[Swag.Inline]
    mtd const peek(count: u32)->u32 => cast(u32, .window() >> (64 - count))

    // Reads from 1 to 32 bits.
    #[Swag.Inline]
    mtd read(count: u32)->u32
    {
        let result = .peek(count)
        .bitPos += count
        return result
    }

    #[Swag.Inline]
    mtd flag()->bool => .read(1) != 0

    // Reads one code of a table indexed by `tableBits` bits. The result is false for no code.
    #[Swag.Inline]
    mtd code(table: [..] const s16, tableBits: u32, value: *s32)->bool
    {
        let entry = cast(s32, table[.peek(tableBits)])
        .bitPos     += cast(u64, entry & 31)
        deref value = entry >> 5
        return entry != 0
    }

    mtd const overran()->bool => .bitPos > .bitEnd
}

// Returns the offset of the first `00 00 01` at or after `at` that a code byte follows, or the
// length of `bytes`.
func nextStartCode(bytes: [..] const u8, at: u64)->u64
{
    var from = at + 2
    while from < bytes.count
    {
        let relative = Slice.findLinear(bytes[from until bytes.count], 1_u8)
        if relative == Swag.U64.Max
        {
            break
        }

        let one = from + relative
        if one + 1 >= bytes.count
        {
            break
        }

        if bytes[one - 1] == 0 and bytes[one - 2] == 0
        {
            return one - 2
        }

        from = one + 1
    }

    return bytes.count
}
