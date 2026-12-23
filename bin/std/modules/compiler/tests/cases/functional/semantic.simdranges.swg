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
               for i in count { into[i] = (i + seed) * #wrap 0x9E3779B97F4A7C15 ^ (seed << 40) }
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
