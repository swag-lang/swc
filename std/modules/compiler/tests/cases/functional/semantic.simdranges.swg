#global private

using Core

// Operations on vectors against what the same work on lanes gives. Each program prints nothing but what differs.

// A pattern that only the run knows moves the lanes of one vector, or of two.
#test
{
    let source =
        #raw """func next(state: *u64)->u64
           {
               deref state = deref state * #wrap 6364136223846793005 + #wrap 1442695040888963407
               return deref state >> 24
           }
           #main
           {
               var state = 5_u64
               for turn in 40
               {
                   var a, b, p: [32] u8
                   for i in 32
                   {
                       a[i] = cast #wrap (u8, next(ref state))
                       b[i] = cast #wrap (u8, next(ref state))
                       p[i] = cast #wrap (u8, next(ref state))
                   }
                   BODY
               }
           }"""
    let body =
        #raw """scope
                   {
                       let x = deref cast(*const VEC, ref a[0])
                       let y = deref cast(*const VEC, ref b[0])
                       let q = deref cast(*const VEC, ref p[0])
                       let one = Swag.vecShuffle(x, q)
                       let two = Swag.vecShuffle2(x, y, q)
                       for i in COUNT
                       {
                           let at = cast(u64, q[i]) & (COUNT * 2 - 1)
                           if one[i] != x[at & (COUNT - 1)] { Swag.print("VEC one ", turn, " ", i, "\n") }
                           if two[i] != (at < COUNT ? x[at] : y[at - COUNT]) { Swag.print("VEC two ", turn, " ", i, "\n") }
                       }
                   }
           """
    const Shapes: [6] {name: string, count: string} = [
        {"#simd [16] u8", "16"}, {"#simd [8] u16", "8"}, {"#simd [4] u32", "4"}, {"#simd [2] u64", "2"},
        {"#simd [8] u32", "8"}, {"#simd [4] u64", "4"}]
    var all: String
    for ref shape in Shapes
    {
        var part = String.from(body)
        part.replace("VEC", shape.name)
        part.replace("COUNT", shape.count)
        all.append(part.toString())
    }

    var program = String.from(source)
    program.replace("BODY", all.toString())
    expectOutput(program.toString(), "")
}

// Rotations by every kind of count, and the products of 52 bits.
#test
{
    if not Swag.hasCpuFeature(.PackedRotate) or not Swag.hasCpuFeature(.MultiplyAdd52)
    {
        return
    }

    let source =
        #raw """func number(value: u64)->u64 => value
           #main
           {
               let a: #simd [4] u64 = [number(0x8000000000000001), number(0xFFFFFFFFFFFFFFFF), number(3), number(1 << 51)]
               let b: #simd [4] u64 = [number(5), number(0xFFFFFFFFFFFFFFFF), number(1 << 51), number(9)]
               let c: #simd [8] u32 = cast #bit (#simd [8] u32, a)
               let zero = Swag.vecRotateRight(a, 64)
               let one  = Swag.vecRotateRight(a, 1)
               let far  = Swag.vecRotateRight(c, 37)
               for i in 4 { if zero[i] != a[i] or one[i] != Swag.ror(a[i], 1) { Swag.print("wide ", i, "\n") } }
               for i in 8 { if far[i] != Swag.ror(c[i], 5) { Swag.print("narrow ", i, "\n") } }
               let low  = Swag.vecMultiplyAdd52Low(b, a, b)
               let high = Swag.vecMultiplyAdd52High(b, a, b)
               for i in 4
               {
                   const Mask = (1_u64 << 52) - 1
                   var top: u64
                   let bits = Swag.mulWide(a[i] & Mask, b[i] & Mask, ref top)
                   if low[i] != b[i] + #wrap (bits & Mask) { Swag.print("low ", i, "\n") }
                   if high[i] != b[i] + #wrap (top << 12 | bits >> 52) { Swag.print("high ", i, "\n") }
               }
           }"""
    expectOutput(source, "")
}

// The sums of bytes with weights at the ends of the range, when the ranges are the same memory too.
#test
{
    let source =
        #raw """func check(groups, seed: u64, overlaps: bool)
           {
               var memory: [512] u8
               var weights: [64] s8
               for i in 512 { memory[i] = seed == 0 ? 255 : cast #wrap (u8, (i * 31 + seed * 7) ^ (i >> 2)) }
               for i in 64 { weights[i] = i % 3 == 0 ? -128 : i % 3 == 1 ? 127 : cast #wrap (s8, i * seed) }
               var sums, totals: [16] u32
               for group in groups
               {
                   for lane in 16
                   {
                       totals[lane] = totals[lane] + #wrap sums[lane] * #wrap 64
                       for k in 4
                       {
                           let byte = memory[group * 64 + lane * 4 + k]
                           sums[lane] += byte
                           let product = cast(s32, byte) * weights[lane * 4 + k]
                           totals[lane] = totals[lane] + #wrap cast #bit (u32, product)
                       }
                   }
               }
               var apart: [2, 16] u32
               let into = overlaps ? cast(*[2, 16] u32, ref memory[32]) : ref apart
               Swag.vecWeightedByteSums(into, ref memory[0], ref weights, groups)
               for lane in 16
               {
                   if (deref into)[0, lane] != sums[lane] or (deref into)[1, lane] != totals[lane] { Swag.print(groups, " ", seed, " ", lane, "\n") }
               }
           }
           #main
           {
               for groups in 8_u64 { for seed in 4_u64 { check(groups, seed, false); check(groups, seed, true); } }
           }"""
    expectOutput(source, "")
}

// The carry-less products of ranges, bit by bit. No group leaves the state as it was.
#test
{
    if not Swag.hasCpuFeature(.WideCarrylessMultiply)
    {
        return
    }

    let source =
        #raw """func multiply(a, b: u64)->[2] u64
           {
               var result: [2] u64
               for i in 64
               {
                   if b >> i & 1
                   {
                       result[0] ^= a << i
                       result[1] ^= i == 0 ? 0 : a >> (64 - i)
                   }
               }
               return result
           }
           func fill(into: [*] u64, count, seed: u64)
           {
               for i in count { into[i] = ((i + seed) * #wrap 0x9E3779B97F4A7C15) ^ (seed << 40) }
           }
           #main
           {
               for groups in 3_u64
               {
                   var state: [5, 8] u64
                   var input: [64] u64
                   fill(ref state[0, 0], 40, 3)
                   fill(ref input[0], 64, 11)
                   var expected = state
                   for group in groups
                   {
                       for i in 16
                       {
                           let row = i / 4
                           let at  = i % 4 * 2
                           let low  = multiply(expected[row, at], state[4, at])
                           let high = multiply(expected[row, at + 1], state[4, at + 1])
                           for k in 2 { expected[row, at + k] = low[k] ^ high[k] ^ input[group * 32 + i * 2 + k] }
                       }
                   }
                   Swag.vecCarrylessMul2XorQuad(ref state, cast([*] const u8, ref input[0]), groups)
                   for i in 40 { if state[i / 8, i % 8] != expected[i / 8, i % 8] { Swag.print("fold ", groups, " ", i, "\n") } }
               }
               var data, factors: [32] u64
               fill(ref data[0], 32, 5)
               fill(ref factors[0], 32, 9)
               var sums: [4] u64 = [1, 2, 3, 4]
               var expected: [4] u64
               for i in 16
               {
                   let x = [Swag.byteSwap(data[i * 2 + 1]) ^ (i == 0 ? sums[0] : 0), Swag.byteSwap(data[i * 2]) ^ (i == 0 ? sums[1] : 0)]
                   for j in 2 { for k in 2
                   {
                       let part = multiply(x[j], factors[i * 2 + k])
                       expected[j + k] ^= part[0]
                       expected[j + k + 1] ^= part[1]
                   } }
               }
               let order: #simd [16] u8 = [15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0]
               Swag.vecCarrylessProductSum16(ref sums, cast(*const ([256] u8), ref data), ref factors, order)
               for i in 4 { if sums[i] != expected[i] { Swag.print("sum ", i, "\n") } }
           }"""
    expectOutput(source, "")
}

// Patterns that the compiler knows, close to what one instruction does or to nothing.
#test
{
    struct Shape
    {
        type:  string
        lane:  string
        count: u32
    }

    const Shapes: [6] Shape = [{"#simd [16] u8", "u8", 16}, {"#simd [8] u16", "u16", 8}, {"#simd [4] u32", "u32", 4}, {"#simd [2] u64", "u64", 2}, {"#simd [8] u32", "u32", 8}, {"#simd [4] u64", "u64", 4}]
    for seed in seedCount(2)
    {
        var dice = IrDice{seed}
        var text = String.from(
            #raw """func check(name: string, turn: u32, actual, expected: u64)
               {
                   if actual != expected { Swag.print(name, turn, " ") }
               }
               #main
               {
                   var from, other: [32] u8
                   for i in 32 { from[i] = cast(u8, i + 1); other[i] = cast(u8, 200 - i) }
            """)
        for ref shape in Shapes
        {
            text.append(Format.toString("scope { let x = deref cast(*const %, ref from[0]); let y = deref cast(*const %, ref other[0])\n", shape.type, shape.type))
            let count = shape.count
            let half  = count / 2
            for turn in 18_u32
            {
                // The lanes in order from somewhere, in turn from two places, the ones in place, or anything.
                let kind    = turn % 6
                let isPair  = dice.chance(60)
                let limit   = isPair ? count * 2 : count
                let start   = dice.below(limit)
                let next    = dice.below(limit)
                let noise   = dice.chance(20)
                var pattern: String
                var checks:  String
                for i in count
                {
                    var lane = dice.below(limit)
                    switch kind
                    {
                    case 0: lane = start + i
                    case 1: lane = (i % 2 ? next : start) + i / 2
                    case 2: lane = i + (dice.chance(50) ? count : 0)
                    case 3: lane = i ^ start
                    case 4: lane = (i < half ? start : next) / half * half + i % half
                    default: break
                    }

                    if noise and dice.chance(20)
                    {
                        lane = dice.below(limit)
                    }

                    lane %= limit
                    pattern.append(i ? ", " : "")
                    pattern.append(Format.toString("%", lane))
                    checks.append(Format.toString("check(\"%.%/\", %, r[%], %[%]); ", shape.lane, count, turn, i, lane < count ? "x" : "y", lane % count))
                }

                text.append(Format.toString("scope { let r = %(x%, [%]); % }\n", isPair ? "Swag.vecShuffle2" : "Swag.vecShuffle", isPair ? ", y" : "", pattern, checks))
            }

            text.append("}\n")
        }

        text.append("}\n")
        expectOutput(text.toString(), "")
    }
}

// Rotations by bytes, and products of lanes of 64 bits with bits that are known to be zero.
#test
{
    let source =
        #raw """func number(value: u64)->u64 => value
           #main
           {
               let a: #simd [4] u64 = [number(0x8123456789ABCDEF), number(0xFEDCBA9876543210), number(3), number(1 << 51)]
               let b: #simd [2] u64 = [number(0x0102030405060708), number(0xFFFFFFFF00000001)]
               let c = cast #bit (#simd [8] u32, a)
               let d = cast #bit (#simd [16] u16, a)
               let r0 = Swag.ror(a, 24_u8)
               let r1 = Swag.rol(a, 24_u8)
               let r2 = Swag.ror(b, 32_u8)
               let r3 = Swag.rol(c, 8_u8)
               let r4 = Swag.ror(d, 8_u8)
               let r5 = Swag.rol(b, 0_u8)
               for i in 4 { if r0[i] != Swag.ror(a[i], 24) or r1[i] != Swag.rol(a[i], 24) { Swag.print("a", i) } }
               for i in 2 { if r2[i] != Swag.ror(b[i], 32) or r5[i] != b[i] { Swag.print("b", i) } }
               for i in 8 { if r3[i] != Swag.rol(c[i], 8) { Swag.print("c", i) } }
               for i in 16 { if r4[i] != Swag.ror(d[i], 8) { Swag.print("d", i) } }
               let low: #simd [4] u64 = Swag.vecSplatWide(0xFFFFFFFF_u64)
               let some: #simd [4] u64 = Swag.vecSplatWide(0xFFFFFFFFFF_u64)
               let p = (a & low) * (r0 & low)
               let q = (a & some) * (r0 & low)
               let s = (a >> 32) * (r0 >> 31)
               for i in 4
               {
                   if p[i] != (a[i] & 0xFFFFFFFF) * #wrap (r0[i] & 0xFFFFFFFF) { Swag.print("p", i) }
                   if q[i] != (a[i] & 0xFFFFFFFFFF) * #wrap (r0[i] & 0xFFFFFFFF) { Swag.print("q", i) }
                   if s[i] != (a[i] >> 32) * #wrap (r0[i] >> 31) { Swag.print("s", i) }
               }
           }"""
    expectOutput(source, "")
}
