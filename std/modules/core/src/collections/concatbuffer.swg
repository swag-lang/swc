#global export

// One memory block in the bucket chain of a [[Core.ConcatBuffer]].
struct ConcatBufferBucket
{
    public readonly
    {
        #[Swag.Owns]
        data: maybe [*] u8     // Pointer to the raw memory of the bucket.
        #[Swag.Owns]
        next:        maybe *ConcatBufferBucket     // Pointer to the next bucket in the chain.
        count:       u64     // Number of bytes used in this bucket.
        size:        u64     // Total allocated size of this bucket in bytes.
        countBefore: u64     // Total number of bytes in all preceding buckets.
    }
}

// A cursor position in a [[Core.ConcatBuffer]], made of a bucket and an address inside it.
//
// A default position designates the beginning of the buffer.
struct ConcatBufferPosition
{
    public readonly
    {
        bucket:  maybe *ConcatBufferBucket     // The bucket containing the position.
        pointer: maybe [*] u8     // The exact memory address of the position.
    }
}

// A growable byte buffer stored as a chain of buckets.
//
// Growing adds a bucket instead of reallocating and copying the bytes already written, which makes
// it efficient for building data piece by piece. It owns its storage and can be moved with `#move`;
// implicit copies are rejected.
struct ConcatBuffer
{
    public
    {
        allocator:   maybe Swag.IAllocator     // The allocator to use for all memory operations.
        granularity: u64 = 1024     // The default size for newly allocated buckets.
    }

    // The bucket chain and the cursor inside it. Append and seek through the methods, which keep
    // the chain, the per-bucket counts and the cursor consistent.

    private
    {
        #[Swag.Owns]
        firstBucket:         maybe *ConcatBufferBucket     // The first bucket in the chain.
        curBucket:           maybe *ConcatBufferBucket     // The bucket the cursor is located in.
        lastBucket:          maybe *ConcatBufferBucket     // The last bucket in the chain.
        currentSP:           maybe [*] u8                  // The cursor inside `curBucket`.
        isAtEnd:             bool = true                   // Whether the cursor is at the very end.
        embeddedFirstBucket: ConcatBufferBucket            // Embedded header for storage supplied by the caller.
        usesEmbeddedBucket:  bool                          // The first bucket header lives inside this value.
    }
}

// Iterates a borrowed concatenation buffer from its last bucket to its first.
#[Swag.Opaque]
struct ReversedConcatBuffer
{
    source: *const ConcatBuffer
}

impl ReversedConcatBuffer
{
    // Visits borrowed buckets from the last bucket to the first.
    #[Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(bucket))
    {
        if not .source.firstBucket
        {
            return
        }

        let firstBucket = unwrap .source.firstBucket
        var tail        = .source.lastBucket!.next
        scope(Up)
        while tail != firstBucket
        {
            var bucket = firstBucket
            while bucket.next != tail
            {
                bucket = unwrap bucket.next
            }

            scope(Down)
            {
                #inject(stmt, bucket = bucket, break = break to Up, continue = break to Down)
            }

            tail = bucket
        }
    }
}

impl ConcatBuffer
{
    // Returns the total number of bytes in the buffer.
    mtd const opCount()->u64 => .count()

    // Returns whether both buffers hold the same bytes, however their buckets split them.
    //
    // The cursor, the allocator and the retained storage do not count.
    mtd const opEquals(other: ConcatBuffer)->bool
    {
        var remain = .count()
        if remain != other.count()
        {
            return false
        }

        var left  = .firstBucket
        var right = other.firstBucket
        var leftOffset, rightOffset = 0_u64
        while remain
        {
            let leftBucket  = unwrap left
            let rightBucket = unwrap right
            let length      = Math.min(leftBucket.count - leftOffset, rightBucket.count - rightOffset)
            if length and Memory.compare(unwrap leftBucket.data + leftOffset, unwrap rightBucket.data + rightOffset, length) != 0
            {
                return false
            }

            remain      -= length
            leftOffset  += length
            rightOffset += length
            if leftOffset == leftBucket.count
            {
                left       = leftBucket.next
                leftOffset = 0
            }

            if rightOffset == rightBucket.count
            {
                right       = rightBucket.next
                rightOffset = 0
            }
        }

        return true
    }

    // Ensures all allocated memory is freed when the buffer goes out of scope.
    mtd opDrop()
        where never writes
    {
        .release()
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

    // Visits the active buckets from the first to the last, binding `bucket` to each bucket's address.
    //
    // Spare buckets retained past the last one by [[clear]] or [[truncate]] are not visited.
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(bucket))
    {
        if not .firstBucket
        {
            return
        }

        let lastBucket = unwrap .lastBucket
        var b = .firstBucket
        scope(Up)
        while b != lastBucket.next
        {
            let bucket = unwrap b
            scope(Down)
            {
                #inject(stmt, bucket = bucket, break = break to Up, continue = break to Down)
            }

            b = bucket.next
        }
    }

    // Returns an immutable zero-allocation view that traverses buckets from last to first.
    mtd const reversed()->ReversedConcatBuffer => {source: me}

    // Returns the total number of bytes currently stored in the buffer.
    mtd const count()->u64 => .lastBucket ? .lastBucket.countBefore + .lastBucket.count : 0

    // Ensures the last bucket has room for `numBytes` more bytes, reusing a retained bucket or allocating one.
    //
    // If allocation fails, the existing buckets and cursor remain unchanged.
    mtd grow(numBytes: u64)
    {
        Swag.assert(.isAtEnd)

        if .lastBucket
        {
            let lastBucket = .lastBucket
            let currentSP  = unwrap .currentSP
            let data       = unwrap lastBucket.data

            // Enough room in the last bucket
            let seek = cast(u64, (currentSP - data))
            if numBytes <= lastBucket.size - seek
            {
                return
            }

            // Reuse a bucket retained by clear() or truncate() when it is large enough.
            if lastBucket.next and numBytes <= lastBucket.next.size
            {
                let nextBucket = lastBucket.next
                nextBucket.countBefore = lastBucket.countBefore + lastBucket.count
                nextBucket.count       = 0

                .curBucket, .lastBucket = nextBucket
                .currentSP = nextBucket.data
                return
            }
        }

        // Need to allocate a new bucket
        if not .allocator
        {
            .allocator = Swag.getContext().allocator
        }

        // The data comes first: when it cannot be allocated, nothing has changed yet.
        let bsize     = Math.max(.granularity, numBytes)
        let data      = Memory.alloc(bsize, .allocator)
        let newBucket = Memory.new!{ConcatBufferBucket}(.allocator)
        newBucket.data        = data
        newBucket.size        = bsize
        newBucket.countBefore = .count()

        if .lastBucket
        {
            let lastBucket = .lastBucket
            newBucket.next  = lastBucket.next
            lastBucket.next = newBucket
        }
        else
        {
            .firstBucket = newBucket
        }

        .curBucket, .lastBucket = newBucket
        .currentSP = newBucket.data
    }

    // Selects the allocator used for the buffer's storage.
    //
    // The buffer must not have allocated any bucket yet.
    mtd setAllocator(alloc: Swag.IAllocator)
        where .allocator keeps alloc
    {
        Swag.assert(.firstBucket == null, "buffer is not empty")
        .allocator = alloc
    }

    // Sets the minimum size, in bytes, of the buckets allocated from now on.
    //
    // `size` must be at least 4.
    mtd setBucketSize(size: u64)
    {
        Swag.assert(size >= 4)
        .granularity = size
    }

    // Frees all memory associated with the buffer, including all buckets.
    //
    // Leaves an empty, reusable buffer with the same allocator and bucket size.
    // Every borrowed bucket, position, and byte pointer is invalidated. Repeated calls are safe.
    mtd release()
        where ends .firstBucket
    {
        if not .firstBucket
        {
            return
        }

        var ptr = .firstBucket
        while ptr
        {
            let bucket  = ptr
            let nextPtr = bucket.next
            Memory.free(bucket.data, bucket.size, .allocator)
            if bucket != ref .embeddedFirstBucket
            {
                Memory.free(bucket, #sizeof(ConcatBufferBucket), .allocator)
            }

            ptr = nextPtr
        }

        let allocator   = .allocator
        let granularity = .granularity
        Swag.init(me, 1)
        .allocator   = allocator
        .granularity = granularity
    }

    // Empties the buffer while keeping its buckets for reuse.
    //
    // Every borrowed position and byte pointer is invalidated.
    mtd clear()
    {
        if not .firstBucket
        {
            return
        }

        let firstBucket = .firstBucket
        .curBucket, .lastBucket = firstBucket
        .currentSP = firstBucket.data
        firstBucket.countBefore, firstBucket.count = 0
        .isAtEnd   = true
    }

    // Writes the bytes of the native value `val` at the cursor, overwriting or extending the buffer as needed.
    mtd addNative!{T}(val: T)
        where ends .firstBucket
    {
        if not .isAtEnd
        {
            let curBucket = unwrap .curBucket
            let currentSP = unwrap .currentSP
            let data      = unwrap curBucket.data

            // A value that does not fit in the current bucket is split with the next one.
            if #sizeof(T) > curBucket.count or
               currentSP > data + curBucket.count - #sizeof(T)
            {
                var v = val
                .addBytes(Swag.makeSlice(cast([*] u8, ref v), #sizeof(T)), false)
                return
            }

            Memory.copy(currentSP, ref val, #sizeof(T))
            .currentSP += #sizeof(T)
            .setIsAtEnd()
        }
        else
        {
            .grow(#sizeof(T))
            let curBucket = unwrap .curBucket
            let currentSP = unwrap .currentSP
            Memory.copy(currentSP, ref val, #sizeof(T))
            .currentSP      += #sizeof(T)
            curBucket.count += #sizeof(T)
        }
    }

    // Writes the integer `val` at the cursor in little-endian byte order.
    //
    // Use this instead of [[addNative]] for a persisted or transmitted format, so the bytes do
    // not depend on the architecture that produced them.
    #[Swag.Inline]
    mtd addLittleEndian!{T}(val: T)
        where ends .firstBucket
    {
        .addNative(Math.nativeToLittleEndian(val))
    }

    // Writes the integer `val` at the cursor in big-endian byte order.
    #[Swag.Inline]
    mtd addBigEndian!{T}(val: T)
        where ends .firstBucket
    {
        .addNative(Math.nativeToBigEndian(val))
    }

    // Writes the raw bytes of the struct `val` contiguously at the cursor, like [[addBytes]].
    #[Swag.Inline]
    mtd addStruct!{T}(val: T)
        where ends .firstBucket
    {
        .addBytes(Swag.makeSlice(cast([*] const u8, ref val), #sizeof(T)))
    }

    // Writes `bytes` at the cursor, overwriting existing bytes and extending the buffer as needed.
    //
    // A contiguous write occupies one bucket; crossing existing buckets merges the buffer and
    // invalidates its borrowed positions and pointers. With `contiguous` false, bytes may span
    // buckets. Input borrowed from this buffer is copied before an overwrite can invalidate it.
    mtd addBytes(bytes: maybe [..] const u8, contiguous = true)
        where ends .firstBucket
    {
        var num = bytes.count
        if not num
        {
            return
        }

        Swag.assert(num <= Swag.U64.Max - offsetOf(.position()))

        // Appending preserves existing bytes. Overwriting may change or release the source.
        if not .isAtEnd
        {
            for bucket in me
            {
                if bytes.buffer >= bucket.data and bytes.buffer < bucket.data + bucket.count
                {
                    var copy: Array!{u8}
                    copy.allocator = .allocator
                    copy.add(bytes)
                    .addBytes(copy.toSlice(), contiguous)
                    return
                }
            }
        }

        var slicePtr = bytes!.buffer
        if contiguous
        {
            Slice.copy(.reserveInPlace(num), bytes)
            return
        }

        if not .lastBucket
        {
            .grow(1)
        }

        while num
        {
            let bucket    = unwrap .curBucket
            let offset    = cast(u64, (.currentSP - bucket.data))
            let available = (.isAtEnd ? bucket.size : bucket.count) - offset
            let chunk     = Math.min(num, available)
            Memory.copy(unwrap .currentSP, slicePtr, chunk)
            if .isAtEnd
            {
                bucket.count += chunk
            }

            .currentSP, slicePtr += chunk
            num -= chunk
            .setIsAtEnd()
            if not num
            {
                return
            }

            if .isAtEnd
            {
                .grow(Math.max(.granularity, 1_u64))
            }
            else
            {
                .curBucket = unwrap bucket.next
                .currentSP = .curBucket.data
            }
        }
    }

    // Returns the absolute byte offset represented by `position`.
    func offsetOf(position: ConcatBufferPosition)->u64
    {
        if not position.bucket
        {
            return 0
        }

        let bucket         = position.bucket
        let offsetInBucket = cast(u64, (position.pointer - bucket.data))
        return bucket.countBefore + offsetInBucket
    }

    // Returns the current write position, including after restoring an earlier position.
    mtd const position()->ConcatBufferPosition
    {
        var result: #returntype
        result.bucket  = .curBucket
        result.pointer = .currentSP
        return result
    }

    // Reserves `count` contiguous bytes at the cursor and returns them for writing.
    //
    // The cursor moves past the reserved bytes, so the caller fills them in place and keeps
    // appending afterwards. Existing bytes outside the reservation are preserved. Crossing an
    // existing bucket boundary merges the buffer and invalidates earlier borrowed positions and
    // slices. A zero-byte reservation does not move the cursor but may allocate on an empty buffer.
    mtd reserveInPlace(count: u64)->[..] u8
        where ends .firstBucket
    {
        if .isAtEnd
        {
            Swag.assert(count <= Swag.U64.Max - .count())
            if count or not .lastBucket
            {
                .grow(Math.max(count, 1_u64))
            }

            let result = unwrap .currentSP
            let bucket = unwrap .lastBucket
            .currentSP   += count
            bucket.count += count
            return Swag.makeSlice(result, count)
        }

        let bucket = unwrap .curBucket
        let offset = cast(u64, (.currentSP - bucket.data))
        if count <= bucket.count - offset or
           (.curBucket == .lastBucket and count <= bucket.size - offset)
        {
            let result = unwrap .currentSP
            .currentSP   += count
            bucket.count = Math.max(bucket.count, offset + count)
            .setIsAtEnd()
            return Swag.makeSlice(result, count)
        }

        let position = offsetOf(.position())
        Swag.assert(count <= Swag.U64.Max - position)
        let end = position + count
        .rebuildLinear(Math.max(.count(), end))
        let firstBucket = unwrap .firstBucket
        let result      = unwrap firstBucket.data + position
        firstBucket.count = Math.max(firstBucket.count, end)
        .currentSP        = result + count
        .setIsAtEnd()
        return Swag.makeSlice(result, count)
    }

    // Replaces the bytes of the buffer that start at `offset`, which must all be written already.
    //
    // The cursor does not move and the buckets stay in place, so a table or a size that is only known at the end can be stored
    // where it belongs. A range outside the written bytes panics.
    mtd overwrite(offset: u64, bytes: [..] const u8)
    {
        let total = .count()
        Swag.assert(offset <= total and bytes.count <= total - offset, "the bytes to replace are not all written")

        var written: u64
        var bucket = .firstBucket
        while bucket and written < bytes.count
        {
            // `written` moves forward only once the bucket of the first byte is found.
            let at = offset + written - bucket.countBefore
            if at < bucket.count
            {
                let count = Math.min(bucket.count - at, bytes.count - written)
                Slice.copy(Swag.makeSlice(unwrap bucket.data, bucket.count)[at until at + count], bytes[written until written + count])
                written += count
            }

            bucket = bucket.next
        }
    }

    // Advances the cursor by `num` bytes, growing the buffer when needed.
    mtd advance(num: u64)
    {
        if not num
        {
            return
        }

        var total = num

        while not .isAtEnd
        {
            let curBucket = unwrap .curBucket
            let seek      = cast(u64, (.currentSP - curBucket.data))
            let available = curBucket.count - seek
            if total <= available
            {
                .currentSP += total
                .setIsAtEnd()
                return
            }

            total -= available
            if curBucket == .lastBucket
            {
                .currentSP = curBucket.data + curBucket.count
                .isAtEnd   = true
                break
            }

            .curBucket = unwrap curBucket.next
            .currentSP = .curBucket.data
        }

        .grow(total)
        let curBucket = unwrap .curBucket
        .currentSP      += total
        curBucket.count += total
    }

    #[Swag.Inline]
    private mtd setIsAtEnd()
    {
        let lastBucket = unwrap .lastBucket
        .isAtEnd = .curBucket == .lastBucket and .currentSP == lastBucket.data + lastBucket.count
    }

    // Restores a position borrowed from this buffer; a default position selects its beginning.
    mtd setPosition(position: ConcatBufferPosition)
        where .curBucket keeps position
        where .currentSP keeps position
    {
        if not position.bucket
        {
            if not .firstBucket
            {
                return
            }

            let firstBucket = .firstBucket
            .curBucket = firstBucket
            .currentSP = firstBucket.data
        }
        else
        {
            .curBucket = position.bucket
            .currentSP = position.pointer
        }

        .setIsAtEnd()
    }

    // Truncates at a borrowed position; a default position clears the buffer and retains storage.
    mtd truncate(position: ConcatBufferPosition)
        where .curBucket keeps position
        where .currentSP keeps position
        where .lastBucket keeps position
    {
        if not position.bucket
        {
            .clear()
        }
        else
        {
            let bucket = position.bucket
            .curBucket, .lastBucket = bucket
            .currentSP   = position.pointer
            bucket.count = cast(u64, (position.pointer - bucket.data))
            .isAtEnd     = true
        }
    }

    // Returns the content as a mutable slice when the buffer is linear, or null otherwise.
    //
    // A buffer is linear when a single bucket holds its content. Returns null when no bucket has
    // been allocated or when several buckets hold content. The slice borrows the buffer. See
    // [[makeLinear]].
    mtd toSlice()->maybe [..] u8
    {
        if not .firstBucket or .lastBucket != .firstBucket
        {
            return null
        }

        let firstBucket = .firstBucket
        return Swag.makeSlice(firstBucket.data, firstBucket.count)
    }

    // Returns the content as an immutable slice when the buffer is linear, or null otherwise.
    mtd const toSlice()->maybe [..] const u8
    {
        if not .firstBucket or .lastBucket != .firstBucket
        {
            return null
        }

        let firstBucket = .firstBucket
        return Swag.makeSlice(cast(maybe [*] const u8, firstBucket.data), firstBucket.count)
    }

    // Initializes the buffer by taking ownership of the storage of `data` as its first bucket.
    //
    // The slice supplies capacity, not content: the buffer starts empty. Its storage must be
    // releasable through the selected allocator, which is captured from the context when unset.
    // The bucket header remains embedded; moving the buffer invalidates positions in that header.
    mtd setFirstBucket(data: [..] u8)
        where .currentSP keeps data
        where .embeddedFirstBucket.data keeps data
    {
        Swag.assert(.firstBucket == null)
        if not .allocator
        {
            .allocator = Swag.getContext().allocator
        }

        Swag.init(ref .embeddedFirstBucket, 1)
        .embeddedFirstBucket.data = data.buffer
        .embeddedFirstBucket.size = data.count
        .usesEmbeddedBucket       = true
        .firstBucket, .lastBucket, .curBucket = ref .embeddedFirstBucket
        .currentSP = .embeddedFirstBucket.data
    }

    // Converts the buffer to a [[Core.String]] by copying its content.
    //
    // The buffer remains valid after this call.
    // See [[Core.ConcatBuffer.moveToString]] to reuse linear storage when possible.
    mtd const toString(alloc: maybe Swag.IAllocator = null)->String
    {
        var result: #returntype
        if not .firstBucket
        {
            return result
        }

        result.allocator = alloc
        result.reserve(.count() + 1)

        for bucket in me
        {
            result.append(Swag.makeString(bucket.data, bucket.count))
        }

        return result
    }

    // Copies all content into one independently owned byte array using `alloc`.
    //
    // A null allocator selects the current context allocator. The buffer's buckets, cursor,
    // and borrowed positions remain unchanged. An empty result allocates no storage.
    mtd const toArray(alloc: maybe Swag.IAllocator = null)->Array!{u8}
    {
        var result: #returntype
        result.allocator = alloc
        result.reserve(.count())
        for bucket in me
        {
            result.add(Swag.makeSlice(bucket.data, bucket.count))
        }

        return result
    }

    private mtd takeLinearStorage()->{ data: [*] u8, count: u64, capacity: u64 }
    {
        // Only the storage of a linear buffer can be taken whole.
        Swag.assert(.lastBucket == .firstBucket)

        let firstBucket = unwrap .firstBucket
        let data        = unwrap firstBucket.data
        let count       = firstBucket.count
        let capacity    = firstBucket.size

        // Transfer the bytes, then release the header and any buckets retained by clear().
        firstBucket.data = null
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
        with var result: #returntype
        {
            .allocator = me.allocator
            .buffer    = storage.data
            .capacity  = storage.capacity
            .length    = storage.count

            // String identifies inline storage by capacity and requires a trailing zero.
            .grow(Math.max(storage.count + 1, StringSmallSize + 1))
            .storage()[.length] = 0
        }

        return result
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
        return {allocator: target, buffer: storage.data, count: storage.count, capacity: storage.capacity}
    }

    // Merges all buckets into one contiguous bucket.
    //
    // Merging invalidates all borrowed buckets, positions, and pointers and moves the cursor
    // to the end. An already linear or unallocated buffer is unchanged.
    mtd makeLinear()
        where ends .firstBucket
    {
        // Already linear (and only one single bucket)
        if .lastBucket == .firstBucket
        {
            return
        }

        let total = .count()
        if not total
        {
            .release()
            return
        }

        .rebuildLinear(total)
    }

    private mtd rebuildLinear(capacity: u64)
    {
        let total = .count()
        Swag.assert(capacity >= total)
        let newData = cast([*] u8, Memory.alloc(capacity, .allocator))

        // Copy the active bytes before releasing any bucket.
        var destination = newData
        for bucket in me where bucket.count
        {
            Memory.copy(destination, unwrap bucket.data, bucket.count)
            destination += bucket.count
        }

        Swag.assert(destination == newData + total)
        .release()

        // Install the contiguous storage as the sole active bucket.
        .firstBucket            = Memory.new!{ConcatBufferBucket}(.allocator)
        .firstBucket.data       = newData
        .firstBucket.size       = capacity
        .firstBucket.count      = total
        .curBucket, .lastBucket = .firstBucket
        .currentSP              = .firstBucket.data + .firstBucket.count
        .isAtEnd                = true
    }
}
