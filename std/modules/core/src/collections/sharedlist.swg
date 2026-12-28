#global public

using Swag

// A list that only grows, which every thread can read while others add to it.
//
// An element never moves: its address stays valid until the list is dropped, so that a reader keeps it without a lock. What
// is added cannot be changed nor removed. It suits what a program registers once, such as the decoders of a format.
//
// The storage comes from `allocator`, or from the default allocator of the thread that adds. It does not come from the
// allocator of the context, which can end before the list.
//
// ```swag
// var g_Names: SharedList!{string}
//
// g_Names.add("first")
// for name in g_Names
// {
//     Console.print(name)
// }
// ```
#[NoCopy, Opaque]
struct SharedList!{T}
{
    // Set it before the first element is added.
    #[Swag.GuardedBy("lock")]
    public allocator: maybe IAllocator

    private
    {
        lock:   Mutex
        total:  AtomicValue!{u64}                                          // Number of elements that a reader can see
        blocks: [SharedListBlocks] AtomicValue!{u64}     // Addresses: each block is twice as long as the one before
    }
}

private const SharedListBlocks = 40_u64
private const SharedListFirst  = 8_u64     // Number of elements of the first block

private impl SharedList
{
    // Returns the block of an element, and leaves its place there in `offset`.
    func blockOf(index: u64, offset: *u64)->u64
    {
        let group = index / SharedListFirst + 1
        let block = 63 - Swag.leadingZeros(group)
        deref offset = index - SharedListFirst * ((1_u64 << block) - 1)
        return block
    }

    mtd const storageOf(block: u64)->maybe [*] T => cast(maybe [*] T, .blocks[block].load())

    mtd const elementAt(index: u64)->*const T
        where result from me
    {
        var offset: u64
        let block = blockOf(index, ref offset)
        return unwrap .storageOf(block) + offset
    }

    mtd addNoLock(value: #fwd T)->*const T
        where holds .lock
        where result from me
    {
        var offset: u64
        let index     = .total.load()
        let block     = blockOf(index, ref offset)
        let allocator = .allocator orelse Swag.getContext().defaultAllocator orelse Swag.getContext().allocator
        if .storageOf(block) == null
        {
            .allocator = allocator
            let size = (SharedListFirst << block) * #sizeof(T)
            .blocks[block].store(cast(u64, Memory.alloc(size, allocator)))
        }

        let element = unwrap .storageOf(block) + offset
        element[0] = #nodrop #fwd value

        // A reader sees the element only after everything above.
        .total.store(index + 1)
        return element
    }
}

impl SharedList
{
    mtd opDrop()
    {
        var left = .total.load()
        for block in SharedListBlocks
        {
            let elements = .storageOf(block)
            if not elements
            {
                break
            }

            let size = SharedListFirst << block
            Swag.drop(elements, Math.min(left, size))
            left -= Math.min(left, size)
            Memory.free(elements, size * #sizeof(T), .allocator)
            .blocks[block].store(0)
        }

        .total.store(0)
    }

    // Returns the number of elements. Another thread can add one at any moment.
    mtd const count()->u64 => .total.load()

    // Returns whether the list has no element yet.
    mtd const isEmpty()->bool => .total.load() == 0

    // Returns an element, which stays where it is. Panics when `index` is not below [[count]].
    mtd const at(index: u64)->*const T
        where result from me
    {
        Swag.assert(index < .count())
        return .elementAt(index)
    }

    // Adds `value` at the end, and returns it. Give it with `#move` to add it without a copy.
    #[Discardable]
    mtd add(value: #fwd T)->*const T
        where result from me
    {
        Sync.scopedLock(ref .lock)
        return .addNoLock(#fwd value)
    }

    // Adds `value`, unless `isSame` returns true for an element of the list. Returns whether it was added.
    //
    // `isSame` runs under the lock of the list: it must not add to the same list.
    #[Discardable]
    mtd addOnce(value: #fwd T, isSame: func||(item: *const T)->bool)->bool
    {
        Sync.scopedLock(ref .lock)
        for index in .total.load()
        {
            if isSame(.elementAt(index))
            {
                return false
            }
        }

        discard .addNoLock(#fwd value)
        return true
    }

    // Visits the elements that the list has when the loop starts, in the order they were added.
    //
    // A struct, and any element visited by address, is bound through a constant pointer.
    #[Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item, index: u64))
    {
        let visitCount = .count()
        for visitIdx in visitCount
        {
            let element = .at(visitIdx)
            #static if ptr
            {
                #inject(stmt, item = element, index = visitIdx)
            }
            else if Reflection.isStruct(T)
            {
                #inject(stmt, item = element, index = visitIdx)
            }
            else
            {
                #inject(stmt, item = deref element, index = visitIdx)
            }
        }
    }
}
