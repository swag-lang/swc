#global private
#global #[Swag.Safety(.BoundCheck | .Overflow, true)]

var buffer: [32] u8
var used:   s64
const Text = "aBcd0123xyz"

#[Swag.Inline]
func append(text: string)
{
    for b in text
    {
        buffer[used] = b
        used         += 1
    }
}

#[Swag.NoInline, Swag.Optimize(true)]
func writeText()
{
    append(Text)
}

// Check the exact fit and every prefix that must survive a failed append.
#test
{
    for i in 35
    {
        let start = cast(s64, i) - 1
        used = start
        for ref b in buffer
        {
            deref b = 0
        }

        let failure = Swag.catchPanic(func() { writeText() })
        let count   = cast(s64, Text.count)
        let fits    = start >= 0 and start + count <= 32
        Swag.require(failure.raised != fits)
        Swag.require(used == (fits ? start + count : start < 0 or start >= 32 ? start : 32))
        for k in 32
        {
            let at = cast(s64, k) - start
            Swag.require(buffer[k] == (start >= 0 and at >= 0 and at < count ? Text[at] : 0))
        }
    }
}

// A forward copy within the same array sees earlier stores.
#[Swag.NoInline, Swag.Optimize(true)]
func repeatFirst()
{
    for i in 12
    {
        buffer[used] = buffer[i]
        used         += 1
    }
}

#test
{
    used = 1
    for i in 32
    {
        buffer[i] = cast(u8, i + 1)
    }

    repeatFirst()
    Swag.require(used == 13)
    for i in 32
    {
        Swag.require(buffer[i] == (i < 13 ? 1 : i + 1))
    }
}
