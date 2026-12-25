#global private

using Swag, Core

// A standalone TypeFace still owns its dynamically allocated cache/source name.
#test
{
    var allocator: Swag.Allocator
    allocator.setup()
    defer allocator.releaseAll()

    let context = Swag.getContext()
    let previousAllocator = context.allocator
    defer context.allocator = previousAllocator
    let testAllocator: IAllocator = ref allocator
    context.allocator = testAllocator

    let baseline = allocator.stats().countAlloc
    var typeface: TypeFace
    typeface.fullName = "pixel test typeface name longer than inline String storage"
    Swag.require(allocator.stats().countAlloc > baseline)

    Swag.drop(ref typeface, 1)
    Swag.init(ref typeface, 1)
    Swag.require(allocator.stats().countAlloc == baseline)
}

// The cache of the process keeps nothing in the allocator that its first caller happens to have.
#test
{
    let bytes = expect makeFallbackTestBytes(false)
    var allocator: Swag.Allocator
    allocator.setup()
    defer allocator.releaseAll()

    let baseline = allocator.stats().countAlloc
    Memory.withAllocator(ref allocator)
    {
        discard expect TypeFace.create("a cached typeface whose name is longer than inline String storage", bytes.toSlice())
    }

    Swag.require(allocator.stats().countAlloc == baseline)
}
