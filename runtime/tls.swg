#global #[Swag.StrictSafety]
#global namespace Swag

// Releases the copy a thread made of a thread-local global.
#[Swag.CallingConvention(.C)]
private func __releaseTlsVar(value: maybe *void)
{
    if value
    {
        #[Swag.Trusted("The host gives back the block that '__tlsVarPtr' stored in the slot")]
        {
            __bootstrapFree(cast(maybe [*] void, value))
        }
    }
}

// Allocates one host thread-storage slot for a runtime thread-local global.
func __tlsAlloc()->u64
{
    let slot = __hostTlsAlloc()
    if slot == Swag.U64.Max
    {
        Swag.panic("too many thread-local globals for the platform", #curlocation)
    }

    return slot
}

#[Swag.Inline]
func __tlsGetValue(id: u64)->maybe *void => __hostTlsGet(id)
#[Swag.NeedsTrust("The slot keeps 'value', which is read back as the context of the thread"),
    Swag.Trusted("The host only keeps the address, that the caller answers for")]
func __tlsSetValue(id: u64, value: maybe *void)->bool => __hostTlsSet(id, value)

// Returns the current thread's runtime context, lazily creating it on a thread the runtime has
// never seen (an operating-system-owned callback thread, for example).
//
// `threadOffset` is the calling module's record of where the slot sits from the thread pointer:
// zero until learned, 1 when the platform has no such place. Once it holds a distance, generated
// code reads the slot itself and lands here only for a thread without a context. Multiple threads
// may learn the same offset, so all accesses to this shared record are atomic.
func __tlsGetPtr(id: u64, threadOffset: maybe *u64 = null)->maybe *void
{
    var ptr = __tlsGetValue(id)
    if not ptr
    {
        ptr = __tlsCreatePtr(id)
    }

    if threadOffset and Swag.atomicLoad(threadOffset) == 0
    {
        Swag.atomicStore(threadOffset, __hostTlsThreadOffset(id))
    }

    return ptr
}

private func __tlsCreatePtr(id: u64)->maybe *void
{
    let size = #sizeof(Swag.Context)
    let ptr  = __bootstrapAlloc(size)
    if not ptr
    {
        return null
    }

    #[Swag.Trusted("The block was just allocated with the size of a 'Context'")]
    {
        Swag.memset(ptr, 0, size)
        cast(*Swag.Context, ptr).runtimeTlsIdPlusOne = id + 1
    }

    var isKept = false
    #[Swag.Trusted("'ptr' is the context that was just made for this thread")]
    {
        isKept = __tlsSetValue(id, ptr)
    }

    if not isKept
    {
        #[Swag.Trusted("The slot did not take the block, so that nothing else holds it")]
        {
            __bootstrapFree(cast(maybe [*] void, ptr))
        }

        return null
    }

    // The lazily-created context starts zeroed, which is unusable: the first allocation on such a
    // thread would call through a null allocator interface. Set the slot before installing the
    // allocator so Swag.getContext() inside __runtimeAllocator resolves to this context.
    discard __runtimeAllocator()
    return ptr
}

// Returns the calling thread's copy of a thread-local global, creating it on first access.
//
// `idSlot` is module storage holding the host slot for that global. The copy uses bootstrap
// allocation because the normal Swag allocator itself reaches this path.
func __tlsVarPtr(idSlot: *u64, size: u64, alignment: u32, init: *const void)->maybe *void
{
    var id = Swag.atomicLoad(idSlot)
    if id == 0
    {
        let slot = __hostThreadStorageAlloc(ref __releaseTlsVar)
        if not slot
        {
            Swag.panic("too many thread-local globals for the platform", #curlocation)
        }

        let previous = Swag.atomicCompareExchange(idSlot, 0, slot)
        if previous == 0
        {
            id = slot
        }
        else
        {
            __hostThreadStorageFree(slot)
            id = previous
        }
    }

    let known = __hostThreadStorageGet(id)
    if known
    {
        return known
    }

    let created = __bootstrapAllocAligned(size, alignment)
    if not created
    {
        return null
    }

    #[Swag.Trusted("The compiler gives the initial value of the global and its size, which is the size of the block")]
    {
        Swag.memcpy(created, init, size)
    }

    var isStored = false
    #[Swag.Trusted("The host keeps the block for the thread, and gives it back to '__releaseTlsVar'")]
    {
        isStored = __hostThreadStorageSet(id, created)
    }

    if not isStored
    {
        #[Swag.Trusted("The slot did not take the block, so that nothing else holds it")]
        {
            __bootstrapFree(cast(maybe [*] void, created))
        }

        return null
    }

    return created
}
