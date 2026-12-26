#global public
#global namespace Memory
#global #[Swag.StrictSafety]

using Swag

// Copies `size` bytes from `source` to `destination`, which must not overlap.
//
// Both pointers must be non-null, including when `size` is zero.
// Use [[Core.Memory.copyOverlapping]] for regions that can overlap.
#[Inline, Trusted("The caller has these bytes, which is what the parameters ask: strict code calls this in a trusted block")]
func copy(destination: [*] void, source: [*] const void, size: u64)
    where never locks
{
    if size
    {
        Swag.memcpy(destination, source, size)
    }
}

// Copies `size` bytes from `source` to `destination`, which may overlap.
//
// Both pointers must be non-null, including when `size` is zero.
#[Inline, Trusted("The caller has these bytes, which is what the parameters ask: strict code calls this in a trusted block")]
func copyOverlapping(destination: [*] void, source: [*] const void, size: u64)
    where never locks
{
    if size
    {
        Swag.memmove(destination, source, size)
    }
}

// Compares `size` bytes of `left` and `right` lexicographically.
//
// Returns a negative value, zero, or a positive value when `left` orders before, equal to, or
// after `right`. A zero `size` compares equal; both pointers must still be non-null.
#[Inline, Trusted("The caller has these bytes, which is what the parameters ask: strict code calls this in a trusted block")]
func compare(left, right: [*] const void, size: u64)->s32
    where never locks
{
    if not size
    {
        return 0
    }

    return Swag.memcmp(left, right, size)
}

// Returns whether two values have identical object representations.
#[Inline, Trusted("Each address shows one value of this size")]
func bytesEqual!{T}(left, right: *const T)->bool
    where never locks => Swag.memcmp(left, right, #sizeof(T)) == 0

// Fills `size` bytes at `dest` with zeros.
//
// Use `Swag.init` instead when resetting a declared value to its language defaults.
#[Inline, Trusted("The caller has these bytes, which is what the parameters ask: strict code calls this in a trusted block")]
func clear(dest: [*] void, size: u64)
    where never locks
{
    if size
    {
        Swag.memset(dest, 0, size)
    }
}

// Fills `size` bytes at `dest` with `value`.
#[Inline, Trusted("The caller has these bytes, which is what the parameters ask: strict code calls this in a trusted block")]
func set(dest: [*] void, value: u8, size: u64)
    where never locks
{
    if size
    {
        Swag.memset(dest, value, size)
    }
}

// Rounds `value` up to a multiple of `alignment`, which must be a power of two.
//
// An alignment of zero uses the native pointer alignment. Panics if the rounded value cannot fit
// in `u64`.
#[Inline]
func align(value: u64, alignment: u32)->u64
    where never writes
    where never locks
{
    Swag.assert(not alignment or not (alignment & (alignment - 1)), "alignment must be a power of two")
    let effectiveAlignment = alignment != 0 ? alignment : cast(u32, #sizeof(*void))
    let mask      = cast(u64, effectiveAlignment) - 1
    let remainder = value & mask
    if not remainder
    {
        return value
    }

    let increment = cast(u64, effectiveAlignment) - remainder
    Swag.assert(value <= Swag.U64.Max - increment, "aligned value exceeds addressable range")
    return value + increment
}

// Rounds `value` up to an address that is a multiple of `alignment`, which must be a power of two.
#[Inline]
func align(value: [*] const void, alignment: u32)->[*] const void
    where never writes
    where never locks => cast([*] const void, align(cast(u64, value), alignment))

// Releases every allocation owned by the context's temporary allocator.
func releaseTemporaryAllocations()
{
    Swag.getContext().tempAllocator.releaseAll()
}

// Returns the context allocator when tasks on the runtime workers can share it, or null.
//
// Only the runtime's own [[Swag.Allocator]] is known to accept concurrent calls. A parallel
// algorithm keeps to the calling thread when this returns null, and otherwise installs the
// result in each task with [[Core.Memory.withAllocator]].
func workerAllocator()->maybe Swag.IAllocator
{
    let allocator = Swag.getContext().allocator
    let sharedType: typeinfo = Swag.Allocator
    return allocator and Swag.kindOf(allocator) == sharedType ? allocator : null
}

// Runs `stmt` with `allocator` installed as the context allocator, then restores the previous one.
//
// The previous allocator also comes back when an error leaves `stmt`.
#[Swag.Macro]
func withAllocator(allocator: maybe Swag.IAllocator, stmt: #code)
{
    // The context also carries the raised error, so it stays the same one through the statement.
    let context  = Swag.getContext()
    let previous = context.allocator
    defer context.allocator = previous
    context.allocator = allocator

    #inject(stmt)
}

// Installs the default allocator of the thread as the context allocator until the end of the calling scope.
//
// A table that the whole process shares fills with this: what its first caller puts there must live longer than the
// allocator that this caller happens to have.
#[Swag.Mixin]
func useProcessAllocator()
{
    let processContext    = Swag.getContext()
    let previousAllocator = processContext.allocator
    defer processContext.allocator = previousAllocator
    processContext.allocator = processContext.defaultAllocator
}

// Runs `stmt` with the temporary allocator installed as the context allocator, then restores the previous one.
#[Swag.Macro]
func withTemporaryAllocator(stmt: #code)
{
    withAllocator(Swag.getContext().tempAllocator)
    {
        #inject(stmt)
    }
}
