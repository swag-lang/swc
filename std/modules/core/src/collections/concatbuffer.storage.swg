#global public

// Takes, gives and frees the storage of a buffer. The checks of the strict sources cannot follow whole blocks that change
// owner, so this file is apart from the rest of the type.
//
// The first bucket of a buffer that takes the storage of its caller has its header inside the buffer, so that nothing is
// allocated for it. The buffer then has pointers to itself, which follow it when it moves.
impl ConcatBuffer
{
    // Initializes the buffer by taking ownership of the storage of `data` as its first bucket.
    //
    // The slice supplies capacity, not content: the buffer starts empty. Its storage must be
    // releasable through the selected allocator, which is captured from the context when unset.
    // The bucket header remains embedded; moving the buffer invalidates positions in that header.
    #[Swag.NeedsTrust("the allocator of the buffer frees the storage of 'data', so it must have given it")]
    mtd setFirstBucket(data: [..] u8)
        where .embeddedFirstBucket.data keeps data
        where ends data
    {
        Swag.assert(.firstBucket == null)
        if not .allocator
        {
            .allocator = Swag.getContext().allocator
        }

        .embeddedFirstBucket = ConcatBufferBucket.fromBlock(data.buffer, data.count)
        .usesEmbeddedBucket  = true
        .firstBucket, .lastBucket, .curBucket = ref .embeddedFirstBucket
        .cursor = 0
    }

    // Rebinds an embedded bucket header after ownership moves to another value.
    mtd opPostMove()
    {
        if not .usesEmbeddedBucket
        {
            return
        }

        let previousFirst = .firstBucket
        .firstBucket = ref .embeddedFirstBucket
        if .curBucket == previousFirst
        {
            .curBucket = .firstBucket
        }

        if .lastBucket == previousFirst
        {
            .lastBucket = .firstBucket
        }
    }

    // Frees every bucket and its bytes. The fields of the buffer still show them.
    internal mtd freeBuckets()
        where ends .firstBucket
        where never writes
    {
        var next = .firstBucket
        while next
        {
            let bucket = next
            next = bucket.next
            Memory.free(bucket.data, bucket.size, .allocator)
            if bucket != ref .embeddedFirstBucket
            {
                Memory.free(bucket, #sizeof(ConcatBufferBucket), .allocator)
            }
        }
    }

    private mtd takeLinearStorage()->struct { data: [*] u8, count: u64, capacity: u64 }
    {
        // Only the storage of a linear buffer can be taken whole.
        Swag.assert(.lastBucket == .firstBucket)

        let firstBucket = unwrap .firstBucket
        let count       = firstBucket.count
        let capacity    = firstBucket.size

        // Transfer the bytes, then release the header and any buckets retained by clear().
        let data = unwrap firstBucket.takeStorage()
        .release()

        return {data: data, count: count, capacity: capacity}
    }

    // Returns an owned string, transferring a single heap bucket when possible.
    //
    // Transferring storage leaves the buffer empty and reusable and invalidates its borrows.
    // Storage grows when needed to satisfy String capacity and null-termination requirements.
    // Multiple active buckets or an embedded first bucket are copied, leaving the buffer intact.
    // A buffer without allocated storage returns an empty string.
    mtd moveToString()->String
        where ends .firstBucket
    {
        if not .firstBucket
        {
            return {}
        }

        // We can only steal the storage when the buffer owns a single heap bucket.
        if .lastBucket != .firstBucket or .firstBucket == ref .embeddedFirstBucket
        {
            return .toString(.allocator)
        }

        // Take the single heap bucket as the string's storage.
        let storage = .takeLinearStorage()
        return String.fromStorage(.allocator, storage.data, storage.count, storage.capacity)
    }

    // Returns one owned byte array, transferring a single heap bucket when possible.
    //
    // A null `alloc` selects the current context allocator. A transfer empties the
    // buffer and invalidates its borrows. Multiple buckets, embedded storage, or a
    // different allocator require a copy and leave the source unchanged.
    mtd moveToArray(alloc: maybe Swag.IAllocator = null)->Array!{u8}
        where ends .firstBucket
    {
        let target = alloc ? alloc : Swag.getContext().allocator
        if not .count() or .lastBucket != .firstBucket or .usesEmbeddedBucket or .allocator != target
        {
            return .toArray(alloc)
        }

        let storage = .takeLinearStorage()
        return Array!{u8}.fromStorage(unwrap target, storage.data, storage.count, storage.capacity)
    }
}
