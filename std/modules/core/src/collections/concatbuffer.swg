#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

// One memory block in the bucket chain of a [[Core.ConcatBuffer]].
struct ConcatBufferBucket
{
    public readonly
    {
        #[Swag.Owns]
        data: maybe [*] u8     // Pointer to the raw memory of the bucket.
        #[Swag.Owns]
        next:        maybe *ConcatBufferBucket     // Pointer to the next bucket in the chain.
        count:       u64       // Number of bytes used in this bucket.
        size:        u64       // Total allocated size of this bucket in bytes.
        countBefore: u64       // Total number of bytes in all preceding buckets.
    }
}

impl ConcatBufferBucket
{
    // Returns the bytes written in this bucket.
    //
    // The slice borrows the bucket: a call that releases or merges the buckets of the buffer ends it.
    mtd const bytes()->[..] const u8
        where result from .data
        where never writes => .storage()[until .count]

    // Returns the storage of this bucket, which does not own it any more.
    internal mtd takeStorage()->maybe [*] u8
        where result from .data
    {
        let data = .data
        .data = null
        return data
    }

    // Makes a bucket without content that takes over the block `data`, of `size` bytes.
    #[Swag.NeedsTrust("the block has 'size' bytes, and the allocator that frees it gave it")]
    internal func fromBlock(data: [*] u8, size: u64)->ConcatBufferBucket
        where ends data
    {
        var result: #returntype
        result.size = size
        #[Swag.Trusted("The caller answers for the block, which changes owner: 'ends data'")]
        {
            result.data = data
        }

        return result
    }

    // Returns all the bytes that this bucket has room for: the ones written, then the ones that nothing gave a value to.
    #[Swag.Inline]
    internal mtd const storage()->[..] u8
        where result from .data
        where never writes
    {
        #[Swag.Trusted("Only 'ConcatBuffer' writes the two fields, and always together")]
        {
            return Swag.makeSlice(.data, .size)
        }
    }
}

// A cursor position in a [[Core.ConcatBuffer]], made of a bucket and an offset inside it.
//
// A default position designates the beginning of the buffer.
struct ConcatBufferPosition
{
    public readonly
    {
        #[Swag.View]
        bucket: maybe *ConcatBufferBucket     // The bucket containing the position.
        offset: u64     // The number of bytes of the bucket before the position.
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
        firstBucket: maybe *ConcatBufferBucket             // The first bucket in the chain.
        #[Swag.View]
        curBucket: maybe *ConcatBufferBucket               // The bucket of the cursor, unless it is at the end: it is then in the last bucket.
        #[Swag.View]
        lastBucket:          maybe *ConcatBufferBucket     // The last bucket in the chain.
        cursor:              u64                           // The number of bytes of its bucket before the cursor.
        isAtEnd:             bool = true                   // Whether the cursor is at the very end.
        embeddedFirstBucket: ConcatBufferBucket            // Embedded header for storage supplied by the caller.
        usesEmbeddedBucket:  bool                          // The first bucket header lives inside this value.
    }
}

// Iterates a borrowed concatenation buffer from its last bucket to its first.
#[Swag.Opaque]
struct ReversedConcatBuffer
{
    #[Swag.View]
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
            if leftBucket.bytes()[leftOffset until leftOffset + length] != rightBucket.bytes()[rightOffset until rightOffset + length]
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
        where ends .firstBucket
        where never writes
    {
        .freeBuckets()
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

            // Enough room in the last bucket
            if numBytes <= lastBucket.size - .cursor
            {
                return
            }

            // Reuse a bucket retained by clear() or truncate() when it is large enough.
            if lastBucket.next and numBytes <= lastBucket.next.size
            {
                let nextBucket = lastBucket.next
                nextBucket.countBefore = lastBucket.countBefore + lastBucket.count
                nextBucket.count       = 0

                .lastBucket = nextBucket
                .cursor     = 0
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
        let data      = newBlock(bsize, .allocator)
        let allocator = .allocator
        var allocatedBucket: maybe *ConcatBufferBucket
        let failed    = Swag.catchPanic(func|ref allocatedBucket, allocator|()
        {
            allocatedBucket = Memory.new!{ConcatBufferBucket}(allocator)
        })
        if failed.raised
        {
            Memory.free(data.buffer, data.count, allocator)
            Swag.panic(failed.message(), #curlocation)
        }

        let newBucket = unwrap allocatedBucket
        newBucket.data        = data.buffer
        newBucket.size        = data.count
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

        .lastBucket = newBucket
        .cursor     = 0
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

        .freeBuckets()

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
        firstBucket.countBefore, firstBucket.count = 0
        .lastBucket = firstBucket
        .cursor     = 0

        .isAtEnd = true
    }

    // Writes the bytes of the native value `val` at the cursor, overwriting or extending the buffer as needed.
    mtd addNative!{T}(val: T)
        where ends .firstBucket
    {
        if .isAtEnd
        {
            .grow(#sizeof(T))
            let bucket = unwrap .lastBucket
            putNative(bucket, .cursor, ref val)
            .cursor      += #sizeof(T)
            bucket.count += #sizeof(T)
            return
        }

        // A value that does not fit in the current bucket is split with the next one.
        let bucket = unwrap .curBucket
        if #sizeof(T) > bucket.count - .cursor
        {
            .addBytes(nativeBytes(ref val), false)
            return
        }

        putNative(bucket, .cursor, ref val)
        .cursor += #sizeof(T)
        .setIsAtEnd()
    }

    // Returns the bytes of a value, in the byte order of the target.
    #[Swag.Inline]
    private func nativeBytes!{T}(value: *const T)->[..] const u8
        where result from value
        where never writes
    {
        #[Swag.Trusted("The value has this size, and any byte of it can be read")]
        {
            return Swag.makeSlice(cast([*] const u8, value), #sizeof(T))
        }
    }

    // Copies the bytes of a value to the offset `offset` of `bucket`, which has room for them.
    #[Swag.Inline]
    private func putNative!{T}(bucket: *ConcatBufferBucket, offset: u64, value: *const T)
    {
        let place = bucket.storage()[offset until offset + #sizeof(T)]
        #[Swag.Trusted("The slice has room for the bytes of the value")]
        {
            Memory.copy(place.buffer, value, #sizeof(T))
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
        .addBytes(nativeBytes(ref val))
    }

    // Writes `bytes` at the cursor, overwriting existing bytes and extending the buffer as needed.
    //
    // A contiguous write occupies one bucket; crossing existing buckets merges the buffer and
    // invalidates its borrowed positions and pointers. With `contiguous` false, bytes may span
    // buckets. Input borrowed from this buffer is copied before an overwrite can invalidate it.
    mtd addBytes(bytes: maybe [..] const u8, contiguous = true)
        where ends .firstBucket
    {
        if not bytes.count
        {
            return
        }

        let rest = unwrap bytes
        Swag.assert(rest.count <= Swag.U64.Max - offsetOf(.position()))

        // Appending preserves existing bytes. Overwriting may change or release the source.
        if not .isAtEnd and .shows(rest)
        {
            var copy: Array!{u8}
            copy.setAllocator(.allocator)
            copy.add(rest)
            .addBytes(copy.toSlice(), contiguous)
            return
        }

        if contiguous
        {
            Slice.copy(.reserveInPlace(rest.count), rest)
            return
        }

        .addParts(rest)
    }

    // Writes `bytes`, which are not bytes of this buffer that an overwrite can change, in as many buckets as it takes.
    #[Swag.Inline]
    private mtd addParts(bytes: [..] const u8)
        where ends .firstBucket
    {
        if not .lastBucket
        {
            .grow(1)
        }

        var rest = bytes
        while not .isAtEnd
        {
            let bucket = unwrap .curBucket
            let start  = .cursor
            let chunk  = Math.min(rest.count, bucket.count - start)
            Slice.copy(bucket.storage()[start until start + chunk], rest[until chunk])
            .cursor = start + chunk
            .setIsAtEnd()
            if chunk == rest.count
            {
                return
            }

            rest = rest[chunk to]
            if .isAtEnd
            {
                .grow(Math.max(.granularity, 1_u64))
            }
            else
            {
                .curBucket = unwrap bucket.next
                .cursor    = 0
            }
        }

        for
        {
            let bucket = unwrap .lastBucket
            let start  = .cursor
            let chunk  = Math.min(rest.count, bucket.size - start)
            Slice.copy(bucket.storage()[start until start + chunk], rest[until chunk])
            .cursor      = start + chunk
            bucket.count += chunk
            if chunk == rest.count
            {
                return
            }

            rest = rest[chunk to]
            .grow(Math.max(.granularity, 1_u64))
        }
    }

    // Returns whether `bytes` starts in the bytes of this buffer.
    private mtd const shows(bytes: [..] const u8)->bool
    {
        let address = cast(u64, bytes.buffer)
        for bucket in me
        {
            let start = cast(u64, bucket.data)
            if address >= start and address < start + bucket.count
            {
                return true
            }
        }

        return false
    }

    // Returns the absolute byte offset represented by `position`.
    func offsetOf(position: ConcatBufferPosition)->u64
    {
        return position.bucket ? position.bucket.countBefore + position.offset : 0
    }

    // Returns the current write position, including after restoring an earlier position.
    mtd const position()->ConcatBufferPosition
        where result from me
    {
        var result: #returntype
        result.bucket = .isAtEnd ? .lastBucket : .curBucket
        result.offset = .cursor
        return result
    }

    // Appends a contiguous reservation at the end, preserving the buckets already used.
    internal mtd reserveAtEnd(count: u64)->[..] u8
        where result from me
    {
        Swag.assert(.isAtEnd)
        Swag.assert(count <= Swag.U64.Max - .count())
        if count or not .lastBucket
        {
            .grow(Math.max(count, 1_u64))
        }

        let bucket = unwrap .lastBucket
        let start  = .cursor
        .cursor      += count
        bucket.count += count
        return bucket.storage()[start until start + count]
    }

    // Reserves `count` contiguous bytes at the cursor and returns them for writing.
    //
    // The cursor moves past the reserved bytes, so the caller fills them in place and keeps
    // appending afterwards. Existing bytes outside the reservation are preserved. Crossing an
    // existing bucket boundary merges the buffer and invalidates earlier borrowed positions and
    // slices. A zero-byte reservation does not move the cursor but may allocate on an empty buffer.
    mtd reserveInPlace(count: u64)->[..] u8
        where result from me
        where ends .firstBucket
    {
        if .isAtEnd
        {
            return .reserveAtEnd(count)
        }

        let bucket = unwrap .curBucket
        let start  = .cursor
        if count <= bucket.count - start or
           (.curBucket == .lastBucket and count <= bucket.size - start)
        {
            .cursor      += count
            bucket.count = Math.max(bucket.count, .cursor)
            .setIsAtEnd()
            return bucket.storage()[start until start + count]
        }

        let position = offsetOf(.position())
        Swag.assert(count <= Swag.U64.Max - position)
        let end = position + count
        .rebuildLinear(Math.max(.count(), end))
        let firstBucket = unwrap .firstBucket
        firstBucket.count = Math.max(firstBucket.count, end)
        .cursor = end
        .setIsAtEnd()
        return firstBucket.storage()[position until end]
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
                Slice.copy(bucket.storage()[at until at + count], bytes[written until written + count])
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
            let available = curBucket.count - .cursor
            if total <= available
            {
                .cursor += total
                .setIsAtEnd()
                return
            }

            total -= available
            if curBucket == .lastBucket
            {
                .cursor  = curBucket.count
                .isAtEnd = true
                break
            }

            .curBucket = unwrap curBucket.next
            .cursor    = 0
        }

        .grow(total)
        let lastBucket = unwrap .lastBucket
        .cursor += total
        lastBucket.count += total
    }

    #[Swag.Inline]
    private mtd setIsAtEnd()
    {
        let lastBucket = unwrap .lastBucket
        .isAtEnd = .curBucket == .lastBucket and .cursor == lastBucket.count
    }

    // Moves the cursor to `position`, and panics when no bucket of this buffer has it. With `isEnd`, its bucket becomes the last one.
    private mtd seek(position: ConcatBufferPosition, isEnd: bool)
    {
        // The buckets past the last one are only kept for reuse, and hold no position.
        let spare  = .lastBucket ? .lastBucket.next : null
        var bucket = .firstBucket
        while bucket != spare and bucket != position.bucket
        {
            bucket = bucket!.next
        }

        if not bucket or bucket == spare or position.offset > bucket.count
        {
            Swag.panic("the position is not in this buffer", #curlocation)
        }

        .curBucket = bucket
        .cursor    = position.offset
        if isEnd
        {
            .lastBucket  = bucket
            bucket.count = position.offset
        }
    }

    // Restores a position borrowed from this buffer; a default position selects its beginning.
    //
    // A position that is not in this buffer panics.
    mtd setPosition(position: ConcatBufferPosition)
    {
        if not position.bucket
        {
            if not .firstBucket
            {
                return
            }

            .curBucket = .firstBucket
            .cursor    = 0
        }
        else
        {
            .seek(position, isEnd: false)
        }

        .setIsAtEnd()
    }

    // Truncates at a borrowed position; a default position clears the buffer and retains storage.
    //
    // A position that is not in this buffer panics.
    mtd truncate(position: ConcatBufferPosition)
    {
        if not position.bucket
        {
            .clear()
        }
        else if position.bucket == .lastBucket
        {
            let bucket = unwrap .lastBucket
            if position.offset > bucket.count
            {
                Swag.panic("the position is not in this buffer", #curlocation)
            }

            // At the end, the cursor belongs to the last bucket, so curBucket is not used.
            .cursor      = position.offset
            bucket.count = position.offset
            .isAtEnd     = true
        }
        else
        {
            .seek(position, isEnd: true)
            .isAtEnd = true
        }
    }

    // Returns the content as a mutable slice when the buffer is linear, or null otherwise.
    //
    // A buffer is linear when a single bucket holds its content. Returns null when no bucket has
    // been allocated or when several buckets hold content. The slice borrows the buffer. See
    // [[makeLinear]].
    mtd toSlice()->maybe [..] u8
        where result from .firstBucket
        where never writes
    {
        if not .firstBucket or .lastBucket != .firstBucket
        {
            return null
        }

        let firstBucket = .firstBucket
        return firstBucket.storage()[until firstBucket.count]
    }

    // Returns the content as an immutable slice when the buffer is linear, or null otherwise.
    mtd const toSlice()->maybe [..] const u8
        where result from .firstBucket
        where never writes
    {
        if not .firstBucket or .lastBucket != .firstBucket
        {
            return null
        }

        let firstBucket = .firstBucket
        return firstBucket.bytes()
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

        result.setAllocator(alloc)
        result.reserve(.count() + 1)

        for bucket in me
        {
            result.append(cast(string, bucket.bytes()))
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
        result.setAllocator(alloc)
        result.reserve(.count())
        for bucket in me
        {
            result.add(bucket.bytes())
        }

        return result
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

    // Returns a new block of `size` bytes, that nothing gave a value to.
    private func newBlock(size: u64, allocator: maybe Swag.IAllocator)->[..] u8
        where result from nothing
    {
        let block = Memory.alloc(size, allocator)
        #[Swag.Trusted("The block has this size")]
        {
            return Swag.makeSlice(cast([*] u8, block), size)
        }
    }

    private mtd rebuildLinear(capacity: u64)
    {
        let total = .count()
        Swag.assert(capacity >= total)
        let newData = newBlock(capacity, .allocator)

        // Copy the active bytes before releasing any bucket.
        for bucket in me
        {
            Slice.copy(newData[bucket.countBefore until bucket.countBefore + bucket.count], bucket.bytes())
        }

        .release()

        // Install the contiguous storage as the sole active bucket.
        let bucket = Memory.new!{ConcatBufferBucket}(.allocator)
        bucket.data  = newData.buffer
        bucket.size  = capacity
        bucket.count = total
        .firstBucket = bucket
        .curBucket, .lastBucket = bucket
        .cursor      = total
        .isAtEnd     = true
    }
}
