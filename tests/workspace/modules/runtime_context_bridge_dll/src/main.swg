using RuntimeCtxBase

public const CTX_SHARED_INIT_FLAG    = 0x0008_u64
public const CTX_SHARED_PREMAIN_FLAG = 0x0010_u64
public const CTX_SHARED_DROP_FLAG    = 0x0020_u64

private var g_InitEntryCount: u32

#init
{
    g_InitEntryCount += 1
    Swag.assert(g_InitEntryCount == 1)
    Swag.assert((Swag.getContext().user1 & CTX_BASE_INIT_FLAG) != 0)
    Swag.assert(Swag.getContext().allocator != null)
    Swag.getContext().user1 |= CTX_SHARED_INIT_FLAG
}

#premain
{
    Swag.assert((Swag.getContext().user1 & CTX_BASE_PREMAIN_FLAG) != 0)
    Swag.getContext().user1 |= CTX_SHARED_PREMAIN_FLAG
}

#drop
{
    Swag.assert(Swag.getContext().user0 == 43)
    Swag.getContext().user1 |= CTX_SHARED_DROP_FLAG
}

public func ctxSharedReadContext()->u64
{
    return ctxBaseReadContext()
}

public func ctxSharedContextMarker()->u64
{
    return ctxBaseContextMarker()
}

// Panics from inside this module, so an executable that took its code in can check that its stack
// trace names this frame.
#[Swag.NoInline]
public func ctxSharedPanic()
{
    Swag.panic("raised by a dependency", #curlocation)
}

// Exercise exe -> dll calls with a wide ABI surface: scalars, aggregates, pointers and struct returns.
public alias CtxAbiAlias = s32

public enum CtxAbiEnum: u16
{
    A = 17
    B = 123
}

private func ctxAbiEnumScore(value: CtxAbiEnum)->s32 => value == .A ? 7 : 11

public impl CtxAbiEnum
{
    mtd const score()->s32 => ctxAbiEnumScore(me)
}

public struct CtxAbiPair
{
    public
    {
        a: s32
        b: s32
    }
}

public struct CtxAbiPayload
{
    public
    {
        a0: u64
        a1: u64
        a2: u64
        a3: u64
    }
}

public struct CtxAbiOffsets
{
    public
    {
        a: u8
        b: u16
        c: u32
        d: u64
    }
}

public struct CtxAbiNested
{
    public
    {
        p: CtxAbiPair
        q: CtxAbiPayload
    }
}

public struct CtxAbiFloatPack
{
    public
    {
        r: f64
        g: f64
        b: f64
    }
}

// Two floats in eight bytes: the size of a pair of integers, but the ABI hands it back in a
// float register rather than an integer one. Nothing else here covers that class.
public struct CtxAbiFloatPair
{
    public
    {
        x: f32
        y: f32
    }
}

public struct CtxAbiCalculator
{
    public base: s32
}

public struct CtxClosureByteSet
{
    public
    {
        values: [4] u8
        count:  u32
    }
}

public struct CtxSelfBufferSet
{
    public
    {
        buffer:  maybe [*] u8
        count:   u32
        storage: [4] u8
    }
}

public impl CtxClosureByteSet
{
    #[Swag.NoInline]
    mtd const contains(value: u8)->bool
    {
        return ctxSharedContains(values, count, value)
    }
}

public impl CtxSelfBufferSet
{
    mtd opPostMove()
    {
        if buffer
        {
            buffer = cast([*] u8, ref storage[0])
        }
    }

    mtd opPostCopy()
    {
        if buffer
        {
            buffer = cast([*] u8, ref storage[0])
        }
    }

    #[Swag.NoInline]
    mtd const toSlice()->[..] const u8
    {
        Swag.assert(buffer == cast([*] u8, ref storage[0]))
        return Swag.makeSlice(buffer, count)
    }

    #[Swag.NoInline]
    mtd const contains(value: u8)->bool
    {
        Swag.assert(buffer == cast([*] u8, ref storage[0]))
        return ctxSharedContains(.toSlice(), count, value)
    }

    #[Swag.NoInline]
    mtd const containsViaGeneric(value: u8)->bool
    {
        Swag.assert(buffer == cast([*] u8, ref storage[0]))
        return ctxSharedContainsGeneric(.toSlice(), count, value)
    }
}

#[Swag.NoInline]
public func ctxSharedMakeSelfBufferSet(a: u8, b: u8, c: u8, d: u8, count: u32)->CtxSelfBufferSet
{
    var result: #returntype
    result.storage = [a, b, c, d]
    result.buffer  = cast([*] u8, ref result.storage[0])
    result.count   = count
    return result
}

#[Swag.NoInline]
public func ctxSharedContains(values: [..] const u8, count: u32, value: u8)->bool
{
    for i in count
    {
        if values[i] == value
        {
            return true
        }
    }

    return false
}

#[Swag.NoInline]
public func ctxSharedContainsGeneric!{T}(values: [..] const T, count: u32, value: T)->bool
{
    for i in count
    {
        if values[i] == value
        {
            return true
        }
    }

    return false
}

public impl CtxClosureByteSet
{
    #[Swag.NoInline]
    mtd const containsViaGeneric(value: u8)->bool
    {
        return ctxSharedContainsGeneric(values, count, value)
    }
}

public func ctxSharedPassString(text: string)->string
{
    return text
}

#[Swag.NoInline]
public func ctxSharedInvokeUnary(value: u8, cb: func||(u8)->bool)->bool
{
    return cb(value)
}

#[Swag.NoInline]
public func ctxSharedInvokeGeneric!{T}(value: T, cb: func||(T)->bool)->bool
{
    return cb(value)
}

#[Swag.NoInline]
public func ctxSharedAllOf!{T}(values: [..] const T, cb: func||(T)->bool)->bool
{
    for v in values
    {
        if not cb(v)
        {
            return false
        }
    }

    return true
}

public func ctxSharedPassStringAt(text: string, idx: s32)->u8
{
    return text[idx]
}

public func ctxSharedPassArray(values: [4] s32)->[4] s32
{
    return values
}

public func ctxSharedPassPair(value: CtxAbiPair)->CtxAbiPair
{
    return value
}

public func ctxSharedPassPairSum(value: CtxAbiPair)->s32
{
    return value.a + value.b
}

public func ctxSharedPassPayload(value: CtxAbiPayload)->CtxAbiPayload
{
    return value
}

public func ctxSharedPassOffsets(value: CtxAbiOffsets)->u64
{
    return cast(u64, value.a) + cast(u64, value.b) + cast(u64, value.c) + value.d
}

public func ctxSharedPassPointer(value: maybe *void)->maybe *void
{
    return value
}

public func ctxSharedPassMixed(a: s32, b: string, c: CtxAbiPair, d: [2] s32, e: maybe *void)->s32
{
    return a + cast(s32, b[0]) + c.a + d[1] + cast(s32, (e != null))
}

public func ctxSharedPassConstRef(value: CtxAbiPair)->s32
{
    return value.a + value.b
}

public func ctxSharedPassScalars(a0: s8, a1: s16, a2: s32, a3: s64, a4: u8, a5: u16, a6: u32, a7: u64, a8: f32, a9: f64, a10: bool, a11: rune)->s32
{
    return cast(s32, a0) + cast(s32, a1) + a2 + cast(s32, a3) + cast(s32, a4) + cast(s32, a5) + cast(s32, a6) + cast(s32, a7) + cast(s32, a8) + cast(s32, a9) + cast(s32, a10) + cast(s32, a11)
}

public func ctxSharedPassBoolRunePositions(a: bool, b: s32, c: rune, d: s32, e: bool, f: rune)->s32
{
    return cast(s32, a) + b + cast(s32, c) + d + cast(s32, e) + cast(s32, f)
}

public func ctxSharedPassAliasEnum(a: s32, b: CtxAbiAlias, c: CtxAbiEnum, d: s32)->s32
{
    return a + b + cast(s32, cast(u16, c)) + d
}

public func ctxSharedPassSlice(values: [..] const s32, idx: s32)->s32
{
    return values[idx]
}

public func ctxSharedPassAggregatePositions(a: maybe *void, b: [2] s32, c: string, d: CtxAbiPair, e: CtxAbiPayload)->u64
{
    return cast(u64, b[1]) + cast(u64, d.a) + e.a3 + cast(u64, c[0]) + cast(u64, (a != null))
}

public func ctxSharedPassNested(value: CtxAbiNested, extra: s32)->u64
{
    return cast(u64, value.p.a) + cast(u64, value.p.b) + value.q.a0 + value.q.a3 + cast(u64, extra)
}

public func ctxSharedPassKindof(value: CtxAbiPair, payload: CtxAbiPayload, text: string, p: maybe *void, values: [2] s32, e: CtxAbiEnum)->bool
{
    return #typeof(value) == CtxAbiPair and
           #typeof(payload) == CtxAbiPayload and
           #typeof(text) == string and
           #typeof(p) == maybe *void and
           #typeof(values[1]) == s32 and
           #typeof(e) == CtxAbiEnum
}

public func ctxSharedPassNestedArray(value: CtxAbiNested, array0: [2] CtxAbiPair)->s32
{
    return value.p.a + array0[0].b + array0[1].a
}

public func ctxSharedWritePair(dst: *CtxAbiPair, a: s32, b: s32)
{
    Swag.assert(dst != null)
    dst.a = a
    dst.b = b
}

public func ctxSharedWritePayload(dst: *CtxAbiPayload, seed: u64)
{
    Swag.assert(dst != null)
    dst.a0 = seed + 1
    dst.a1 = seed + 2
    dst.a2 = seed + 3
    dst.a3 = seed + 4
}

public func ctxSharedMakePair(a: s32, b: s32)->CtxAbiPair
{
    return {a: a, b: b}
}

public func ctxSharedMakePayload(seed: u64)->CtxAbiPayload
{
    var result: #returntype
    result.a0 = seed + 1
    result.a1 = seed + 2
    result.a2 = seed + 3
    result.a3 = seed + 4
    return result
}

public func ctxSharedMakeOffsets(a: u8, b: u16, c: u32, d: u64)->CtxAbiOffsets
{
    return {a: a, b: b, c: c, d: d}
}

public func ctxSharedMakeNested(seed: s32)->CtxAbiNested
{
    var result: #returntype
    result.p.a  = seed
    result.p.b  = seed + 1
    result.q.a0 = cast(u64, seed) + 10
    result.q.a1 = cast(u64, seed) + 20
    result.q.a2 = cast(u64, seed) + 30
    result.q.a3 = cast(u64, seed) + 40
    return result
}

public func ctxSharedMakeFloatPair(x: f32, y: f32)->CtxAbiFloatPair
{
    return {x: x, y: y}
}

// 'CtxAbiCursor.position' and 'ctxAbiCursorPosition' name different things, but flattening
// a scoped path and a camelCase name with the same separator maps both to one exported
// symbol. The two then share a linker name and every call to one lands in the other.
public struct CtxAbiCursor
{
    public pos: CtxAbiFloatPair
}

public impl CtxAbiCursor
{
    mtd const position()->CtxAbiFloatPair
    {
        return .pos
    }
}

public func ctxAbiCursorPosition()->CtxAbiFloatPair
{
    return {x: 91, y: 82}
}

#[Swag.Discardable]
public func ctxSharedFillPair(dst: *CtxAbiPair, a: s32, b: s32)->s32
{
    dst.a = a
    dst.b = b
    return 1
}

// The shape that broke the mouse: fill a local through its address with a call whose own
// result is dropped, then return a register-class aggregate built from it.
public func ctxSharedMakeFloatPairViaLocal(a: s32, b: s32)->CtxAbiFloatPair
{
    var tmp: CtxAbiPair
    ctxSharedFillPair(ref tmp, a, b)
    return {x: cast(f32, tmp.a), y: cast(f32, tmp.b)}
}

public func ctxSharedPassFloatPair(value: CtxAbiFloatPair)->CtxAbiFloatPair
{
    return value
}

public func ctxSharedFloatPairSum(value: CtxAbiFloatPair)->f32
{
    return value.x + value.y
}

public func ctxSharedMakeFloatPack(seed: f64)->CtxAbiFloatPack
{
    var result: #returntype
    result.r = seed
    result.g = seed + 0.25
    result.b = seed + 0.5
    return result
}

public func ctxSharedClonePayload(value: CtxAbiPayload)->CtxAbiPayload
{
    var result: #returntype = value
    return result
}

public func ctxSharedCloneFloatPack(value: CtxAbiFloatPack)->CtxAbiFloatPack
{
    var result: #returntype = value
    return result
}

public func ctxSharedScale(value: s32)->s32
{
    return value * 4
}

public func ctxSharedScale(value: f32)->f32
{
    return value * 4
}

public impl CtxAbiCalculator
{
    func make(base: s32)->CtxAbiCalculator
    {
        return CtxAbiCalculator{base}
    }

    func resolve(value: s32)->s32
    {
        return value + 100
    }

    mtd resolve(value: s32)->s32
    {
        return .base + value + 1000
    }

    mtd const add(value: s32)->s32
    {
        return .base + value
    }

    mtd const add(value: f32)->f32
    {
        return cast(f32, .base) + value
    }

    mtd const sub(value: s32)->s32
    {
        return .base - value
    }

    mtd const makePair(delta: s32)->CtxAbiPair
    {
        return {a: .base + delta, b: .base - delta}
    }

    mtd const makePayload(seed: u64)->CtxAbiPayload
    {
        return ctxSharedMakePayload(seed + cast(u64, .base))
    }
}
