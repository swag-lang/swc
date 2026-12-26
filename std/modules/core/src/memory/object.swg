#global public
#global namespace Memory

using Swag

private func checkedArraySize(elementSize, count: u64, loc: Swag.SourceCodeLocation)->u64
    where never writes
{
    if elementSize and count > Swag.U64.Max / elementSize
    {
        Swag.panic("memory region size exceeds addressable range", loc)
    }

    return elementSize * count
}

// Allocates a value of the runtime type `type` and default-initializes it.
//
// Panics when the type cannot be default-initialized. Runtime type information does not expose
// alignment, so pass `alignment` when the concrete type requires more than the default allocator alignment.
func new(type: typeinfo, allocator: maybe IAllocator = null, alignment: u32 = 0, hint: maybe string = null, loc = #callerlocation)->*u8
    where result from nothing
{
    let userHint = hint orelse type.fullname
    if not canDefaultInit(type)
    {
        Swag.panic("Memory.new cannot default-initialize this type", loc)
    }

    let ptr = alloc(cast(u64, type.sizeof), allocator, alignment, userHint, loc)
    defaultInit(ptr, type)
    #[Trusted("The block has the size of the type, and a type that can be allocated has at least one byte")]
    {
        return ptr
    }
}

// Allocates one value of `T` and default-initializes it.
func new!{T}(allocator: maybe IAllocator = null, alignment: u32 = 0, hint: maybe string = null, loc = #callerlocation)->*T
    where result from nothing
{
    let userHint = hint orelse #stringof(T)
    let effectiveAlignment = Swag.max(alignment, cast(u32, #alignof(T)))
    #[Trusted("The block has the size and the alignment of the value, which is initialized before anything reads it")]
    {
        let ptr = cast(*T, alloc(#sizeof(T), allocator, effectiveAlignment, userHint, loc))
        Swag.init(ptr, 1)
        return ptr
    }
}

// Drops the value at `ptr` and releases its storage.
//
// The storage must come from `allocator`, or from the context allocator when it is null. A null
// `ptr` does nothing.
func delete!{T}(ptr: maybe *T, allocator: maybe IAllocator = null, hint: maybe string = null, loc = #callerlocation)
    where ends ptr
    where drops T
    where never writes
{
    if not ptr
    {
        return
    }

    let userHint = hint orelse #stringof(T)
    assertIsAllocated(ptr, #sizeof(T), allocator, userHint, loc)
    Swag.drop(ptr)
    free(ptr, #sizeof(T), allocator, userHint, loc)
}

// Drops the value of the runtime type `type` at `ptr` and releases its storage.
//
// A null `ptr` does nothing.
func delete(ptr: maybe *void, type: typeinfo, allocator: maybe IAllocator = null, hint: maybe string = null, loc = #callerlocation)
    where ends ptr
    where never writes
{
    if not ptr
    {
        return
    }

    Swag.assert(type != null)
    let userHint = hint orelse type.name
    assertIsAllocated(ptr, cast(u64, type.sizeof), allocator, userHint, loc)

    dropType(ptr, type)

    free(ptr, cast(u64, type.sizeof), allocator, userHint, loc)
}

// Allocates `num` contiguous values of `T` and default-initializes them.
//
// `num` must not be zero. Panics if the total byte size exceeds the addressable range.
func new!{T}(num: u64, allocator: maybe IAllocator = null, alignment: u32 = 0, hint: maybe string = null, loc = #callerlocation)->[*] T
    where result from nothing
{
    Swag.assert(num > 0)

    let userHint  = hint orelse #stringof(T)
    let effectiveAlignment = Swag.max(alignment, cast(u32, #alignof(T)))
    let byteCount = checkedArraySize(#sizeof(T), num, loc)
    let ptr       = cast([*] T, alloc(byteCount, allocator, effectiveAlignment, userHint, loc))
    Swag.init(ptr, num)
    return ptr
}

// Drops the `num` contiguous values at `ptr` and releases their storage.
//
// A null `ptr` does nothing. Panics if the total byte size exceeds the addressable range.
func delete!{T}(ptr: maybe [*] T, num: u64, allocator: maybe IAllocator = null, hint: maybe string = null, loc = #callerlocation)
    where ends ptr
    where drops T
    where never writes
{
    if not ptr
    {
        return
    }

    Swag.assert(num > 0)

    let userHint  = hint orelse #stringof(T)
    let byteCount = checkedArraySize(#sizeof(T), num, loc)
    assertIsAllocated(ptr, byteCount, allocator, userHint, loc)
    Swag.drop(ptr, num)
    free(ptr, byteCount, allocator, userHint, loc)
}
