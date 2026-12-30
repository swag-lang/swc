#global private
#global #[Swag.Safety(.BoundCheck | .Overflow, true)]

var text:   [8] u8
var cursor: s64

#[Swag.NoInline, Swag.Optimize(true)]
func scan()
{
    for
    {
        cursor += 1
        let c = text[cursor - 1]
        if c == 0
        {
            return
        }

        if c < 32
        {
            return
        }

        if c == 127
        {
            return
        }

        if c == 92
        {
            cursor += 1
            if text[cursor - 1] == 0
            {
                return
            }
        }
    }
}

// Both an ordinary stop and a failed read must expose the last increment.
#test
{
    for i in 8
    {
        for ref c in text
        {
            deref c = 65
        }

        for c in [0_u8, 1, 127, 92, 65]
        {
            text[i] = c
            cursor  = 0
            let failure = Swag.catchPanic(func() { scan() })
            let runsOut = c == 92 or c == 65
            Swag.require(failure.raised == runsOut)
            Swag.require(cursor == (runsOut ? 9 : cast(s64, i) + 1))
        }
    }
}
