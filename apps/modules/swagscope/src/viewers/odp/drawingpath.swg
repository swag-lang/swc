#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Odp

using Core

struct DrawPathReader
{
    source: string = ""
    offset: u64
}

impl DrawPathReader
{
    mtd skipSeparators()
    {
        while .offset < .source.count and (Latin1.isSpace(.source[.offset]) or .source[.offset] == ',')
        {
            .offset += 1
        }
    }

    mtd number()->f64 fail
    {
        .skipSeparators()
        let parsed = try StrConv.parseF64Invariant(.source[.offset to])
        if not parsed.eat or
           parsed.ovf or
           not Math.isFinite(parsed.value) or
           Math.abs(parsed.value) > 1_000_000_000
        {
            fail Errors.InvalidFormatError{}
        }

        .offset += parsed.eat
        return parsed.value
    }

    // A flag of an arc is one digit, which the next number can follow without a space.
    mtd flag()->bool fail
    {
        .skipSeparators()
        if .offset >= .source.count or (.source[.offset] != '0' and .source[.offset] != '1')
        {
            fail Errors.InvalidFormatError{}
        }

        .offset += 1
        return .source[.offset - 1] == '1'
    }
}
