#global internal
using Swag

namespace GenericReallocDefaultArgsCodegen
{
    var gLastCaller: SourceCodeLocation
    var gLastHintWasNull  = false
    var gLastAlignment    = 1_u32
    var gReallocCallCount = 0_u64

    func resetTracker()
    {
        var zero: SourceCodeLocation
        gLastCaller       = zero
        gLastHintWasNull  = false
        gLastAlignment    = 1
        gReallocCallCount = 0
    }

    func trackerMatches(expectedCalls: u64)->bool
    {
        return gReallocCallCount == expectedCalls and
               gLastHintWasNull and
               gLastAlignment == 0 and
               gLastCaller.fileName != null and
               gLastCaller.funcName != null
    }

    func expectedCapacity(firstGrowth, count: u64)->u64
    {
        if count == 0
        {
            return 0
        }
        if count <= firstGrowth
        {
            return firstGrowth
        }
        if count <= firstGrowth * 2
        {
            return firstGrowth * 2
        }
        if count <= firstGrowth * 4
        {
            return firstGrowth * 4
        }
        return firstGrowth * 8
    }

    func expectedStableCode(count, capacity: u64)->u64
    {
        return capacity * 10 + count + count * (count + 1) / 2
    }

    namespace LocalMemory
    {
        func free(buffer: maybe [*] void, size: u64, allocator: maybe IAllocator = null, hint: maybe string = null, loc = #callerlocation)
        {
            if not buffer
            {
                return
            }

            var req: AllocatorRequest
            req.callerLoc = loc
            req.hint      = hint
            req.size      = size
            req.address   = buffer

            let talloc = unwrap (allocator orelse Swag.getContext().allocator)
            talloc.free(ref req)
        }

        func realloc(buffer: maybe [*] void, newSize: u64, oldSize: u64, allocator: maybe IAllocator = null, alignment: u16 = 0, hint: maybe string = null, loc = #callerlocation)->maybe [*] void
        {
            gLastCaller       = loc
            gLastHintWasNull  = hint == null
            gLastAlignment    = alignment
            gReallocCallCount += 1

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
    }

    struct Pair
    {
        left:  s32
        right: s32
    }

    struct Buffer!{T}
    {
        allocator: maybe IAllocator
        buffer:    maybe [*] T
        count:     u64
        capacity:  u64
    }

    impl Buffer
    {
        mtd realloc(newCapacity: u64)
        {
            if .allocator == null
            {
                .allocator = Swag.getContext().allocator
            }

            if newCapacity == 0
            {
                LocalMemory.free(.buffer, .capacity * #sizeof(T), .allocator)
                .buffer   = null
                .capacity = 0
                return
            }

            .buffer   = cast(maybe [*] T, LocalMemory.realloc(.buffer, newCapacity * #sizeof(T), .capacity * #sizeof(T), .allocator))
            .capacity = newCapacity
        }

        mtd reserve(newCapacity: u64)
        {
            if newCapacity <= .capacity
            {
                return
            }
            .realloc(newCapacity)
        }

        mtd reserveNamed(newCapacity: u64)
        {
            if newCapacity <= .capacity
            {
                return
            }

            if .allocator == null
            {
                .allocator = Swag.getContext().allocator
            }

            .buffer   = cast(maybe [*] T, LocalMemory.realloc(buffer: .buffer, newSize: newCapacity * #sizeof(T), oldSize: .capacity * #sizeof(T), allocator: .allocator))
            .capacity = newCapacity
        }

        mtd append(value: T)
        {
            if .count == .capacity
            {
                .reserve(.capacity ? .capacity * 2 : 2)
            }
            let buf = unwrap .buffer
            buf[.count] = value
            .count      += 1
        }

        mtd appendNamed(value: T)
        {
            if .count == .capacity
            {
                .reserveNamed(.capacity ? .capacity * 2 : 3)
            }
            let buf = unwrap .buffer
            buf[.count] = value
            .count      += 1
        }

        #[Inline]
        mtd toSlice()->[..] T
        {
            return Swag.makeSlice(.buffer, .count)
        }

        #[Swag.NoInline]
        mtd stableCode()->u64
        {
            var total = .capacity * 10 + .count
            for _, index in .toSlice()
            {
                total += index + 1
            }
            return total
        }

        mtd free()
        {
            LocalMemory.free(.buffer, .capacity * #sizeof(T), .allocator)
            .buffer = null
            .count, .capacity = 0
        }
    }

    struct Nested!{T}
    {
        values: Buffer!{T}
    }

    impl Nested
    {
        #[Swag.NoInline]
        mtd runMixed(a, b, c: T)->bool
        {
            resetTracker()
            .values.append(a)
            .values.append(b)
            .values.appendNamed(c)

            return .values.count == 3 and
                   .values.capacity == 4 and
                   .values.stableCode() == expectedStableCode(3, 4) and
                   trackerMatches(2)
        }

        mtd free()
        {
            .values.free()
        }
    }

    func runPositional!{T, N: s32}(items: [N] T)->bool
    {
        resetTracker()

        var values: Buffer!{T}
        for item in items
        {
            values.append(item)
        }

        let count = cast(u64, N)
        let ok    = values.count == count and
                    (values.toSlice()).count == count and
                    values.capacity == expectedCapacity(2, count) and
                    values.stableCode() == expectedStableCode(count, expectedCapacity(2, count)) and
                    trackerMatches(count > 2 ? 2 : 1)

        values.free()
        return ok
    }

    func runNamed!{T, N: s32}(items: [N] T)->bool
    {
        resetTracker()

        var values: Buffer!{T}
        for item in items
        {
            values.appendNamed(item)
        }

        let count = cast(u64, N)
        let ok    = values.count == count and
                    (values.toSlice()).count == count and
                    values.capacity == expectedCapacity(3, count) and
                    values.stableCode() == expectedStableCode(count, expectedCapacity(3, count)) and
                    trackerMatches(count > 3 ? 2 : 1)

        values.free()
        return ok
    }

    func runNested!{T}(a, b, c: T)->bool
    {
        var nested: Nested!{T}
        let ok = nested.runMixed(a, b, c)
        nested.free()
        return ok
    }

    func runSuite()->bool
    {
        return runPositional!{s32, 4}([1, 2, 3, 4]) and
               runNamed!{s32, 4}([1, 2, 3, 4]) and
               runPositional!{bool, 2}([true, false]) and
               runNamed!{bool, 3}([true, false, true]) and
               runPositional!{Pair, 3}([{left: 1, right: 2}, {left: 3, right: 4}, {left: 5, right: 6}]) and
               runNamed!{Pair, 4}([{left: 1, right: 2}, {left: 3, right: 4}, {left: 5, right: 6}, {left: 7, right: 8}]) and
               runPositional!{#type [2]u8, 3}([[1_u8, 2_u8], [3_u8, 4_u8], [5_u8, 6_u8]]) and
               runNamed!{#type [2]u8, 4}([[1_u8, 2_u8], [3_u8, 4_u8], [5_u8, 6_u8], [7_u8, 8_u8]]) and
               runNested!{s32}(1, 2, 3) and
               runNested!{Pair}({left: 10, right: 11}, {left: 12, right: 13}, {left: 14, right: 15})
    }
}

const ReallocPositionalS32Ok   = #run GenericReallocDefaultArgsCodegen.runPositional!{s32, 4}([1, 2, 3, 4])
const ReallocNamedS32Ok        = #run GenericReallocDefaultArgsCodegen.runNamed!{s32, 4}([1, 2, 3, 4])
const ReallocPositionalBoolOk  = #run GenericReallocDefaultArgsCodegen.runPositional!{bool, 2}([true, false])
const ReallocNamedBoolOk       = #run GenericReallocDefaultArgsCodegen.runNamed!{bool, 3}([true, false, true])
const ReallocPositionalPairOk  = #run GenericReallocDefaultArgsCodegen.runPositional!{GenericReallocDefaultArgsCodegen.Pair, 3}([{left: 1, right: 2}, {left: 3, right: 4}, {left: 5, right: 6}])
const ReallocNamedPairOk       = #run GenericReallocDefaultArgsCodegen.runNamed!{GenericReallocDefaultArgsCodegen.Pair, 4}([{left: 1, right: 2}, {left: 3, right: 4}, {left: 5, right: 6}, {left: 7, right: 8}])
const ReallocPositionalArrayOk = #run GenericReallocDefaultArgsCodegen.runPositional!{#type [2]u8, 3}([[1_u8, 2_u8], [3_u8, 4_u8], [5_u8, 6_u8]])
const ReallocNamedArrayOk      = #run GenericReallocDefaultArgsCodegen.runNamed!{#type [2]u8, 4}([[1_u8, 2_u8], [3_u8, 4_u8], [5_u8, 6_u8], [7_u8, 8_u8]])
const ReallocNestedS32Ok       = #run GenericReallocDefaultArgsCodegen.runNested!{s32}(1, 2, 3)
const ReallocNestedPairOk      = #run GenericReallocDefaultArgsCodegen.runNested!{GenericReallocDefaultArgsCodegen.Pair}({left: 10, right: 11}, {left: 12, right: 13}, {left: 14, right: 15})
const ReallocRunSuiteOk        = #run GenericReallocDefaultArgsCodegen.runSuite()

#test
{
    Swag.require(ReallocPositionalS32Ok)
    Swag.require(ReallocNamedS32Ok)
    Swag.require(ReallocPositionalBoolOk)
    Swag.require(ReallocNamedBoolOk)
    Swag.require(ReallocPositionalPairOk)
    Swag.require(ReallocNamedPairOk)
    Swag.require(ReallocPositionalArrayOk)
    Swag.require(ReallocNamedArrayOk)
    Swag.require(ReallocNestedS32Ok)
    Swag.require(ReallocNestedPairOk)
    Swag.require(ReallocRunSuiteOk)
    Swag.require(GenericReallocDefaultArgsCodegen.runSuite())
}
