#global private
using Swag

#[Swag.NoInline, Swag.Optimize(true)]
func updateIndexedWords(values: *[16] u32)
{
    for i in 16
    {
        (deref values)[i] += 1
    }
    for i in 16
    {
        (deref values)[i] -= 1
    }
    for i in 16
    {
        (deref values)[i] ^= 0x35
    }
}

func jitIndexedConstantUpdates()->bool
{
    var values: [16] u32
    for i in 16
    {
        values[i] = cast(u32, i)
    }
    updateIndexedWords(ref values)
    for i in 16
    {
        if values[i] != (cast(u32, i) ^ 0x35)
        {
            return false
        }
    }
    return true
}

#assert(#run jitIndexedConstantUpdates())

#test
{
    Swag.require(jitIndexedConstantUpdates())
}
