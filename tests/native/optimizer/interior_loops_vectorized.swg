#global private

// Loops over the interior of a row start at a small constant. The vector passes count from there,
// for a bound known at compile time or not, and leave the elements outside the interior alone.

const Count = 180_u64

#[Swag.NoInline]
func smooth(out: [*] s32, a: [*] const s32, count: u64)
{
    for i in 1 until count
    {
        out[i] = a[i - 1] + a[i] * 3 + a[i + 1]
    }
}

#[Swag.NoInline]
func smoothFixed(out: [*] s32, a: [*] const s32)
{
    for i in 5 until 150
    {
        out[i] = a[i - 1] + a[i] * 3 + a[i + 1]
    }
}

#[Swag.NoInline]
func total(a: [*] const s32, count: u64)->s32
{
    var sum = 0
    for i in 3 until count
    {
        sum += a[i]
    }

    return sum
}

#[Swag.NoInline]
func largest(a: [*] const s32, count: u64)->s32
{
    var best = -1000
    for i in 2 until count
    {
        best = Swag.max(best, a[i])
    }

    return best
}

// Every element becomes the sum of its neighbours in the updated row.
#[Swag.NoInline]
func running(a: [*] s32, count: u64)
{
    for i in 1 until count
    {
        a[i] = a[i - 1] + a[i]
    }
}

func source(at: u64)->s32 => cast(s32, (at * 7919) % 2003) - 1000

#test
{
    var a: [Count + 1] s32
    for i in Count + 1
    {
        a[i] = source(i)
    }

    for count in Count
    {
        var out: [Count + 1] s32
        smooth(out.buffer, a.buffer, count)
        for i in Count + 1
        {
            let inside = i >= 1 and i < count
            Swag.require(out[i] == (inside ? source(i - 1) + source(i) * 3 + source(i + 1) : 0))
        }

        var sum  = 0
        var best = -1000
        for i in count
        {
            if i >= 3
            {
                sum += source(i)
            }

            if i >= 2 and source(i) > best
            {
                best = source(i)
            }
        }

        Swag.require(total(a.buffer, count) == sum)
        Swag.require(largest(a.buffer, count) == best)
    }
}

#test
{
    var a:   [Count + 1] s32
    var out: [Count + 1] s32
    for i in Count + 1
    {
        a[i] = source(i)
    }

    smoothFixed(out.buffer, a.buffer)
    for i in Count + 1
    {
        let inside = i >= 5 and i < 150
        Swag.require(out[i] == (inside ? source(i - 1) + source(i) * 3 + source(i + 1) : 0))
    }

    var expected = source(0)
    running(a.buffer, Count)
    for i in 1 until Count
    {
        expected += source(i)
        Swag.require(a[i] == expected)
    }
}
