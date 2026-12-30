//! Format: Start-code-delimited units of an elementary video stream that arrives in pieces.
//! Supported: Three-byte start codes with any number of zero bytes around them, split anywhere.
//! Not supported: Interpretation of codec-specific unit headers.
//! Role: This file finds the units of a video stream while it is read once, without keeping it.
//
#global namespace MpegTs
#global #[Swag.StrictSafety]
#global internal

using Core

// Leading bytes kept of every unit: enough for parameter sets and for the longest slice header.
const UnitHeadBytes = 16 * 1024_u64

// One unit, with offsets into the elementary stream.
struct CodedUnit
{
    start:   u64     // First zero of the start code.
    payload: u64     // First byte after the start code.
    size:    u64     // Payload bytes, without trailing zeros.
    head:    [..] const u8 = []     // The payload, or its first bytes when it is long.
}

impl CodedUnit
{
    // Returns the offset of the start code proper. Zeros before it can belong to anything.
    mtd const code()->u64 => .payload - 3
}

struct CodedUnitSplitter
{
    position: u64     // Elementary stream offset of the next byte.
    zeros:    u64     // Zero bytes that end just there.
    hasUnit:  bool
    start:    u64
    payload:  u64
    head:     Array!{u8}
    taken:    Array!{u8}     // Head of the unit last returned.
}

impl CodedUnitSplitter
{
    // Takes bytes from the front of `bytes` until they complete a unit.
    // The returned head borrows the splitter until the next `next` or `finish`.
    mtd next(bytes: [..] const u8)->struct { unit: CodedUnit, consumed: u64, isComplete: bool }
        where result from .taken
        where ends .head
        where ends .taken
        where .head apart from bytes
        where .taken apart from bytes
    {
        var input  = bytes
        var offset = 0_u64
        for
        {
            let relative = Slice.findLinear(input[offset until input.count], 1_u8)
            if relative == Swag.U64.Max
            {
                break
            }

            let index = offset + relative
            var first = index
            while first and input[first - 1] == 0
            {
                first -= 1
            }

            let zeros = index - first + (first ? 0 : .zeros)
            offset = index + 1
            if zeros < 2
            {
                continue
            }

            let start     = .position + index - zeros
            let completes = .hasUnit
            var unit: CodedUnit
            if completes
            {
                .keep(input[until index])
                unit = .complete(start)
            }

            .hasUnit  = true
            .start    = start
            .payload  = .position + index + 1
            .position += offset
            .zeros    = 0
            if completes
            {
                return {unit, bytes.count - input.count + offset, true}
            }

            input  = input[offset until input.count]
            offset = 0
        }

        if .hasUnit
        {
            .keep(input)
        }

        var end = input.count
        while end and input[end - 1] == 0
        {
            end -= 1
        }

        .zeros    = input.count - end + (end ? 0 : .zeros)
        .position += input.count
        return {CodedUnit{}, bytes.count, false}
    }

    // Completes the unit in progress where the stream ends or breaks off. The next one needs a
    // whole start code after this point.
    mtd finish()->struct { unit: CodedUnit, isComplete: bool }
        where result from .taken
        where ends .head
        where ends .taken
    {
        let end = .position - .zeros
        .zeros = 0
        if not .hasUnit
        {
            return {CodedUnit{}, false}
        }

        .hasUnit = false
        return {.complete(end), true}
    }

    private mtd keep(bytes: [..] const u8)
        where ends .head
        where .head apart from bytes
    {
        if .head.count < UnitHeadBytes
        {
            .head.add(bytes[until Math.min(bytes.count, UnitHeadBytes - .head.count)])
        }
    }

    private mtd complete(end: u64)->CodedUnit
        where result from .taken
        where ends .head
        where ends .taken
    {
        // The zeros before the next start code were kept before they were known to be padding.
        let size = end > .payload ? end - .payload : 0
        Core.swap(ref .head, ref .taken)
        .head.clear()
        return {.start, .payload, size, .taken.toSlice()[until Math.min(.taken.count, size)]}
    }
}
