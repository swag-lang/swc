#global private

// `b ? 1 : 0` and `if b { x += 1 }` on a boolean built by an `or` add the
// boolean itself. The right side of the `or` still reads `text[i + 1]` only
// where `c` is a carriage return, so the last byte is never read past.

#[Swag.Optimize(true), Swag.NoInline]
func countValue(text: [..] const u8)->u64
{
    var acc = 0_u64
    for i in text.count - 1
    {
        let c = text[i]
        acc += (c == '\n' or (c == '\r' and text[i + 1] == '\n')) ? 1 : 0
    }
    return acc
}

#[Swag.Optimize(true), Swag.NoInline]
func countBranch(text: [..] const u8)->u64
{
    var acc = 0_u64
    for i in text.count - 1
    {
        let c = text[i]
        if c == '\n' or (c == '\r' and text[i + 1] == '\n')
        {
            acc += 1
        }
    }
    return acc
}

#[Swag.Optimize(true), Swag.NoInline]
func countEither(text: [..] const u8)->u32
{
    var acc = 0_u32
    for i in text.count
    {
        let c = text[i]
        acc += (c == ' ' or c == '\t') ? 1 : 0
    }
    return acc
}

#[Swag.Optimize(true), Swag.NoInline]
func countDown(text: [..] const u8)->s64
{
    var acc = 0_s64
    for i in text.count
    {
        let c = text[i]
        if c == '\r' or c == '\t'
        {
            acc -= 1
        }
    }
    return acc
}

#test
{
    let text: [..] const u8 = "a\r\nb\n\r\rc\r\n\n x\t\r"
    Swag.require(countValue(text) == 6)
    Swag.require(countBranch(text) == 6)
    Swag.require(countEither(text) == 2)
    Swag.require(countDown(text) == -6)
}
