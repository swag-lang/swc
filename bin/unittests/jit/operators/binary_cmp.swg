#global private

enum CmpEnum: u16
{
    A = 10
    B = 20
}

#test
{
    func eqS32(a: s32, b: s32)->bool { return a == b }
    const V0 = #run eqS32(42, 42)
    const V1 = #run eqS32(42, 43)
    #assert(V0)
    #assert(not V1)
}

#test
{
    func neS64(a: s64, b: s64)->bool { return a != b }
    const V0 = #run neS64(5000000000_s64, 5000000001_s64)
    const V1 = #run neS64(5000000000_s64, 5000000000_s64)
    #assert(V0)
    #assert(not V1)
}

#test
{
    func ltS32(a: s32, b: s32)->bool { return a < b }
    const V0 = #run ltS32(-5, 12)
    const V1 = #run ltS32(12, -5)
    #assert(V0)
    #assert(not V1)
}

#test
{
    func leS32(a: s32, b: s32)->bool { return a <= b }
    const V0 = #run leS32(12, 12)
    const V1 = #run leS32(13, 12)
    #assert(V0)
    #assert(not V1)
}

#test
{
    func gtU64(a: u64, b: u64)->bool { return a > b }
    const V0 = #run gtU64(0xFFFF_FFFF_FFFF_FFFF_u64, 1_u64)
    const V1 = #run gtU64(1_u64, 0xFFFF_FFFF_FFFF_FFFF_u64)
    #assert(V0)
    #assert(not V1)
}

#test
{
    func geU64(a: u64, b: u64)->bool { return a >= b }
    const V0 = #run geU64(9_u64, 9_u64)
    const V1 = #run geU64(8_u64, 9_u64)
    #assert(V0)
    #assert(not V1)
}

#test
{
    func cmpInt3Way(a: s32, b: s32)->s32 { return a <=> b }
    const V0 = #run cmpInt3Way(1, 2)
    const V1 = #run cmpInt3Way(2, 1)
    const V2 = #run cmpInt3Way(7, 7)
    #assert(V0 == -1)
    #assert(V1 == 1)
    #assert(V2 == 0)
}

#test
{
    func cmpEnum(a: CmpEnum, b: CmpEnum)->bool { return a == b }
    const V0 = #run cmpEnum(CmpEnum.A, CmpEnum.A)
    const V1 = #run cmpEnum(CmpEnum.A, CmpEnum.B)
    #assert(V0)
    #assert(not V1)
}

#test
{
    func cmpEnumOrder(value: CmpEnum)->bool { return value >= .A and value <= .B }
    #assert(#run cmpEnumOrder(CmpEnum.A))
    #assert(#run cmpEnumOrder(CmpEnum.B))
}

#test
{
    func cmpPointer(a: maybe *void, b: maybe *void)->bool { return a != b }
    const V0 = #run cmpPointer(cast(*void, 0x1234_u64), cast(*void, 0x5678_u64))
    const V1 = #run cmpPointer(cast(*void, 0x1234_u64), cast(*void, 0x1234_u64))
    const V2 = #run cmpPointer(null, cast(*void, 0x1_u64))
    #assert(V0)
    #assert(not V1)
    #assert(V2)
}

#test
{
    func cmpMixedFloat(a: f32, b: f64)->bool { return a < b }
    const V0 = #run cmpMixedFloat(1.25_f32, 2.0_f64)
    const V1 = #run cmpMixedFloat(3.5_f32, 2.0_f64)
    #assert(V0)
    #assert(not V1)
}

#test
{
    func cmpFloat3Way(a: f64, b: f64)->s32 { return a <=> b }
    const V0 = #run cmpFloat3Way(1.5_f64, 2.5_f64)
    const V1 = #run cmpFloat3Way(2.5_f64, 1.5_f64)
    const V2 = #run cmpFloat3Way(3.25_f64, 3.25_f64)
    #assert(V0 == -1)
    #assert(V1 == 1)
    #assert(V2 == 0)
}

#test
{
    func cmpBad(a: bool, b: s32)->bool { return a < b }     // swc-expected-error {{sema_err_compare_operand_type}}
}

#test
{
    func cmpAbiMix(
        a0: s8, a1: u16, a2: rune, a3: bool,
        a4: f32, a5: f64, a6: s64, a7: u64,
        a8: *void, a9: CmpEnum)->bool
    {
        return cast(s32, a0) < cast(s32, a1) and
               cast(s32, a2) >= 65 and
               a3 == true and
               a4 <= cast(f32, a5) and
               a6 < cast(s64, a7) and
               a8 != null and
               a9 == CmpEnum.B
    }

    const V0 = #run cmpAbiMix(
        -3_s8, 10_u16, 'A', true,
        2.5_f32, 3.0_f64, 20_s64, 30_u64,
        cast(*void, 0x1111_u64), CmpEnum.B)

    const V1 = #run cmpAbiMix(
        10_s8, 10_u16, 'A', true,
        2.5_f32, 3.0_f64, 20_s64, 30_u64,
        cast(*void, 0x1111_u64), CmpEnum.B)

    #assert(V0)
    #assert(not V1)
}

#test
{
    func cmpOrChain(a: s32, b: s32, c: s32)->bool
    {
        return a < b or b < c
    }

    const V0 = #run cmpOrChain(1, 2, 1)
    const V1 = #run cmpOrChain(3, 2, 1)
    const V2 = #run cmpOrChain(3, 2, 4)
    #assert(V0)
    #assert(not V1)
    #assert(V2)
}

#test
{
    func cmpAndOrPrecedence(a: s32, b: s32, c: s32)->bool
    {
        return a < b or b < c and c == 4
    }

    const V0 = #run cmpAndOrPrecedence(1, 2, 0)
    const V1 = #run cmpAndOrPrecedence(5, 2, 4)
    const V2 = #run cmpAndOrPrecedence(5, 2, 3)
    #assert(V0)
    #assert(V1)
    #assert(not V2)
}

#test
{
    func cmpLogicalInt(a: s32, b: s32)->bool
    {
        return a and b
    }

    const V0 = #run cmpLogicalInt(1, 2)
    const V1 = #run cmpLogicalInt(1, 0)
    const V2 = #run cmpLogicalInt(0, 2)
    #assert(V0)
    #assert(not V1)
    #assert(not V2)
}

#test
{
    func cmpLogicalPointer(p: maybe *void, flag: bool)->bool
    {
        return p and flag
    }

    const V0 = #run cmpLogicalPointer(cast(*void, 0x1_u64), true)
    const V1 = #run cmpLogicalPointer(cast(maybe *void, 0_u64), true)
    const V2 = #run cmpLogicalPointer(cast(*void, 0x1_u64), false)
    #assert(V0)
    #assert(not V1)
    #assert(not V2)
}

#test
{
    struct LogicalBad
    {
        value: s32
    }

    func cmpLogicalBadLeft(a: LogicalBad, b: bool)->bool { return a and b }     // swc-expected-error {{sema_err_binary_operand_type}}
}

#test
{
    func cmpLogicalBadRight(a: bool, b: [2] s32)->bool { return a or b }     // swc-expected-error {{sema_err_binary_operand_type}}
}

#test
{
    func cmpLogicalStressInts(a: s32, b: s32, c: s32, d: s32, e: s32)->s32
    {
        var acc: s32 = 0
        if a and b and c and d and e
        {
            acc += 1
        }
        if a or b or c or d or e
        {
            acc += 2
        }
        if (a and b) or (c and d) or e
        {
            acc += 4
        }
        if (a or b) and (c or d) and e
        {
            acc += 8
        }
        return acc
    }

    const V0 = #run cmpLogicalStressInts(1, 1, 1, 1, 1)
    const V1 = #run cmpLogicalStressInts(1, 0, 1, 1, 0)
    const V2 = #run cmpLogicalStressInts(0, 0, 0, 0, 0)
    #assert(V0 == 15)
    #assert(V1 == 6)
    #assert(V2 == 0)
}

#test
{
    func cmpLogicalStressPtr(p: maybe *void, q: maybe *void, x: s32, y: s32, flag: bool)->s32
    {
        var acc: s32 = 0
        if p and (x < y or flag)
        {
            acc += 1
        }
        if q or (x > y and flag)
        {
            acc += 2
        }
        if (p and q) or (x == y)
        {
            acc += 4
        }
        if p and q and flag
        {
            acc += 8
        }
        return acc
    }

    const V0 = #run cmpLogicalStressPtr(cast(*void, 0x10_u64), null, 1, 2, false)
    const V1 = #run cmpLogicalStressPtr(cast(*void, 0x10_u64), cast(*void, 0x20_u64), 3, 1, true)
    const V2 = #run cmpLogicalStressPtr(null, null, 3, 1, true)
    #assert(V0 == 1)
    #assert(V1 == 15)
    #assert(V2 == 2)
}

#test
{
    func cmpAndOrPrecedenceStress(a: bool, b: bool, c: bool, d: bool, e: bool, f: bool)->bool
    {
        return a or b and c or d and e or f
    }

    const V0 = #run cmpAndOrPrecedenceStress(false, true, false, true, true, false)
    const V1 = #run cmpAndOrPrecedenceStress(false, true, false, true, false, false)
    const V2 = #run cmpAndOrPrecedenceStress(true, false, false, false, false, false)
    #assert(V0)
    #assert(not V1)
    #assert(V2)
}

#test
{
    func cmpAndOrLoopStress(values: [6] s32)->s32
    {
        var acc: s32 = 0
        for v, i in values
        {
            if (v > 0 and (i & 1) == 0) or (v < 0 and (i & 1) == 1)
            {
                acc += v
            }
        }

        return acc
    }

    const V0 = #run cmpAndOrLoopStress([5, -4, 3, -2, 1, -6])
    const V1 = #run cmpAndOrLoopStress([-5, 4, -3, 2, -1, 6])
    #assert(V0 == -3)
    #assert(V1 == 0)
}

interface ICompareAllocator
{
    mtd reserve()->u32
}

struct CompareAllocator
{
    id: u32
}

impl ICompareAllocator for CompareAllocator
{
    mtd impl reserve()->u32 => .id
}

struct CompareAllocatorHolder
{
    allocator: maybe ICompareAllocator
}

impl CompareAllocatorHolder
{
    mtd needsAllocator()->bool
    {
        return .allocator == null
    }

    mtd needsAllocatorLeft()->bool
    {
        return null == .allocator
    }

    mtd hasAllocator()->bool
    {
        return .allocator != null
    }
}

func cmpInterfaceFieldNullChecks()->bool
{
    var holder = CompareAllocatorHolder{}
    if not holder.needsAllocator() or not holder.needsAllocatorLeft() or holder.hasAllocator()
    {
        return false
    }

    var alloc = CompareAllocator{id: 55}
    holder.allocator = alloc
    return not holder.needsAllocator() and
           not holder.needsAllocatorLeft() and
           holder.hasAllocator() and
           holder.allocator.reserve() == 55
}

#test
{
    const V0 = #run cmpInterfaceFieldNullChecks()
    #assert(V0)
}
