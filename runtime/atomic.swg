#global #[Swag.StrictSafety]
#global namespace Swag

// Integer storage whose every access is one indivisible operation.
//
// `T` is one of the sized integer types. Reads and writes go through this type's operations
// only: an ordinary read or write of the same storage beside them is a data race, so the field
// is not part of the API. Values are noncopyable so copying cannot read their storage outside
// these atomic operations.
//
// `load` uses acquire ordering; `store` is sequentially consistent.
// [[Swag.AtomicValue.loadAcquire]] and [[Swag.AtomicValue.storeRelease]] provide the matching
// acquire and release operations for publishing data between threads. The relaxed forms
// promise no ordering beyond the value itself. The current runtime may provide stronger
// ordering for those forms. Read-modify-write operations are sequentially consistent.
//
// ```swag
// var counter: Swag.AtomicValue!{u32}
// counter.add(1)
// Swag.assert(counter.load() == 1)
// ```
#[Swag.NoCopy]
struct AtomicValue!{T}
{
    // Storage reached only through the atomic operations.
    storage: T
}

impl AtomicValue
{
    // Returns the current value.
    #[Swag.Trusted("The atomic load only reads through the address that '#unconst' opens")]
    mtd const load()->T
        where never locks => Swag.atomicLoad(cast #unconst (*T, ref .storage))

    // Returns the current value.
    //
    // When it was written by [[Swag.AtomicValue.storeRelease]], everything the writing
    // thread did before that write is visible after this read.
    #[Swag.Trusted("The atomic load only reads through the address that '#unconst' opens")]
    mtd const loadAcquire()->T
        where never locks => Swag.atomicLoad(cast #unconst (*T, ref .storage))

    // Returns the current value without ordering other accesses.
    //
    // Use it for a count or statistic that no other access depends on.
    #[Swag.Trusted("The atomic load only reads through the address that '#unconst' opens")]
    mtd const loadRelaxed()->T
        where never locks => Swag.atomicLoad(cast #unconst (*T, ref .storage))

    // Replaces the value.
    mtd store(value: T)
        where never locks
    {
        discard Swag.atomicExchange(ref .storage, value)
    }

    // Replaces the value and publishes earlier writes.
    //
    // A thread whose [[Swag.AtomicValue.loadAcquire]] reads it sees everything written
    // before it: this can publish data behind a flag or release a lock. A later read
    // in this thread is not ordered against the store; [[Swag.AtomicValue.store]]
    // provides that ordering.
    mtd storeRelease(value: T)
        where never locks
    {
        Swag.atomicStore(ref .storage, value)
    }

    // Replaces the value, ordered against nothing else.
    mtd storeRelaxed(value: T)
        where never locks
    {
        Swag.atomicStore(ref .storage, value)
    }

    // Replaces the value and returns what it was.
    mtd exchange(value: T)->T
        where never locks => Swag.atomicExchange(ref .storage, value)

    // Replaces the value with `value` only if it currently equals `compare`.
    //
    // Returns the value found before the attempt, so the exchange succeeded when the result
    // equals `compare`.
    mtd compareExchange(compare, value: T)->T
        where never locks => Swag.atomicCompareExchange(ref .storage, compare, value)

    // Adds `value` and returns the value held before the addition.
    #[Swag.Discardable]
    mtd add(value: T)->T
        where never locks => Swag.atomicAdd(ref .storage, value)

    // Subtracts `value` and returns the value held before the subtraction.
    #[Swag.Discardable]
    mtd sub(value: T)->T
        where never locks => Swag.atomicAdd(ref .storage, cast #wrap (T, (~value + #wrap 1)))

    // Applies a bitwise and, and returns the value held before it.
    #[Swag.Discardable]
    mtd bitAnd(value: T)->T
        where never locks => Swag.atomicAnd(ref .storage, value)

    // Applies a bitwise or, and returns the value held before it.
    #[Swag.Discardable]
    mtd bitOr(value: T)->T
        where never locks => Swag.atomicOr(ref .storage, value)

    // Applies a bitwise exclusive or, and returns the value held before it.
    #[Swag.Discardable]
    mtd bitXor(value: T)->T
        where never locks => Swag.atomicXor(ref .storage, value)
}

// A one-way flag that any thread can raise and every thread can observe.
//
// A zero-initialized value is lowered. Raising is idempotent, so a request that several threads
// make at once is one request; nothing lowers a flag except an explicit [[Swag.AtomicFlag.reset]] on a
// value no other thread can still reach.
#[Swag.NoCopy]
struct AtomicFlag
{
    // Raised state, reached only through the flag operations.
    state: AtomicValue!{u32}
}

impl AtomicFlag
{
    // Raises the flag, and returns whether this call is the one that raised it.
    #[Swag.Discardable]
    mtd raise()->bool
        where never locks => .state.exchange(1) == 0

    // Returns whether the flag is raised.
    mtd const isRaised()->bool
        where never locks => .state.load() != 0

    // Lowers the flag. Valid only while no other thread can reach it.
    mtd reset()
        where never locks => .state.store(0)
}
