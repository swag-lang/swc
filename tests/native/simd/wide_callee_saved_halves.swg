#global private

// A callee saves only the low half of a nonvolatile vector register, so a 256-bit value of the
// caller cannot stay in one across the call, while values that end before the call still use them.

alias Wide = #simd [4] u64

var g_Table: [10] Wide

// Ten values live at once take the nonvolatile vector registers before the table is overwritten.
#[Swag.NoInline]
func churnTable()->Wide
{
    let a0 = g_Table[0]
    let a1 = g_Table[1]
    let a2 = g_Table[2]
    let a3 = g_Table[3]
    let a4 = g_Table[4]
    let a5 = g_Table[5]
    let a6 = g_Table[6]
    let a7 = g_Table[7]
    let a8 = g_Table[8]
    let a9 = g_Table[9]
    for i in g_Table.count
    {
        g_Table[i] = g_Table[i] ^ cast(Wide, [0xFFFF_0000_0000_0000_u64, 0xFFFF_0000_0000_0000, 0xFFFF_0000_0000_0000, 0xFFFF_0000_0000_0000])
    }

    return (a0 + a9) ^ (a1 + a8) ^ (a2 + a7) ^ (a3 + a6) ^ (a4 + a5)
}

#[Swag.NoInline]
func combineAcrossCall()->Wide
{
    let b0      = g_Table[0] + g_Table[9]
    let b1      = g_Table[1] + g_Table[8]
    let b2      = g_Table[2] + g_Table[7]
    let b3      = g_Table[3] + g_Table[6]
    let b4      = g_Table[4] + g_Table[5]
    let b5      = g_Table[0] ^ g_Table[5]
    let b6      = g_Table[1] ^ g_Table[6]
    let b7      = g_Table[2] ^ g_Table[7]
    let b8      = g_Table[3] ^ g_Table[8]
    let b9      = g_Table[4] ^ g_Table[9]
    let churned = churnTable()
    return ((b0 + b1) ^ (b2 + b3)) + ((b4 ^ b5) + (b6 ^ b7)) + (b8 ^ b9) + churned
}

#test
{
    var table: [10] [4] u64
    for i in 10
    {
        for lane in 4
        {
            table[i][lane]   = (cast(u64, i * 4 + lane) + 1) * 0x0101_0101_0101_0101
            g_Table[i][lane] = table[i][lane]
        }
    }

    let result = combineAcrossCall()
    for lane in 4
    {
        var t: [10] u64
        for i in 10
        {
            t[i] = table[i][lane]
        }

        let churned  = (t[0] + t[9]) ^ (t[1] + t[8]) ^ (t[2] + t[7]) ^ (t[3] + t[6]) ^ (t[4] + t[5])
        let expected = (((t[0] + t[9]) + (t[1] + t[8])) ^ ((t[2] + t[7]) + (t[3] + t[6]))) +
                       (((t[4] + t[5]) ^ (t[0] ^ t[5])) + ((t[1] ^ t[6]) ^ (t[2] ^ t[7]))) +
                       ((t[3] ^ t[8]) ^ (t[4] ^ t[9])) + churned
        Swag.require(result[lane] == expected)
    }
}
