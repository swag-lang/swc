#global private

const Input = """2-4,6-8
                 2-3,4-5
                 5-7,7-9
                 2-8,3-7
                 6-6,4-6
                 2-6,4-8"""

func num(b: [..] const u8, p: *u64)->u32
{
    var n: u32
    while deref p < b.count and b[deref p] >= '0'_u8 and b[deref p] <= '9'_u8
    {
        n       = n * 10 + (b[deref p] - '0'_u8)
        deref p += 1
    }
    if deref p < b.count
    {
        deref p += 1
    }
    return n
}

func solve(b: [..] const u8)->[2] u32
{
    var r: [2] u32
    var i: u64
    while i < b.count
    {
        if b[i] < '0'_u8 or b[i] > '9'_u8
        {
            i += 1
            continue
        }

        let a = num(b, ref i), b2 = num(b, ref i), c = num(b, ref i), d = num(b, ref i)
        if (a <= c and b2 >= d) or (c <= a and d >= b2)
        {
            r[0] += 1
        }
        if a <= d and c <= b2
        {
            r[1] += 1
        }
    }
    return r
}

const CT = #run solve(Input)
#assert(CT[0] == 2 and CT[1] == 4)

#test
{
    let r = solve(Input)
    Swag.require(r[0] == 2 and r[1] == 4)
}
