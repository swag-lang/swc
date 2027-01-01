#global private

using Swag

struct ArrayPtrGrowthProbeAllocator
{
    allocationCount: u32
    #[Swag.Align(16)]
    storage: [16] u8
}

struct ArrayPtrCopyFailureAllocator
{
    backing:         Swag.IAllocator
    allocationCount: u32
    successfulCount: u32
    failAt:          u32
    freeCount:       u32
}

impl Swag.IAllocator for ArrayPtrCopyFailureAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest)
    {
        .allocationCount += 1
        if .allocationCount == .failAt
        {
            request.address = null
            return
        }

        .successfulCount += 1
        .backing.alloc(request)
    }

    mtd impl realloc(request: *Swag.AllocatorRequest)
    {
        let isNew = not request.address
        .backing.realloc(request)
        if isNew and request.address
        {
            .successfulCount += 1
        }
    }

    mtd impl free(request: *Swag.AllocatorRequest)
    {
        .freeCount += 1
        .backing.free(request)
    }
}

impl Swag.IAllocator for ArrayPtrGrowthProbeAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest)
    {
        .allocationCount += 1
        request.address  = ref .storage[0]
    }

    mtd impl realloc(request: *Swag.AllocatorRequest) { request.address = null }
    mtd impl free(_: *Swag.AllocatorRequest) {}
}

#test
{
    var allocator:    ArrayPtrGrowthProbeAllocator
    let allocatorItf: IAllocator = ref allocator
    let context = Swag.getContext()
    let originalAllocator        = context.allocator
    context.allocator = allocatorItf
    defer context.allocator = originalAllocator

    var values: ArrayPtr!{s32}
    let failed = Swag.catchPanic(func|ref values|() { discard values.addNew() })
    Swag.require(failed.raised)
    Swag.require(allocator.allocationCount == 0 and values.isEmpty())

    #static if #safety(Swag.SafetyWhat.BoundCheck)
    {
        let invalidIndex = Swag.catchPanic(func|ref values|() { discard values.insertNew(1) })
        Swag.require(invalidIndex.raised and allocator.allocationCount == 0 and values.isEmpty())
    }
}

// A failed deep copy releases the objects and array storage it already allocated.
#test
{
    let context   = Swag.getContext()
    var allocator = ArrayPtrCopyFailureAllocator{backing: unwrap context.allocator}
    scope
    {
        var values: ArrayPtr!{s32}
        values.allocator = ref allocator
        for value in 10
        {
            deref values.addNew() = cast(s32, value + 1)
        }

        allocator.allocationCount = 0
        allocator.failAt = 4
        let failed = Swag.catchPanic(func|ref values|()
        {
            let copied = values
            discard copied.count
        })
        Swag.require(failed.raised)
        Swag.require(values.count == 10 and deref unwrap values[0] == 1 and deref unwrap values[9] == 10)

        allocator.failAt = 0
        values.clear()
    }

    Swag.require(allocator.successfulCount == allocator.freeCount,
                 Format.toString("successful allocations %, frees %", allocator.successfulCount, allocator.freeCount))
}
