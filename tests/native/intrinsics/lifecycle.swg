#global private
// This file asserts the RAW 'Swag.drop'/'Swag.postCopy'/'Swag.postMove'/'Swag.init' mechanics,
// including reading storage after 'Swag.drop': lifecycle safety (use-after-move check +
// poisoning) is disabled for the whole file.
#global #[Swag.Safety(.Lifecycle, false), Swag.Sanity(.Lifecycle, false)]
using Swag

var DropCount:        u32 = 0
var DropTrace:        s64 = 0
var DropCompactTrace: s64 = 0
var PostCopyCount:    u32 = 0
var PostMoveCount:    u32 = 0

func resetLifecycleHooks()
{
    DropCount        = 0
    DropTrace        = 0
    DropCompactTrace = 0
    PostCopyCount    = 0
    PostMoveCount    = 0
}

func helperFree(buffer: maybe [*] void, size: u64, allocator: maybe IAllocator = null)
{
    if not buffer
    {
        return
    }

    var req: AllocatorRequest
    req.size    = size
    req.address = buffer

    let talloc = unwrap (allocator orelse Swag.getContext().allocator)
    talloc.free(ref req)
}

func helperRealloc(buffer: maybe [*] void, newSize: u64, oldSize: u64, allocator: maybe IAllocator = null)->maybe [*] void
{
    var req: AllocatorRequest
    req.address = buffer
    req.size    = newSize
    req.oldSize = oldSize

    let talloc = unwrap (allocator orelse Swag.getContext().allocator)
    talloc.realloc(ref req)
    return req.address
}

func memoryLikeFree(buffer: maybe [*] void, size: u64, allocator: maybe IAllocator = null, hint: maybe string = null, loc = #callerlocation)
{
    if not buffer
    {
        return
    }

    var req: AllocatorRequest
    req.callerLoc = loc
    req.size      = size
    req.address   = buffer
    req.hint      = hint

    let talloc = unwrap (allocator orelse Swag.getContext().allocator)
    talloc.free(ref req)
}

func memoryLikeRealloc(buffer: maybe [*] void, newSize: u64, oldSize: u64, allocator: maybe IAllocator = null, alignment: u16 = 0, hint: maybe string = null, loc = #callerlocation)->maybe [*] void
{
    var req: AllocatorRequest
    req.callerLoc = loc
    req.hint      = hint
    req.address   = buffer
    req.size      = newSize
    req.oldSize   = oldSize
    req.alignment = alignment

    let talloc = unwrap (allocator orelse Swag.getContext().allocator)
    talloc.realloc(ref req)
    return req.address
}

struct IntrinsicInfo
{
    first:     s32
    second:    s32
    third:     s32
    drops:     u32
    dropTrace: s64
    postCopy:  u32
    postMove:  u32
}

struct InitInfo
{
    scalarDefault:         s32
    scalarExplicitScaled:  s32
    arrayDefaultTrace:     s32
    arrayExplicitTrace:    s32
    structDefaultTrace:    s32
    structExplicitTrace:   s32
    structArrayCountTrace: s32
    structArrayWholeTrace: s32
}

struct InitRgb
{
    r: s32 = 1
    g: s32 = 2
    b: s32 = 3
}

enum IntrinsicStrictEnum: u32
{
    Zero = 0,
    A    = 1,
    B    = 2
}

#[Swag.Strict]
alias IntrinsicStrictEnumAlias   = IntrinsicStrictEnum

#[Swag.Strict]
alias IntrinsicStrictIntAlias    = s32

#[Swag.Strict]
alias IntrinsicStrictFloatAlias  = f32

#[Swag.Strict]
alias IntrinsicStrictS32Ptr      = *s32

#[Swag.Strict]
alias IntrinsicStrictStringAlias = string

struct Tracked
{
    value: s32 = 5
}

impl Tracked
{
    mtd opDrop()
    {
        DropCount += 1
        DropTrace = DropTrace * 100 + cast(s64, .value)
    }

    mtd opPostCopy()
    {
        PostCopyCount += 1
        .value        += 10
    }

    mtd opPostMove()
    {
        PostMoveCount += 1
        .value        += 20
    }
}

#[Swag.Strict]
alias LifecycleStrictTrackedPtr = *Tracked

struct EmbeddedTracked
{
    inner: Tracked
}

struct EmbeddedTrackedArray
{
    inner: [2] Tracked
}

struct EmbeddedTrackedWithOps
{
    inner: Tracked
}

struct ResizeTracked
{
    value: s32
}

struct DropOnlyTracked
{
    value: s32
}

impl DropOnlyTracked
{
    mtd opDrop()
    {
        DropCount += 1
        DropTrace = DropTrace * 100 + cast(s64, .value)
    }
}

struct AutoDropPair
{
    first:  DropOnlyTracked
    second: DropOnlyTracked
}

struct AutoDropNested
{
    head:  DropOnlyTracked
    pairs: [2] AutoDropPair
    tail:  DropOnlyTracked
}

struct AutoDropBranch
{
    head: DropOnlyTracked
    pair: AutoDropPair
}

struct CompactDropTracked
{
    value: s32
}

impl CompactDropTracked
{
    mtd opDrop()
    {
        DropCount        += 1
        DropCompactTrace = DropCompactTrace * 10 + cast(s64, .value)
    }
}

struct AutoCompactPair
{
    first:  CompactDropTracked
    second: CompactDropTracked
}

struct AutoCompactBranch
{
    head: CompactDropTracked
    pair: AutoCompactPair
}

struct IntrinsicLifecycleErr
{
    using base: Swag.BaseError
    code:       s32 = 0
}

struct ResizeBuffer
{
    buffer: [*] ResizeTracked
    count:  u64
}

impl ResizeBuffer
{
    mtd resize(newCount: u64)
    {
        if newCount == .count
        {
            return
        }
        if newCount > .count
        {
            Swag.init(.buffer + .count, newCount - .count)
        }
        else
        {
            Swag.drop(.buffer + newCount, .count - newCount)
        }
        .count = newCount
    }
}

struct RemoveBuffer
{
    buffer: [*] DropOnlyTracked
    count:  u64
}

impl RemoveBuffer
{
    mtd removeAt(index: u64)
    {
        .count -= 1
        if index == .count
        {
            Swag.drop(.buffer + .count)
        }
        else
        {
            Swag.drop(.buffer + index)
            .buffer[index] = #relocate .buffer[.count]
        }
    }
}

struct OwnedDropBuffer
{
    allocator: maybe IAllocator
    buffer:    maybe [*] DropOnlyTracked
    count:     u64
    capacity:  u64
}

impl OwnedDropBuffer
{
    mtd free()
    {
        if not .buffer
        {
            return
        }

        Swag.drop(.buffer, .count)

        var req: AllocatorRequest
        req.size    = .capacity * #sizeof(DropOnlyTracked)
        req.address = .buffer
        let allocItf = unwrap .allocator
        allocItf.free(ref req)
        .buffer = null
    }
}

struct ReallocDropBuffer
{
    allocator: maybe IAllocator
    buffer:    maybe [*] DropOnlyTracked
    count:     u64
    capacity:  u64
}

impl ReallocDropBuffer
{
    mtd opDrop()
    {
        .free()
    }

    mtd reserve(newCapacity: u64)
    {
        if newCapacity <= .capacity
        {
            return
        }

        var req: AllocatorRequest
        req.size    = newCapacity * #sizeof(DropOnlyTracked)
        req.oldSize = .capacity * #sizeof(DropOnlyTracked)
        req.address = .buffer
        let allocItf = unwrap .allocator
        allocItf.realloc(ref req)
        .buffer   = cast(maybe [*] DropOnlyTracked, req.address)
        .capacity = newCapacity
    }

    mtd emplaceAddress(num: u64 = 1)->[*] DropOnlyTracked
    {
        .reserve(.count + num)
        .count += num
        let buffer = unwrap .buffer
        return buffer + .count - num
    }

    mtd free()
    {
        if not .buffer
        {
            return
        }

        Swag.drop(.buffer, .count)

        var req: AllocatorRequest
        req.size    = .capacity * #sizeof(DropOnlyTracked)
        req.address = .buffer
        let allocItf = unwrap .allocator
        allocItf.free(ref req)
        .buffer = null
    }
}

struct GenericOwnedBuffer!{T}
{
    allocator: maybe IAllocator
    buffer:    maybe [*] T
    count:     u64
    capacity:  u64
}

impl GenericOwnedBuffer
{
    mtd opDrop()
    {
        .free()
    }

    mtd reserve(newCapacity: u64)
    {
        if newCapacity <= .capacity
        {
            return
        }

        var req: AllocatorRequest
        req.size    = newCapacity * #sizeof(T)
        req.oldSize = .capacity * #sizeof(T)
        req.address = .buffer
        let allocItf = unwrap .allocator
        allocItf.realloc(ref req)
        .buffer   = cast(maybe [*] T, req.address)
        .capacity = newCapacity
    }

    mtd emplaceAddress(num: u64 = 1)->[*] T
    {
        .reserve(.count + num)
        .count += num
        let buffer = unwrap .buffer
        return buffer + .count - num
    }

    mtd free()
    {
        if not .buffer
        {
            return
        }

        Swag.drop(.buffer, .count)

        var req: AllocatorRequest
        req.size    = .capacity * #sizeof(T)
        req.address = .buffer
        let allocItf = unwrap .allocator
        allocItf.free(ref req)
        .buffer = null
    }
}

struct LazyAllocatorGenericBuffer!{T}
{
    allocator: maybe IAllocator
    buffer:    maybe [*] T
    count:     u64
    capacity:  u64
}

impl LazyAllocatorGenericBuffer
{
    mtd opDrop()
    {
        .free()
    }

    mtd reserve(newCapacity: u64)
    {
        if newCapacity <= .capacity
        {
            return
        }
        if .allocator == null
        {
            .allocator = Swag.getContext().allocator
        }

        var req: AllocatorRequest
        req.size    = newCapacity * #sizeof(T)
        req.oldSize = .capacity * #sizeof(T)
        req.address = .buffer
        let allocItf = unwrap .allocator
        allocItf.realloc(ref req)
        .buffer   = cast(maybe [*] T, req.address)
        .capacity = newCapacity
    }

    mtd emplaceAddress(num: u64 = 1)->[*] T
    {
        .reserve(.count + num)
        .count += num
        let buffer = unwrap .buffer
        return buffer + .count - num
    }

    mtd free()
    {
        if not .buffer
        {
            return
        }

        Swag.drop(.buffer, .count)

        var req: AllocatorRequest
        req.size    = .capacity * #sizeof(T)
        req.address = .buffer
        let allocItf = unwrap .allocator
        allocItf.free(ref req)
        .buffer = null
    }
}

struct HelperAllocatorGenericBuffer!{T}
{
    allocator: maybe IAllocator
    buffer:    maybe [*] T
    count:     u64
    capacity:  u64
}

impl HelperAllocatorGenericBuffer
{
    mtd opDrop()
    {
        .free()
    }

    mtd reserve(newCapacity: u64)
    {
        if newCapacity <= .capacity
        {
            return
        }
        if .allocator == null
        {
            .allocator = Swag.getContext().allocator
        }

        .buffer   = cast(maybe [*] T, helperRealloc(.buffer, newCapacity * #sizeof(T), .capacity * #sizeof(T), .allocator))
        .capacity = newCapacity
    }

    mtd emplaceAddress(num: u64 = 1)->[*] T
    {
        .reserve(.count + num)
        .count += num
        let buffer = unwrap .buffer
        return buffer + .count - num
    }

    mtd free()
    {
        if not .buffer
        {
            return
        }

        Swag.drop(.buffer, .count)
        helperFree(.buffer, .capacity * #sizeof(T), .allocator)
        .buffer = null
    }
}

struct MemoryAllocatorGenericBuffer!{T}
{
    allocator: maybe IAllocator
    buffer:    maybe [*] T
    count:     u64
    capacity:  u64
}

impl MemoryAllocatorGenericBuffer
{
    mtd opDrop()
    {
        .free()
    }

    mtd reserve(newCapacity: u64)
    {
        if newCapacity <= .capacity
        {
            return
        }
        if .allocator == null
        {
            .allocator = Swag.getContext().allocator
        }

        .buffer   = cast(maybe [*] T, memoryLikeRealloc(.buffer, newCapacity * #sizeof(T), .capacity * #sizeof(T), .allocator))
        .capacity = newCapacity
    }

    mtd emplaceAddress(num: u64 = 1)->[*] T
    {
        .reserve(.count + num)
        .count += num
        let buffer = unwrap .buffer
        return buffer + .count - num
    }

    mtd remove(index, num: u64)
    {
        if not num
        {
            return
        }

        // Drop the removed elements, then relocate the survivors into the freed slots.
        let buffer = unwrap .buffer
        Swag.drop(buffer + index, num)
        let shiftCount = .count - (index + num)
        for i in shiftCount
        {
            buffer[index + i] = #relocate buffer[index + num + i]
        }

        .count -= num
    }

    mtd clear()
    {
        if not .count
        {
            return
        }
        for index in .count
        {
            Swag.drop(.buffer + index)
        }
        .count = 0
    }

    mtd free()
    {
        if not .buffer
        {
            return
        }

        Swag.drop(.buffer, .count)
        memoryLikeFree(.buffer, .capacity * #sizeof(T), .allocator)
        .buffer = null
        .count, .capacity = 0
    }
}

struct PostCopyAllocatorGenericBuffer!{T}
{
    allocator: maybe IAllocator
    buffer:    maybe [*] T
    count:     u64
    capacity:  u64
}

impl PostCopyAllocatorGenericBuffer
{
    mtd opDrop()
    {
        .free()
    }

    mtd opPostCopy() {}

    mtd reserve(newCapacity: u64)
    {
        if newCapacity <= .capacity
        {
            return
        }
        if .allocator == null
        {
            .allocator = Swag.getContext().allocator
        }

        .buffer   = cast(maybe [*] T, helperRealloc(.buffer, newCapacity * #sizeof(T), .capacity * #sizeof(T), .allocator))
        .capacity = newCapacity
    }

    mtd emplaceAddress(num: u64 = 1)->[*] T
    {
        .reserve(.count + num)
        .count += num
        let buffer = unwrap .buffer
        return buffer + .count - num
    }

    mtd free()
    {
        if not .buffer
        {
            return
        }

        Swag.drop(.buffer, .count)
        helperFree(.buffer, .capacity * #sizeof(T), .allocator)
        .buffer = null
    }
}

impl EmbeddedTrackedWithOps
{
    mtd opDrop()
    {
        DropCount += 1
        DropTrace = DropTrace * 100 + 90
    }

    mtd opPostCopy()
    {
        PostCopyCount += 1
        .inner.value  += 100
    }

    mtd opPostMove()
    {
        PostMoveCount += 1
        .inner.value  += 200
    }
}

struct ReceiverLifecycleTracked
{
    value: s32 = 3
}

impl ReceiverLifecycleTracked
{
    mtd opDrop()
    {
        DropCount += 1
        DropTrace = DropTrace * 100 + cast(s64, .value)
    }

    mtd opPostCopy()
    {
        PostCopyCount += 1
        .value        += 10
    }

    mtd opPostMove()
    {
        PostMoveCount += 1
        .value        += 20
    }

    mtd reset()
    {
        Swag.init(me, 1)
    }

    mtd touchPostCopy()
    {
        Swag.postCopy(me, 1)
    }

    mtd touchPostMove()
    {
        Swag.postMove(me, 1)
    }

    mtd touchDrop()
    {
        Swag.drop(me, 1)
    }
}

func intrinsicSingleInfo()->IntrinsicInfo
{
    resetLifecycleHooks()
    var a = Tracked{1}
    var b = Tracked{2}
    Swag.postCopy(a)
    Swag.postMove(b)
    Swag.drop(a)
    return IntrinsicInfo{a.value, b.value, 0, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicArrayWholeInfo()->IntrinsicInfo
{
    resetLifecycleHooks()
    var arr: [2] Tracked = [Tracked{3}, Tracked{4}]
    Swag.postCopy(arr)
    Swag.drop(arr)
    return IntrinsicInfo{arr[0].value, arr[1].value, 0, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicArrayCountInfo()->IntrinsicInfo
{
    resetLifecycleHooks()
    var arr:   [3] Tracked = [Tracked{1}, Tracked{2}, Tracked{3}]
    var count: u64         = 2
    Swag.postMove(ref arr[0], count)
    Swag.drop(ref arr[0], count)
    return IntrinsicInfo{arr[0].value, arr[1].value, arr[2].value, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicStrictAliasPointerCountInfo()->IntrinsicInfo
{
    resetLifecycleHooks()
    var arr: [2] Tracked = [Tracked{5}, Tracked{6}]
    let ptr = cast(LifecycleStrictTrackedPtr, ref arr[0])
    Swag.postMove(ptr, 2)
    Swag.drop(ptr, 2)
    return IntrinsicInfo{arr[0].value, arr[1].value, 0, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicEmbeddedInfo()->IntrinsicInfo
{
    resetLifecycleHooks()
    var a = EmbeddedTracked{Tracked{1}}
    var b = EmbeddedTrackedWithOps{Tracked{2}}
    var c = EmbeddedTrackedArray{[Tracked{3}, Tracked{4}]}
    Swag.postCopy(a)
    Swag.postMove(b)
    Swag.drop(c)
    return IntrinsicInfo{a.inner.value, b.inner.value, c.inner[1].value, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicEmbeddedOuterCopyDropInfo()->IntrinsicInfo
{
    resetLifecycleHooks()
    var a = EmbeddedTrackedWithOps{Tracked{7}}
    Swag.postCopy(a)
    Swag.drop(a)
    return IntrinsicInfo{a.inner.value, 0, 0, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicInitInfo()->InitInfo
{
    var x = 666
    Swag.init(x)

    var y = 666_f32
    Swag.init(y)(3.14)

    var arr = [1, 2]
    Swag.init(ref arr[0], 2)
    let arrDefaultTrace = arr[0] * 10 + arr[1]

    Swag.init(ref arr[0], 2)(555)
    let arrExplicitTrace = arr[0] * 1000 + arr[1]

    var rgb = InitRgb{10, 20, 30}
    Swag.init(rgb)
    let rgbDefaultTrace = rgb.r * 100 + rgb.g * 10 + rgb.b

    Swag.init(rgb)(5, 6, 7)
    let rgbExplicitTrace = rgb.r * 100 + rgb.g * 10 + rgb.b

    var rgbArr: [4] InitRgb
    Swag.init(ref rgbArr[0], 4)(5, 6, 7)
    let rgbArrayCountTrace = rgbArr[3].r * 100 + rgbArr[3].g * 10 + rgbArr[3].b

    Swag.init(rgbArr)(50, 60, 70)
    let rgbArrayWholeTrace = rgbArr[3].r * 10000 + rgbArr[3].g * 100 + rgbArr[3].b

    return InitInfo{x, cast(s32, (y * 100)), arrDefaultTrace, arrExplicitTrace, rgbDefaultTrace, rgbExplicitTrace, rgbArrayCountTrace, rgbArrayWholeTrace}
}

func intrinsicDropThenInitArrayInfo()->s32
{
    var rgb: [4] InitRgb
    Swag.drop(ref rgb[0], 4)
    Swag.init(ref rgb[0], 4)(5, 6, 7)
    return rgb[3].r * 100 + rgb[3].g * 10 + rgb[3].b
}

func intrinsicAutoDropPairInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    var first: s32 = 0
    scope
    {
        var value = AutoDropPair{DropOnlyTracked{1}, DropOnlyTracked{2}}
        first = value.first.value
    }

    return IntrinsicInfo{first, 0, 0, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicAutoDropNestedInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    var first: s32 = 0
    var last:  s32 = 0
    scope
    {
        var value = AutoDropNested{DropOnlyTracked{1}, [AutoDropPair{DropOnlyTracked{2}, DropOnlyTracked{3}}, AutoDropPair{DropOnlyTracked{4}, DropOnlyTracked{5}}], DropOnlyTracked{6}}
        first = value.head.value
        last  = value.tail.value
    }

    return IntrinsicInfo{first, last, 0, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicAutoDropStructArrayInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    var first: s32 = 0
    var last:  s32 = 0
    scope
    {
        var values: [2] AutoDropPair = [AutoDropPair{DropOnlyTracked{7}, DropOnlyTracked{8}}, AutoDropPair{DropOnlyTracked{9}, DropOnlyTracked{10}}]
        first = values[0].first.value
        last  = values[1].second.value
    }

    return IntrinsicInfo{first, last, 0, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicAutoDropReturnInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    with var result: #returntype
    {
        .first     = 0
        .second    = 0
        .third     = 0
        .drops     = 0
        .dropTrace = 0
        .postCopy  = 0
        .postMove  = 0
    }

    scope
    {
        var pair = AutoDropPair{DropOnlyTracked{1}, DropOnlyTracked{2}}
        result.first = pair.first.value

        scope
        {
            var nested = AutoDropNested{DropOnlyTracked{3}, [AutoDropPair{DropOnlyTracked{4}, DropOnlyTracked{5}}, AutoDropPair{DropOnlyTracked{6}, DropOnlyTracked{7}}], DropOnlyTracked{8}}
            result.second = nested.tail.value
            result.third  = nested.pairs[1].second.value
            return result
        }
    }
}

func intrinsicAutoDropErrorImpl() fail
{
    scope
    {
        var pair = AutoDropPair{DropOnlyTracked{1}, DropOnlyTracked{2}}

        scope
        {
            var nested = AutoDropNested{DropOnlyTracked{3}, [AutoDropPair{DropOnlyTracked{4}, DropOnlyTracked{5}}, AutoDropPair{DropOnlyTracked{6}, DropOnlyTracked{7}}], DropOnlyTracked{8}}
            if pair.first.value == 1 and nested.tail.value == 8
            {
                fail IntrinsicLifecycleErr{code: 77}
            }
        }
    }
}

func intrinsicAutoDropErrorInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    with var result: #returntype
    {
        .first     = 0
        .second    = 0
        .third     = 0
        .drops     = 0
        .dropTrace = 0
        .postCopy  = 0
        .postMove  = 0
    }

    catch intrinsicAutoDropErrorImpl() as e
    {
        let err = assume cast(IntrinsicLifecycleErr, e)
        result.first  = err.code
        result.second = 1
    }

    result.drops     = DropCount
    result.dropTrace = DropTrace
    return result
}

func intrinsicAutoDropDeferInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    with var result: #returntype
    {
        .first     = 0
        .second    = 0
        .third     = 0
        .drops     = 0
        .dropTrace = 0
        .postCopy  = 0
        .postMove  = 0
    }

    scope
    {
        defer result.first = cast(s32, DropCount)
        var pair = AutoDropPair{DropOnlyTracked{1}, DropOnlyTracked{2}}

        scope
        {
            defer result.second = cast(s32, DropCount)
            var nested = AutoDropNested{DropOnlyTracked{3}, [AutoDropPair{DropOnlyTracked{4}, DropOnlyTracked{5}}, AutoDropPair{DropOnlyTracked{6}, DropOnlyTracked{7}}], DropOnlyTracked{8}}
            result.third = nested.tail.value
        }
    }

    result.drops     = DropCount
    result.dropTrace = DropTrace
    return result
}

func intrinsicAutoDropContinueInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    var first:  s32 = 0
    var second: s32 = 0
    var third:  s32 = 0
    scope
    {
        var outer = DropOnlyTracked{9}
        for i in 2
        {
            var pair = AutoDropPair{DropOnlyTracked{cast(s32, (i * 2 + 1))}, DropOnlyTracked{cast(s32, (i * 2 + 2))}}
            first += pair.first.value
            if i == 0
            {
                continue
            }

            var branch = AutoDropBranch{DropOnlyTracked{5}, AutoDropPair{DropOnlyTracked{6}, DropOnlyTracked{7}}}
            second = branch.head.value
            third  = outer.value
        }
    }

    return IntrinsicInfo{first, second, third, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicAutoDropBreakScopeInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    var first:  s32 = 0
    var second: s32 = 0
    var third:  s32 = 0
    scope
    {
        var outer = AutoDropPair{DropOnlyTracked{1}, DropOnlyTracked{2}}
        scope(Exit)
        {
            var scopeValue = AutoDropBranch{DropOnlyTracked{3}, AutoDropPair{DropOnlyTracked{4}, DropOnlyTracked{5}}}
            first = outer.first.value + scopeValue.head.value

            for i in 3
            {
                var current = AutoDropPair{DropOnlyTracked{6}, DropOnlyTracked{7}}
                second = current.second.value + cast(s32, i)
                break to Exit
            }
        }

        third = outer.second.value
    }

    return IntrinsicInfo{first, second, third, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicAutoDropSwitchReturnInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    with var result: #returntype
    {
        .first     = 0
        .second    = 0
        .third     = 0
        .drops     = 0
        .dropTrace = 0
        .postCopy  = 0
        .postMove  = 0
    }

    scope
    {
        var outer = AutoDropPair{DropOnlyTracked{1}, DropOnlyTracked{2}}
        switch 2
        {
        case 1:
            result.first = -1

        case 2:
            var active = AutoDropBranch{DropOnlyTracked{6}, AutoDropPair{DropOnlyTracked{7}, DropOnlyTracked{8}}}
            result.first  = outer.second.value
            result.second = active.head.value
            result.third  = active.pair.first.value
            return result

        default:
            result.third = -2
        }
    }

    return result
}

func intrinsicAutoDropCatchResumeImpl(code: s32) fail
{
    var branch = AutoCompactBranch{CompactDropTracked{3}, AutoCompactPair{CompactDropTracked{4}, CompactDropTracked{5}}}
    if branch.head.value == 3
    {
        fail IntrinsicLifecycleErr{code: code}
    }
}

func intrinsicAutoDropCatchResumeInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    var first:  s32 = 0
    var second: s32 = 0
    var third:  s32 = 0
    scope
    {
        var outer = AutoCompactPair{CompactDropTracked{8}, CompactDropTracked{9}}
        catch intrinsicAutoDropCatchResumeImpl(55) as e
        {
            let err = assume cast(IntrinsicLifecycleErr, e)
            first  = err.code
            second = outer.second.value
            third  = 1
        }
    }

    return IntrinsicInfo{first, second, third, DropCount, DropCompactTrace, PostCopyCount, PostMoveCount}
}

func intrinsicAutoDropCatchLoopStep(base: s32)->s32 fail
{
    var branch = AutoCompactBranch{CompactDropTracked{base}, AutoCompactPair{CompactDropTracked{base + 1}, CompactDropTracked{base + 2}}}
    if base == 1
    {
        fail IntrinsicLifecycleErr{code: 66}
    }
    return branch.pair.first.value
}

func intrinsicAutoDropCatchLoopInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    var first:  s32 = 0
    var second: s32 = 0
    var third:  s32 = 0
    scope
    {
        var outer = CompactDropTracked{9}
        for i in 2
        {
            let base       = cast(s32, (i * 3 + 1))
            let value: s32 = catch intrinsicAutoDropCatchLoopStep(base) orelse 0
            if value == 0
            {
                second += 1
                continue
            }

            first += value
            var pair = AutoCompactPair{CompactDropTracked{7}, CompactDropTracked{8}}
            third = pair.second.value + outer.value
        }
    }

    return IntrinsicInfo{first, second, third, DropCount, DropCompactTrace, PostCopyCount, PostMoveCount}
}

func intrinsicAutoDropSwitchFallthroughInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    with var result: #returntype
    {
        .first     = 0
        .second    = 0
        .third     = 0
        .drops     = 0
        .dropTrace = 0
        .postCopy  = 0
        .postMove  = 0
    }

    scope
    {
        var outer = AutoCompactPair{CompactDropTracked{6}, CompactDropTracked{7}}
        switch 1
        {
        case 1:
            scope
            {
                var firstCase = AutoCompactPair{CompactDropTracked{1}, CompactDropTracked{2}}
                result.first = firstCase.first.value
            }
            fallthrough

        case 2:
            scope
            {
                var active = AutoCompactBranch{CompactDropTracked{3}, AutoCompactPair{CompactDropTracked{4}, CompactDropTracked{5}}}
                result.second = active.head.value
                result.third  = outer.second.value
                return result
            }

        default:
            result.third = -1
        }
    }

    return result
}

func intrinsicAutoDropIfVarReturnInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    with var result: #returntype
    {
        .first     = 0
        .second    = 0
        .third     = 0
        .drops     = 0
        .dropTrace = 0
        .postCopy  = 0
        .postMove  = 0
    }

    scope
    {
        var outer = CompactDropTracked{1}
        if var flag = 1 where flag == 1
        {
            var branch = AutoCompactBranch{CompactDropTracked{2}, AutoCompactPair{CompactDropTracked{3}, CompactDropTracked{4}}}
            var inner  = AutoCompactPair{CompactDropTracked{5}, CompactDropTracked{6}}
            result.first  = flag + outer.value
            result.second = branch.pair.first.value
            result.third  = inner.second.value
            return result
        }
    }

    result.third = -1
    return result
}

func intrinsicAutoDropIfVarElseInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    var first:  s32 = 0
    var second: s32 = 0
    var third:  s32 = 0
    scope
    {
        var outer = CompactDropTracked{9}
        if var flag = 1 where false
        {
            first = -1
        }
        else
        {
            var active = AutoCompactBranch{CompactDropTracked{1}, AutoCompactPair{CompactDropTracked{2}, CompactDropTracked{3}}}
            first  = flag + 5
            second = active.head.value
            third  = outer.value
        }
    }

    return IntrinsicInfo{first, second, third, DropCount, DropCompactTrace, PostCopyCount, PostMoveCount}
}

func intrinsicAutoDropWithVarReturnInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    with var result: #returntype
    {
        .first     = 0
        .second    = 0
        .third     = 0
        .drops     = 0
        .dropTrace = 0
        .postCopy  = 0
        .postMove  = 0
    }

    with var pair = AutoCompactPair{CompactDropTracked{7}, CompactDropTracked{8}}
    {
        var active = AutoCompactBranch{CompactDropTracked{4}, AutoCompactPair{CompactDropTracked{5}, CompactDropTracked{6}}}
        result.first  = pair.first.value
        result.second = active.head.value
        result.third  = pair.second.value
        return result
    }

    result.third = -1
    return result
}

func intrinsicAutoDropShadowInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    var first:  s32 = 0
    var second: s32 = 0
    var third:  s32 = 0
    scope
    {
        var value = CompactDropTracked{9}
        first = value.value

        scope
        {
            var value = AutoCompactBranch{CompactDropTracked{1}, AutoCompactPair{CompactDropTracked{2}, CompactDropTracked{3}}}
            second = value.pair.first.value
        }

        var pair = AutoCompactPair{CompactDropTracked{4}, CompactDropTracked{5}}
        third = pair.second.value
    }

    return IntrinsicInfo{first, second, third, DropCount, DropCompactTrace, PostCopyCount, PostMoveCount}
}

func intrinsicInitRuntimeCountScalarInfo()->s32
{
    var values: [4] s32 = [9, 8, 7, 6]
    var start:  u64     = 1
    var count:  u64     = 2
    Swag.init(cast([*] s32, ref values[0]) + start, count)
    return values[0] * 1000 + values[1] * 100 + values[2] * 10 + values[3]
}

func intrinsicInitRuntimeCountStructInfo()->s32
{
    var values: [4] InitRgb = [InitRgb{9, 9, 9}, InitRgb{8, 8, 8}, InitRgb{7, 7, 7}, InitRgb{6, 6, 6}]
    var start:  u64         = 1
    var count:  u64         = 2
    Swag.init(cast([*] InitRgb, ref values[0]) + start, count)
    return values[0].r * 1000 + values[1].r * 100 + values[2].r * 10 + values[3].r
}

func intrinsicInitRuntimeCountClosureInfo()->s32
{
    var values: [3] maybe (func||()->s32)
    values[0] = func()->s32 { return 4 }
    values[1] = func()->s32 { return 5 }
    values[2] = func()->s32 { return 6 }
    var start: u64 = 1
    var count: u64 = 2
    Swag.init(cast([*] maybe (func||()->s32), ref values[0]) + start, count)
    let first = unwrap values[0]
    return first() * 100 + cast(s32, (values[1] == null)) * 10 + cast(s32, (values[2] == null))
}

func intrinsicFieldPointerResizeRuntimeInitInfo()->s32
{
    var storage: [4] ResizeTracked = [ResizeTracked{9}, ResizeTracked{8}, ResizeTracked{7}, ResizeTracked{6}]
    var values = ResizeBuffer{cast([*] ResizeTracked, ref storage[0]), 1}
    values.resize(3)
    return storage[0].value * 1000 + storage[1].value * 100 + storage[2].value * 10 + storage[3].value
}

func intrinsicFieldPointerResizeRuntimeDropIgnoredInfo()->s32
{
    var storage: [4] ResizeTracked = [ResizeTracked{9}, ResizeTracked{8}, ResizeTracked{7}, ResizeTracked{6}]
    var values = ResizeBuffer{cast([*] ResizeTracked, ref storage[0]), 3}
    values.resize(1)
    return storage[0].value * 1000 + storage[1].value * 100 + storage[2].value * 10 + cast(s32, values.count)
}

func intrinsicRemoveAtDropOnlyInfo()->IntrinsicInfo
{
    resetLifecycleHooks()
    var storage: [3] DropOnlyTracked = [DropOnlyTracked{1}, DropOnlyTracked{2}, DropOnlyTracked{3}]
    var values = RemoveBuffer{cast([*] DropOnlyTracked, ref storage[0]), 3}
    values.removeAt(1)
    return IntrinsicInfo{storage[0].value, storage[1].value, cast(s32, values.count), DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicHeapRemoveAtDropOnlyInfo()->IntrinsicInfo
{
    resetLifecycleHooks()
    let itf = unwrap Swag.getContext().allocator
    var req: AllocatorRequest
    req.size = 3 * #sizeof(DropOnlyTracked)
    itf.alloc(ref req)

    let ptr = cast([*] DropOnlyTracked, unwrap req.address)
    Swag.init(ptr, 3)
    for i in 3
    {
        ptr[i].value = cast(s32, (i + 1))
    }

    Swag.drop(ptr + 1)
    ptr[1] = #relocate ptr[2]
    let first  = ptr[0].value
    let second = ptr[1].value
    Swag.drop(ptr, 2)
    itf.free(ref req)
    return IntrinsicInfo{first, second, 2, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicOwnedBufferFreeInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    let itf = unwrap Swag.getContext().allocator
    var req: AllocatorRequest
    req.size = 3 * #sizeof(DropOnlyTracked)
    itf.alloc(ref req)

    var values = OwnedDropBuffer{itf, cast(maybe [*] DropOnlyTracked, req.address), 3, 3}
    let buffer = unwrap values.buffer
    for i in 3
    {
        buffer[i].value = cast(s32, (i + 1))
    }

    values.free()
    return IntrinsicInfo{0, 0, 0, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicMemoryAllocatorGenericBufferFreeInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    scope
    {
        var values: MemoryAllocatorGenericBuffer!{DropOnlyTracked}
        let ptr = values.emplaceAddress(3)
        for i in 3
        {
            ptr[i].value = cast(s32, (i + 1))
        }
        values.clear()
        values.free()
    }

    return IntrinsicInfo{0, 0, 0, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicMemoryAllocatorGenericBufferRemoveRangeInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    var first:  s32
    var second: s32
    var third:  s32

    scope
    {
        var values: MemoryAllocatorGenericBuffer!{DropOnlyTracked}
        let ptr = values.emplaceAddress(5)
        for i in 5
        {
            ptr[i].value = cast(s32, (i + 1))
        }

        values.remove(1, 3)
        let buffer = unwrap values.buffer
        first  = buffer[0].value
        second = buffer[1].value
        third  = cast(s32, values.count)
        values.clear()
        values.free()
    }

    return IntrinsicInfo{first, second, third, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicReallocOwnedBufferAutoDropInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    scope
    {
        let itf    = unwrap Swag.getContext().allocator
        var values = ReallocDropBuffer{itf, null, 0, 0}
        let ptr    = values.emplaceAddress(3)
        for i in 3
        {
            ptr[i].value = cast(s32, (i + 1))
        }
    }

    return IntrinsicInfo{0, 0, 0, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicGenericOwnedBufferAutoDropInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    scope
    {
        let itf    = unwrap Swag.getContext().allocator
        var values = GenericOwnedBuffer!{DropOnlyTracked}{itf, null, 0, 0}
        let ptr    = values.emplaceAddress(3)
        for i in 3
        {
            ptr[i].value = cast(s32, (i + 1))
        }
    }

    return IntrinsicInfo{0, 0, 0, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicGenericOwnedBufferContextAllocatorAutoDropInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    scope
    {
        var values = GenericOwnedBuffer!{DropOnlyTracked}{Swag.getContext().allocator, null, 0, 0}
        let ptr    = values.emplaceAddress(3)
        for i in 3
        {
            ptr[i].value = cast(s32, (i + 1))
        }
    }

    return IntrinsicInfo{0, 0, 0, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicLazyAllocatorGenericBufferAutoDropInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    scope
    {
        var values: LazyAllocatorGenericBuffer!{DropOnlyTracked}
        let ptr = values.emplaceAddress(3)
        for i in 3
        {
            ptr[i].value = cast(s32, (i + 1))
        }
    }

    return IntrinsicInfo{0, 0, 0, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicHelperAllocatorGenericBufferAutoDropInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    scope
    {
        var values: HelperAllocatorGenericBuffer!{DropOnlyTracked}
        let ptr = values.emplaceAddress(3)
        for i in 3
        {
            ptr[i].value = cast(s32, (i + 1))
        }
    }

    return IntrinsicInfo{0, 0, 0, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicPostCopyAllocatorGenericBufferAutoDropInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    scope
    {
        var values: PostCopyAllocatorGenericBuffer!{DropOnlyTracked}
        let ptr = values.emplaceAddress(3)
        for i in 3
        {
            ptr[i].value = cast(s32, (i + 1))
        }
    }

    return IntrinsicInfo{0, 0, 0, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicPostCopyAllocatorGenericBufferExplicitOpDropInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    scope
    {
        var values: PostCopyAllocatorGenericBuffer!{DropOnlyTracked}
        let ptr = values.emplaceAddress(3)
        for i in 3
        {
            ptr[i].value = cast(s32, (i + 1))
        }
        values.opDrop()
    }

    return IntrinsicInfo{0, 0, 0, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicReallocOwnedBufferFreeInfo()->IntrinsicInfo
{
    resetLifecycleHooks()

    let itf    = unwrap Swag.getContext().allocator
    var values = ReallocDropBuffer{itf, null, 0, 0}
    let ptr    = values.emplaceAddress(3)
    for i in 3
    {
        ptr[i].value = cast(s32, (i + 1))
    }

    values.free()
    return IntrinsicInfo{0, 0, 0, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

func intrinsicInitStrictEnumInfo()->bool
{
    var value: IntrinsicStrictEnumAlias
    Swag.init(value)(cast(IntrinsicStrictEnumAlias, IntrinsicStrictEnum.B))

    var values: [3] IntrinsicStrictEnumAlias
    Swag.init(ref values[0], 3)(cast(IntrinsicStrictEnumAlias, IntrinsicStrictEnum.A))

    return value == cast(IntrinsicStrictEnumAlias, IntrinsicStrictEnum.B) and
           values[0] == cast(IntrinsicStrictEnumAlias, IntrinsicStrictEnum.A) and
           values[2] == cast(IntrinsicStrictEnumAlias, IntrinsicStrictEnum.A)
}

func intrinsicInitStrictIntInfo()->bool
{
    var value: IntrinsicStrictIntAlias
    Swag.init(value)(cast(IntrinsicStrictIntAlias, 42))

    var values: [3] IntrinsicStrictIntAlias
    Swag.init(ref values[0], 3)(cast(IntrinsicStrictIntAlias, 7))

    return value == cast(IntrinsicStrictIntAlias, 42) and
           values[0] == cast(IntrinsicStrictIntAlias, 7) and
           values[2] == cast(IntrinsicStrictIntAlias, 7)
}

func intrinsicInitStrictFloatInfo()->bool
{
    var value: IntrinsicStrictFloatAlias
    Swag.init(value)(cast(IntrinsicStrictFloatAlias, 1.5))

    var values: [3] IntrinsicStrictFloatAlias
    Swag.init(ref values[0], 3)(cast(IntrinsicStrictFloatAlias, 2.5))

    return value == cast(IntrinsicStrictFloatAlias, 1.5) and
           values[0] == cast(IntrinsicStrictFloatAlias, 2.5) and
           values[2] == cast(IntrinsicStrictFloatAlias, 2.5)
}

func intrinsicInitStrictPointerInfo()->bool
{
    var first:  s32 = 42
    var second: s32 = 7

    var value: IntrinsicStrictS32Ptr
    Swag.init(ref value)(cast(IntrinsicStrictS32Ptr, ref first))

    var values: [2] IntrinsicStrictS32Ptr
    Swag.init(values)(cast(IntrinsicStrictS32Ptr, ref second))

    return deref value == 42 and deref values[0] == 7 and deref values[1] == 7
}

func intrinsicInitStrictStringInfo()->bool
{
    var value: IntrinsicStrictStringAlias
    Swag.init(ref value)(cast(IntrinsicStrictStringAlias, "hello"))

    var values: [2] IntrinsicStrictStringAlias
    Swag.init(values)(cast(IntrinsicStrictStringAlias, "world"))

    return cast(string, value) == "hello" and
           cast(string, values[0]) == "world" and
           cast(string, values[1]) == "world"
}

func makeIntrinsicRunStrictIntArray()->[2] IntrinsicStrictIntAlias
{
    return [cast(IntrinsicStrictIntAlias, 11), cast(IntrinsicStrictIntAlias, 13)]
}

func makeIntrinsicRunStrictFloatArray()->[2] IntrinsicStrictFloatAlias
{
    return [cast(IntrinsicStrictFloatAlias, 1.25), cast(IntrinsicStrictFloatAlias, 2.5)]
}

const IntrinsicRunStrictInts:   [2] IntrinsicStrictIntAlias   = #run makeIntrinsicRunStrictIntArray()
const IntrinsicRunStrictFloats: [2] IntrinsicStrictFloatAlias = #run makeIntrinsicRunStrictFloatArray()

func intrinsicReceiverLifecycleInfo()->IntrinsicInfo
{
    resetLifecycleHooks()
    var value = ReceiverLifecycleTracked{7}
    value.touchPostCopy()
    value.touchPostMove()
    value.touchDrop()
    value.reset()
    return IntrinsicInfo{value.value, 0, 0, DropCount, DropTrace, PostCopyCount, PostMoveCount}
}

#test
{
    let v = intrinsicSingleInfo()
    Swag.require(v.first == 11)
    Swag.require(v.second == 22)
    Swag.require(v.drops == 1)
    Swag.require(v.dropTrace == 11)
    Swag.require(v.postCopy == 1)
    Swag.require(v.postMove == 1)
}

#test
{
    let v = intrinsicArrayWholeInfo()
    Swag.require(v.first == 13)
    Swag.require(v.second == 14)
    Swag.require(v.drops == 2)
    Swag.require(v.dropTrace == 1314)
    Swag.require(v.postCopy == 2)
    Swag.require(v.postMove == 0)
}

#test
{
    let v = intrinsicArrayCountInfo()
    Swag.require(v.first == 21)
    Swag.require(v.second == 22)
    Swag.require(v.third == 3)
    Swag.require(v.drops == 2)
    Swag.require(v.dropTrace == 2122)
    Swag.require(v.postCopy == 0)
    Swag.require(v.postMove == 2)
}

#test
{
    let v = intrinsicStrictAliasPointerCountInfo()
    Swag.require(v.first == 25)
    Swag.require(v.second == 26)
    Swag.require(v.drops == 2)
    Swag.require(v.dropTrace == 2526)
    Swag.require(v.postCopy == 0)
    Swag.require(v.postMove == 2)
}

#test
{
    let v = intrinsicEmbeddedInfo()
    Swag.require(v.first == 11)
    Swag.require(v.second == 222)
    Swag.require(v.third == 4)
    Swag.require(v.drops == 2)
    Swag.require(v.dropTrace == 304)
    Swag.require(v.postCopy == 1)
    Swag.require(v.postMove == 2)
}

#test
{
    let v = intrinsicEmbeddedOuterCopyDropInfo()
    Swag.require(v.first == 117)
    Swag.require(v.drops == 2)
    Swag.require(v.dropTrace == 9117)
    Swag.require(v.postCopy == 2)
    Swag.require(v.postMove == 0)
}

#test
{
    let v = intrinsicInitInfo()
    Swag.require(v.scalarDefault == 0)
    Swag.require(v.scalarExplicitScaled == 314)
    Swag.require(v.arrayDefaultTrace == 0)
    Swag.require(v.arrayExplicitTrace == 555555)
    Swag.require(v.structDefaultTrace == 123)
    Swag.require(v.structExplicitTrace == 567)
    Swag.require(v.structArrayCountTrace == 567)
    Swag.require(v.structArrayWholeTrace == 506070)
}

#test
{
    let v = intrinsicDropThenInitArrayInfo()
    Swag.require(v == 567)
}

#test
{
    let v = intrinsicAutoDropPairInfo()
    Swag.require(v.first == 1)
    Swag.require(v.drops == 2)
    Swag.require(v.dropTrace == 201)
}

#test
{
    let v = intrinsicAutoDropNestedInfo()
    Swag.require(v.first == 1)
    Swag.require(v.second == 6)
    Swag.require(v.drops == 6)
    Swag.require(v.dropTrace == 60302050401)
}

#test
{
    let v = intrinsicAutoDropStructArrayInfo()
    Swag.require(v.first == 7)
    Swag.require(v.second == 10)
    Swag.require(v.drops == 4)
    Swag.require(v.dropTrace == 8071009)
}

#test
{
    let v = intrinsicAutoDropReturnInfo()
    Swag.require(v.first == 1)
    Swag.require(v.second == 8)
    Swag.require(v.third == 7)
    Swag.require(DropCount == 8)
    Swag.require(DropTrace == 805040706030201)
}

#test
{
    let v = intrinsicAutoDropErrorInfo()
    Swag.require(v.first == 77)
    Swag.require(v.second == 1)
    Swag.require(v.drops == 8)
    Swag.require(v.dropTrace == 805040706030201)
}

#test
{
    let v = intrinsicAutoDropDeferInfo()
    Swag.require(v.first == 8)
    Swag.require(v.second == 6)
    Swag.require(v.third == 8)
    Swag.require(v.drops == 8)
    Swag.require(v.dropTrace == 805040706030201)
}

#test
{
    let v = intrinsicAutoDropContinueInfo()
    Swag.require(v.first == 4)
    Swag.require(v.second == 5)
    Swag.require(v.third == 9)
    Swag.require(v.drops == 8)
    Swag.require(v.dropTrace == 201070605040309)
}

#test
{
    let v = intrinsicAutoDropBreakScopeInfo()
    Swag.require(v.first == 4)
    Swag.require(v.second == 7)
    Swag.require(v.third == 2)
    Swag.require(v.drops == 7)
    Swag.require(v.dropTrace == 7060504030201)
}

#test
{
    let v = intrinsicAutoDropSwitchReturnInfo()
    Swag.require(v.first == 2)
    Swag.require(v.second == 6)
    Swag.require(v.third == 7)
    Swag.require(DropCount == 5)
    Swag.require(DropTrace == 807060201)
}

#test
{
    let v = intrinsicAutoDropCatchResumeInfo()
    Swag.require(v.first == 55)
    Swag.require(v.second == 9)
    Swag.require(v.third == 1)
    Swag.require(v.drops == 5)
    Swag.require(v.dropTrace == 54398)
}

#test
{
    let v = intrinsicAutoDropCatchLoopInfo()
    Swag.require(v.first == 5)
    Swag.require(v.second == 1)
    Swag.require(v.third == 17)
    Swag.require(v.drops == 9)
    Swag.require(v.dropTrace == 321654879)
}

#test
{
    let v = intrinsicAutoDropSwitchFallthroughInfo()
    Swag.require(v.first == 1)
    Swag.require(v.second == 3)
    Swag.require(v.third == 7)
    Swag.require(DropCount == 7)
    Swag.require(DropCompactTrace == 2154376)
}

#test
{
    let v = intrinsicAutoDropIfVarReturnInfo()
    Swag.require(v.first == 2)
    Swag.require(v.second == 3)
    Swag.require(v.third == 6)
    Swag.require(DropCount == 6)
    Swag.require(DropCompactTrace == 654321)
}

#test
{
    let v = intrinsicAutoDropIfVarElseInfo()
    Swag.require(v.first == 6)
    Swag.require(v.second == 1)
    Swag.require(v.third == 9)
    Swag.require(v.drops == 4)
    Swag.require(v.dropTrace == 3219)
}

#test
{
    let v = intrinsicAutoDropWithVarReturnInfo()
    Swag.require(v.first == 7)
    Swag.require(v.second == 4)
    Swag.require(v.third == 8)
    Swag.require(DropCount == 5)
    Swag.require(DropCompactTrace == 65487)
}

#test
{
    let v = intrinsicAutoDropShadowInfo()
    Swag.require(v.first == 9)
    Swag.require(v.second == 2)
    Swag.require(v.third == 5)
    Swag.require(v.drops == 6)
    Swag.require(v.dropTrace == 321549)
}

#test
{
    let scalarTrace = intrinsicInitRuntimeCountScalarInfo()
    Swag.require(scalarTrace == 9006)

    let structTrace = intrinsicInitRuntimeCountStructInfo()
    Swag.require(structTrace == 9116)

    let closureTrace = intrinsicInitRuntimeCountClosureInfo()
    Swag.require(closureTrace == 411)
}

#test
{
    let trace = intrinsicFieldPointerResizeRuntimeInitInfo()
    Swag.require(trace == 9006)
}

#test
{
    let trace = intrinsicFieldPointerResizeRuntimeDropIgnoredInfo()
    Swag.require(trace == 9871)
}

#test
{
    let v = intrinsicRemoveAtDropOnlyInfo()
    Swag.require(v.first == 1)
    Swag.require(v.second == 3)
    Swag.require(v.third == 2)
    Swag.require(v.drops == 1)
    Swag.require(v.dropTrace == 2)
}

#test
{
    let v = intrinsicHeapRemoveAtDropOnlyInfo()
    Swag.require(v.first == 1)
    Swag.require(v.second == 3)
    Swag.require(v.third == 2)
    Swag.require(v.drops == 3)
    Swag.require(v.dropTrace == 20103)
}

#test
{
    let v = intrinsicOwnedBufferFreeInfo()
    Swag.require(v.drops == 3)
    Swag.require(v.dropTrace == 10203)
}

#test
{
    let v = intrinsicMemoryAllocatorGenericBufferFreeInfo()
    Swag.require(v.drops == 3)
    Swag.require(v.dropTrace == 10203)
}

#test
{
    let v = intrinsicMemoryAllocatorGenericBufferRemoveRangeInfo()
    Swag.require(v.first == 1)
    Swag.require(v.second == 5)
    Swag.require(v.third == 2)
    Swag.require(v.drops == 5)
}

#test
{
    let v = intrinsicReallocOwnedBufferFreeInfo()
    Swag.require(v.drops == 3)
    Swag.require(v.dropTrace == 10203)
}

#test
{
    let v = intrinsicReallocOwnedBufferAutoDropInfo()
    Swag.require(v.drops == 3)
    Swag.require(v.dropTrace == 10203)
}

#test
{
    let v = intrinsicGenericOwnedBufferAutoDropInfo()
    Swag.require(v.drops == 3)
    Swag.require(v.dropTrace == 10203)
}

#test
{
    let v = intrinsicGenericOwnedBufferContextAllocatorAutoDropInfo()
    Swag.require(v.drops == 3)
    Swag.require(v.dropTrace == 10203)
}

#test
{
    let v = intrinsicLazyAllocatorGenericBufferAutoDropInfo()
    Swag.require(v.drops == 3)
    Swag.require(v.dropTrace == 10203)
}

#test
{
    let v = intrinsicHelperAllocatorGenericBufferAutoDropInfo()
    Swag.require(v.drops == 3)
    Swag.require(v.dropTrace == 10203)
}

#test
{
    let v = intrinsicPostCopyAllocatorGenericBufferAutoDropInfo()
    Swag.require(v.drops == 3)
    Swag.require(v.dropTrace == 10203)
}

#test
{
    let v = intrinsicPostCopyAllocatorGenericBufferExplicitOpDropInfo()
    Swag.require(v.drops == 3)
    Swag.require(v.dropTrace == 10203)
}

#test
{
    Swag.require(intrinsicInitStrictEnumInfo())
    Swag.require(intrinsicInitStrictIntInfo())
    Swag.require(intrinsicInitStrictFloatInfo())
    Swag.require(intrinsicInitStrictPointerInfo())
    Swag.require(intrinsicInitStrictStringInfo())
    Swag.require(IntrinsicRunStrictInts[0] == cast(IntrinsicStrictIntAlias, 11))
    Swag.require(IntrinsicRunStrictInts[1] == cast(IntrinsicStrictIntAlias, 13))
    Swag.require(IntrinsicRunStrictFloats[0] == cast(IntrinsicStrictFloatAlias, 1.25))
    Swag.require(IntrinsicRunStrictFloats[1] == cast(IntrinsicStrictFloatAlias, 2.5))
}

#test
{
    let v = intrinsicReceiverLifecycleInfo()
    Swag.require(v.first == 3)
    Swag.require(v.drops == 1)
    Swag.require(v.dropTrace == 37)
    Swag.require(v.postCopy == 1)
    Swag.require(v.postMove == 1)
}
