#global private
using Swag

var DropCount: u32 = 0
var DropTrace: u64 = 0

func resetDropHooks()
{
    DropCount = 0
    DropTrace = 0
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

func encodeByteTrace(buffer: maybe [*] u8, count: u64)->u64
{
    var result: u64 = 0
    if buffer != null
    {
        for i in count
        {
            result = result * 100 + cast(u64, buffer[i])
        }
    }
    return result * 100 + count
}

func encodeTrackedTrace(buffer: maybe [*] DropTracked, count: u64)->u64
{
    var result: u64 = 0
    if buffer != null
    {
        for i in count
        {
            result = result * 100 + cast(u64, buffer[i].value)
        }
    }
    return result * 100 + count
}

struct ByteInitInfo
{
    firstTrace:  u64
    secondTrace: u64
    count:       u64
    capacity:    u64
}

struct DropRunInfo
{
    liveTrace: u64
    drops:     u32
    dropTrace: u64
    count:     u64
    capacity:  u64
}

struct DropTracked
{
    value: s32 = 9
}

impl DropTracked
{
    mtd opDrop()
    {
        DropCount += 1
        DropTrace = DropTrace * 100 + cast(u64, .value)
    }
}

struct DirectByteBuffer
{
    allocator: maybe IAllocator
    buffer:    maybe [*] u8
    count:     u64
    capacity:  u64
}

impl DirectByteBuffer
{
    mtd opDrop() { .free() }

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
        req.address = .buffer
        req.size    = newCapacity
        req.oldSize = .capacity
        let talloc = unwrap .allocator
        talloc.realloc(ref req)
        .buffer   = cast(maybe [*] u8, req.address)
        .capacity = newCapacity
    }

    mtd resize(newCount: u64)
    {
        if newCount == .count
        {
            return
        }
        if newCount > .count
        {
            .reserve(newCount)
            Swag.init(.buffer + .count, newCount - .count)
        }
        else
        {
            Swag.drop(.buffer + newCount, .count - newCount)
        }

        .count = newCount
    }

    mtd free()
    {
        if not .buffer
        {
            return
        }

        Swag.drop(.buffer, .count)

        var req: AllocatorRequest
        req.size    = .capacity
        req.address = .buffer
        let talloc = unwrap .allocator
        talloc.free(ref req)
        .buffer = null
        .count, .capacity = 0
    }
}

struct HelperByteBuffer
{
    allocator: maybe IAllocator
    buffer:    maybe [*] u8
    count:     u64
    capacity:  u64
}

impl HelperByteBuffer
{
    mtd opDrop() { .free() }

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

        .buffer   = cast(maybe [*] u8, helperRealloc(.buffer, newCapacity, .capacity, .allocator))
        .capacity = newCapacity
    }

    mtd resize(newCount: u64)
    {
        if newCount == .count
        {
            return
        }
        if newCount > .count
        {
            .reserve(newCount)
            Swag.init(.buffer + .count, newCount - .count)
        }
        else
        {
            Swag.drop(.buffer + newCount, .count - newCount)
        }

        .count = newCount
    }

    mtd free()
    {
        if not .buffer
        {
            return
        }

        Swag.drop(.buffer, .count)
        helperFree(.buffer, .capacity, .allocator)
        .buffer = null
        .count, .capacity = 0
    }
}

struct MemoryTrackedBuffer
{
    allocator: maybe IAllocator
    buffer:    maybe [*] DropTracked
    count:     u64
    capacity:  u64
}

impl MemoryTrackedBuffer
{
    mtd opDrop() { .free() }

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

        .buffer   = cast(maybe [*] DropTracked, memoryLikeRealloc(.buffer, newCapacity * #sizeof(DropTracked), .capacity * #sizeof(DropTracked), .allocator))
        .capacity = newCapacity
    }

    mtd resize(newCount: u64, seed: s32 = 9)
    {
        if newCount == .count
        {
            return
        }
        if newCount > .count
        {
            .reserve(newCount)
            Swag.init(.buffer + .count, newCount - .count)(seed)
        }
        else
        {
            Swag.drop(.buffer + newCount, .count - newCount)
        }

        .count = newCount
    }

    mtd free()
    {
        if not .buffer
        {
            return
        }

        Swag.drop(.buffer, .count)
        memoryLikeFree(.buffer, .capacity * #sizeof(DropTracked), .allocator)
        .buffer = null
        .count, .capacity = 0
    }
}

func directAllocatorRunInitInfo()->ByteInitInfo
{
    var values: DirectByteBuffer
    values.resize(4)
    let firstTrace = encodeByteTrace(values.buffer, values.count)

    let buf = unwrap values.buffer
    buf[0] = 3
    buf[1] = 7
    values.resize(2)
    values.resize(5)
    let secondTrace = encodeByteTrace(values.buffer, values.count)

    let count    = values.count
    let capacity = values.capacity
    values.free()
    return ByteInitInfo{firstTrace, secondTrace, count, capacity}
}

func helperAllocatorRunInitInfo()->ByteInitInfo
{
    var values: HelperByteBuffer
    values.resize(3)
    let firstTrace = encodeByteTrace(values.buffer, values.count)

    let buf = unwrap values.buffer
    buf[0] = 4
    buf[2] = 9
    values.resize(1)
    values.resize(4)
    let secondTrace = encodeByteTrace(values.buffer, values.count)

    let count    = values.count
    let capacity = values.capacity
    values.free()
    return ByteInitInfo{firstTrace, secondTrace, count, capacity}
}

func memoryAllocatorRunDropInfo()->DropRunInfo
{
    resetDropHooks()

    var values: MemoryTrackedBuffer
    values.resize(4, 9)
    let buf = unwrap values.buffer
    for i in 4
    {
        buf[i].value = cast(s32, (i + 1))
    }

    values.resize(2, 8)
    values.resize(5, 8)
    let liveTrace = encodeTrackedTrace(values.buffer, values.count)
    values.free()
    return DropRunInfo{liveTrace, DropCount, DropTrace, values.count, values.capacity}
}

const DirectRunInfo = #run directAllocatorRunInitInfo()
const HelperRunInfo = #run helperAllocatorRunInitInfo()
const MemoryRunInfo = #run memoryAllocatorRunDropInfo()

#test
{
    Swag.require(DirectRunInfo.firstTrace == 4)
    Swag.require(DirectRunInfo.secondTrace == 30_700_000_005)
    Swag.require(DirectRunInfo.count == 5)
    Swag.require(DirectRunInfo.capacity == 5)

    let v = directAllocatorRunInitInfo()
    Swag.require(v.firstTrace == DirectRunInfo.firstTrace)
    Swag.require(v.secondTrace == DirectRunInfo.secondTrace)
    Swag.require(v.count == DirectRunInfo.count)
    Swag.require(v.capacity == DirectRunInfo.capacity)
}

#test
{
    Swag.require(HelperRunInfo.firstTrace == 3)
    Swag.require(HelperRunInfo.secondTrace == 400000004)
    Swag.require(HelperRunInfo.count == 4)
    Swag.require(HelperRunInfo.capacity == 4)

    let v = helperAllocatorRunInitInfo()
    Swag.require(v.firstTrace == HelperRunInfo.firstTrace)
    Swag.require(v.secondTrace == HelperRunInfo.secondTrace)
    Swag.require(v.count == HelperRunInfo.count)
    Swag.require(v.capacity == HelperRunInfo.capacity)
}

#test
{
    Swag.require(MemoryRunInfo.liveTrace == 10208080805)
    Swag.require(MemoryRunInfo.drops == 7)
    Swag.require(MemoryRunInfo.dropTrace == 3040102080808)
    Swag.require(MemoryRunInfo.count == 0)
    Swag.require(MemoryRunInfo.capacity == 0)

    let v = memoryAllocatorRunDropInfo()
    Swag.require(v.liveTrace == MemoryRunInfo.liveTrace)
    Swag.require(v.drops == MemoryRunInfo.drops)
    Swag.require(v.dropTrace == MemoryRunInfo.dropTrace)
    Swag.require(v.count == MemoryRunInfo.count)
    Swag.require(v.capacity == MemoryRunInfo.capacity)
}
