#global private

using Swag

struct ArrayPtrGrowthProbeAllocator
{
    allocationCount: u32
    #[Swag.Align(16)]
    storage: [16] u8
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
