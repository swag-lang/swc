const Rows = 600000

const Names: [8] string = ["paris", "oslo", "rome", "lisbon", "\"new, york\"", "kyoto", "lima", "cairo"]

var g_Text: [Rows * 64] u8
var g_Size: u64
var g_Seed: u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func add(c: u8)
{
    g_Text[g_Size] = c
    g_Size += 1
}

func putNumber(number: u32)
{
    var digits: [10] u8
    var n = 0
    var x = number
    for
    {
        digits[n] = cast(u8, '0' + x % 10)
        n += 1
        x /= 10
        if x == 0
        {
            break
        }
    }

    while n
    {
        n -= 1
        add(digits[n])
    }
}

struct Field
{
    p:    [*] const u8
    size: u64
}

func field(from: *[*] const u8)->Field
{
    var p = deref from
    var f = Field{p, 0}
    if p[0] == '"'
    {
        p += 1
        f.p = p
        while p[0] != '"'
        {
            p += 1
        }

        f.size = cast(u64, p - f.p)
        p += 1
    }
    else
    {
        while p[0] != ',' and p[0] != '\n'
        {
            p += 1
        }

        f.size = cast(u64, p - f.p)
    }

    deref from = p + 1
    return f
}

func whole(f: Field)->s64
{
    var x = 0_s64
    var i = f.p[0] == '-' ? 1_u64 : 0
    while i < f.size
    {
        x = x * 10 + (cast(s64, f.p[i]) - '0')
        i += 1
    }

    return f.p[0] == '-' ? -x : x
}

func real(f: Field)->f64
{
    var x     = 0.0_f64
    var scale = 1.0_f64
    var part  = false
    for i in f.size
    {
        if f.p[i] == '.'
        {
            part = true
            continue
        }

        x = x * 10 + cast(f64, cast(s32, f.p[i]) - '0')
        if part
        {
            scale *= 10
        }
    }

    return x / scale
}

#main
{
    for i in cast(u32, Rows)
    {
        putNumber(i)
        add(',')
        let name = Names[next() % 8]
        for c in name.count
        {
            add(name[c])
        }

        add(',')
        if next() % 4 == 0
        {
            add('-')
        }

        putNumber(next() % 100000)
        add(',')
        putNumber(next() % 1000)
        add('.')
        putNumber(10 + next() % 90)
        add('\n')
    }

    var total: [256] s64
    var count: [256] s64
    var price: f64
    var ids:   u64
    for _ in 8
    {
        var p   = cast([*] const u8, ref g_Text)
        let end = p + g_Size
        while p < end
        {
            let id     = field(ref p)
            let name   = field(ref p)
            let amount = field(ref p)
            let cost   = field(ref p)
            var h: u32
            for i in name.size
            {
                h = h * #wrap 33 + #wrap name.p[i]
            }

            let n = whole(amount)
            ids           += cast(u64, whole(id))
            total[h & 255] += n
            count[h & 255] += 1
            price         += cast(f64, n) * real(cost)
        }
    }

    var sum = ids
    for i in 256
    {
        sum = sum * #wrap 31 + #wrap cast #bit(u64, total[i] ^ count[i])
    }

    Swag.print(sum, " ", cast(s64, price + 0.5), "\n")
}
