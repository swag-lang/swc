//! Format: Start-code-delimited units of an elementary video stream that arrives in pieces.
//! Supported: Three-byte start codes with any number of zero bytes around them, split anywhere.
//! Not supported: Interpretation of codec-specific unit headers.
//! Role: This file finds the units of a video stream while it is read once, without keeping it.
//
#global namespace MpegTs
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
    mtd next(bytes: *[..] const u8, unit: *CodedUnit)->bool
        where unit.head keeps me
    {
        var input  = deref bytes
        var offset = 0_u64
        while true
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
            if completes
            {
                .keep(input[until index])
                .complete(start, unit)
            }

            .hasUnit    = true
            .start      = start
            .payload    = .position + index + 1
            .position   += offset
            .zeros      = 0
            deref bytes = input[offset until input.count]
            if completes
            {
                return true
            }

            input  = deref bytes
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

        .zeros      = input.count - end + (end ? 0 : .zeros)
        .position   += input.count
        deref bytes = input[input.count until input.count]
        return false
    }

    // Completes the unit in progress where the stream ends or breaks off. The next one needs a
    // whole start code after this point.
    mtd finish(unit: *CodedUnit)->bool
        where unit.head keeps me
    {
        let end = .position - .zeros
        .zeros = 0
        if not .hasUnit
        {
            return false
        }

        .hasUnit = false
        .complete(end, unit)
        return true
    }

    private mtd keep(bytes: [..] const u8)
    {
        if .head.count < UnitHeadBytes
        {
            .head.add(bytes[until Math.min(bytes.count, UnitHeadBytes - .head.count)])
        }
    }

    private mtd complete(end: u64, unit: *CodedUnit)
    {
        // The zeros before the next start code were kept before they were known to be padding.
        let size = end > .payload ? end - .payload : 0
        Core.swap(ref .head, ref .taken)
        .head.clear()
        deref unit = {.start, .payload, size, .taken.toSlice()[until Math.min(.taken.count, size)]}
    }
}
