#global private

using Swag

struct RejectConcatBucketDataAllocator
{
    #[Swag.Align(16)]
    headers: [512] u8
    #[Swag.Align(16)]
    data:         [16] u8
    headerCount:  u32
    dataCount:    u32
    freedHeaders: u32
}

struct ConcatBufferHeaderFailureAllocator
{
    backing:         Swag.IAllocator
    allocationCount: u32
    successfulCount: u32
    failAt:          u32
    freeCount:       u32
}

impl Swag.IAllocator for ConcatBufferHeaderFailureAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest)
    {
        .allocationCount += 1
        if .allocationCount == .failAt
        {
            request.address = null
            return
        }

        .successfulCount += 1
        .backing.alloc(request)
    }

    mtd impl realloc(request: *Swag.AllocatorRequest)
    {
        let isNew = not request.address
        .backing.realloc(request)
        if isNew and request.address
        {
            .successfulCount += 1
        }
    }

    mtd impl free(request: *Swag.AllocatorRequest)
    {
        .freeCount += 1
        .backing.free(request)
    }
}

impl Swag.IAllocator for RejectConcatBucketDataAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest)
    {
        if request.size == #sizeof(ConcatBufferBucket)
        {
            request.address = ref .headers[cast(u64, .headerCount) * #sizeof(ConcatBufferBucket)]
            .headerCount    += 1
        }
        else if request.size == 4
        {
            .dataCount += 1
            if .dataCount == 1
            {
                request.address = ref .data[0]
            }
            else
            {
                request.address = null
            }
        }
        else
        {
            request.address = null
        }
    }

    mtd impl realloc(request: *Swag.AllocatorRequest) { request.address = null }

    mtd impl free(request: *Swag.AllocatorRequest)
    {
        if request.size == #sizeof(ConcatBufferBucket)
        {
            .freedHeaders += 1
        }
    }
}

func buildConcatBuffer()->ConcatBuffer
{
    var result: #returntype
    result.setBucketSize(4)

    let first:  [3] u8 = [1, 2, 3]
    let second: [3] u8 = [4, 5, 6]
    let third:  [2] u8 = [7, 8]

    result.addBytes(first)
    result.addBytes(second)
    result.addBytes(third)
    return result
}

func frontBucketCount(buffer: ConcatBuffer)->u64
{
    for bucket in buffer
    {
        return bucket.count
    }

    return 0
}

func backBucketCount(buffer: ConcatBuffer)->u64
{
    for bucket in buffer.reversed()
    {
        return bucket.count
    }

    return 0
}

func inspectConcatBuffer(buffer: ConcatBuffer)->bool
{
    let bytes = unwrap buffer.toSlice()
    return buffer.count() == 3 and
           ConcatBuffer.offsetOf(buffer.position()) == 3 and
           Memory.compare(bytes.buffer, "abc".buffer, 3) == 0
}

#test
{
    var buffer: ConcatBuffer
    buffer.setBucketSize(4)
    buffer.addBytes("abcd")
    buffer.addBytes("efgh")
    buffer.setPosition({})
    buffer.advance(2)
    let saved = buffer.position()
    let bytes = buffer.toArray()
    Swag.require(bytes.count == 8)
    Swag.require(Memory.compare(bytes.storage(), "abcdefgh".buffer, 8) == 0)
    Swag.require(buffer.position().bucket == saved.bucket)
    Swag.require(buffer.position().offset == saved.offset)
    Swag.require(buffer.toSlice() == null)
    buffer.release()
    Swag.require(Memory.compare(bytes.storage(), "abcdefgh".buffer, 8) == 0)
}

// Failing the bucket header allocation frees the data allocated immediately before it.
#test
{
    let context   = Swag.getContext()
    var allocator = ConcatBufferHeaderFailureAllocator{backing: unwrap context.allocator, failAt: 2}
    scope
    {
        var buffer: ConcatBuffer
        buffer.setAllocator(ref allocator)
        buffer.setBucketSize(4)

        let failed = Swag.catchPanic(func|ref buffer|() { buffer.addBytes("a") })
        Swag.require(failed.raised and buffer.count() == 0 and buffer.position().bucket == null)
        Swag.require(allocator.allocationCount == 2 and allocator.freeCount == 1)

        allocator.failAt = 0
        buffer.addBytes("retry")
        Swag.require(buffer.toString() == "retry")
    }

    Swag.require(allocator.successfulCount == allocator.freeCount)
}

#test
{
    var allocator: Swag.Allocator
    allocator.setup()
    allocator.configure(false, false, false, false, false)
    let backing: Swag.IAllocator = ref allocator
    var buffer:  ConcatBuffer
    scope
    {
        let empty = buffer.toArray(backing)
        Swag.require(empty.isEmpty() and allocator.stats().countAlloc == 0)
        buffer.setBucketSize(4)
        buffer.addBytes("first")
        buffer.addBytes("second")
        let bytes = buffer.toArray(backing)
        Swag.require(bytes.allocator == backing)
        Swag.require(bytes.count == 11 and allocator.stats().countAlloc == 1)
    }

    Swag.require(allocator.stats().countAlloc == 0)
}

#test
{
    var buffer: ConcatBuffer
    buffer.addBytes("abc")
    Swag.require(inspectConcatBuffer(buffer))
}

// A failed bucket allocation leaves the existing buffer and cursor usable.
#test
{
    var allocator: RejectConcatBucketDataAllocator
    var buffer:    ConcatBuffer
    buffer.setAllocator(ref allocator)
    buffer.setBucketSize(4)
    buffer.addBytes("abcd")
    let position = buffer.position()

    let failed = Swag.catchPanic(func|ref buffer|() { buffer.addBytes("e") })
    Swag.require(failed.raised and
                 failed.message() == "Memory.alloc cannot allocate memory: requested size 4 bytes, alignment 0 bytes")
    Swag.require(allocator.headerCount == 1 and allocator.freedHeaders == 0)
    Swag.require(buffer.count() == 4 and
                 buffer.position().bucket == position.bucket and
                 buffer.position().offset == position.offset)

    let retryFailed = Swag.catchPanic(func|ref buffer|() { buffer.addBytes("f") })
    Swag.require(retryFailed.raised)
    Swag.require(buffer.count() == 4 and
                 buffer.position().bucket == position.bucket and
                 buffer.position().offset == position.offset and
                 allocator.data[4] == 0 and
                 Memory.compare(allocator.data.buffer, "abcd".buffer, 4) == 0)
}

#test
{
    var source: ConcatBuffer
    source.setBucketSize(4)
    source.setFirstBucket(Swag.makeSlice(cast([*] u8, Memory.alloc(4)), 4))
    source.addBytes("abcd")
    source.addBytes("efgh")
    source.setPosition({})
    source.advance(2)
    var moved = #move source
    moved.addNative('X'_u8)
    Swag.require(moved.toString() == "abXdefgh")
    moved.setPosition({})
    moved.advance(8)
    moved.addBytes("ij")
    Swag.require(moved.toString() == "abXdefghij")
}

#test
{
    let buffer = buildConcatBuffer()

    var forwardCode: u64 = 0
    for bucket in buffer
    {
        forwardCode = forwardCode * 10 + bucket.count
    }

    var reverseCode: u64 = 0
    for bucket in buffer.reversed()
    {
        reverseCode = reverseCode * 10 + bucket.count
    }

    Swag.require(forwardCode == 332)
    Swag.require(reverseCode == 233)
}

#test
{
    let buffer = buildConcatBuffer()

    Swag.require(frontBucketCount(buffer) == 3)
    Swag.require(backBucketCount(buffer) == 2)
}

#test
{
    let storage = cast([*] u8, Memory.alloc(8))
    var buffer: ConcatBuffer
    buffer.setFirstBucket(Swag.makeSlice(storage, 8))
    buffer.addBytes(cast([..] const u8, "abc"))

    let text = buffer.moveToString()
    storage[0] = 'z'_u8
    Swag.require(text.toString() == "abc")
}

#test
{
    var buffer = buildConcatBuffer()
    buffer.release()
    Swag.require(buffer.count() == 0)
    Swag.require(buffer.position().bucket == null)
    buffer.release()
    buffer.addBytes("reused")
    Swag.require(buffer.toString() == "reused")
    Swag.require(buffer.granularity == 4)
}

#test
{
    var buffer: ConcatBuffer
    Swag.require(buffer.toSlice() == null)
    Swag.require(buffer.moveToString().isEmpty())
    buffer.addBytes("after empty extraction")
    Swag.require(buffer.toString() == "after empty extraction")
}

#test
{
    var buffer: ConcatBuffer
    buffer.addBytes("owned")
    let text = buffer.moveToString()
    Swag.require(text == "owned")
    Swag.require(buffer.count() == 0)
    Swag.require(buffer.position().bucket == null)
    buffer.addBytes("new storage")
    Swag.require(buffer.toString() == "new storage")
    Swag.require(text == "owned")
}

// A linear active buffer can still own unused buckets retained by clear().
#test
{
    var allocator: Swag.Allocator
    allocator.setup()
    allocator.configure(false, false, false, false, false)
    let backing: Swag.IAllocator = ref allocator
    scope
    {
        var buffer: ConcatBuffer
        buffer.allocator = backing
        buffer.setBucketSize(4)
        buffer.addBytes("first")
        buffer.addBytes("second")
        buffer.addBytes("third")
        buffer.clear()
        buffer.addBytes("kept")

        let text = buffer.moveToString()
        Swag.require(text == "kept")
        Swag.require(allocator.stats().countAlloc == 1)
        Swag.require(buffer.allocator == backing)
        buffer.release()
    }

    Swag.require(allocator.stats().countAlloc == 0)
}

#test
{
    var buffer: ConcatBuffer
    buffer.setBucketSize(4)
    buffer.addBytes("ab")
    let saved = buffer.position()
    buffer.addBytes("cd")
    buffer.addBytes("efgh")
    buffer.setPosition(saved)

    let restored = buffer.position()
    Swag.require(restored.bucket == saved.bucket)
    Swag.require(restored.offset == saved.offset)
    Swag.require(ConcatBuffer.offsetOf(restored) == 2)
    buffer.addNative('X'_u8)
    Swag.require(ConcatBuffer.offsetOf(buffer.position()) == 3)
    Swag.require(buffer.toString() == "abXdefgh")
}

#test
{
    var buffer: ConcatBuffer
    buffer.addNative(0xAA_u8)
    let value = 0x12345678_u32
    let unalignedPosition = buffer.position()
    Swag.require((cast(u64, unwrap unalignedPosition.bucket!.data) + unalignedPosition.offset) % #alignof(u32) != 0)
    buffer.addNative(value)

    var expected: [5] u8
    expected[0] = 0xAA
    Memory.copy(ref expected[1], ref value, #sizeof(u32))
    let actual = unwrap buffer.toSlice()
    Swag.require(actual.count == expected.count and Memory.compare(actual.buffer, ref expected[0], expected.count) == 0)
}

#test
{
    var buffer: ConcatBuffer
    buffer.setBucketSize(4)
    let first = buffer.reserveInPlace(4)
    Slice.copy(first, "abcd")
    let second = buffer.reserveInPlace(8)
    Slice.copy(second, "efghijkl")
    Swag.require(buffer.count() == 12)
    Swag.require(buffer.toString() == "abcdefghijkl")
}

#test
{
    var buffer: ConcatBuffer
    buffer.setBucketSize(4)
    buffer.addBytes("ab")
    let saved = buffer.position()
    buffer.addBytes("cd")
    buffer.addBytes("efgh")
    buffer.setPosition(saved)
    let writable = buffer.reserveInPlace(8)
    Slice.copy(writable, "12345678")
    Swag.require(buffer.count() == 10)
    Swag.require(ConcatBuffer.offsetOf(buffer.position()) == 10)
    Swag.require(buffer.toString() == "ab12345678")
}

// A retained bucket is reusable capacity, never part of the logical input.
#test
{
    var buffer: ConcatBuffer
    buffer.setBucketSize(4)
    buffer.addBytes("abcd")
    buffer.addBytes("efgh")
    buffer.clear()
    buffer.addBytes("xy")
    buffer.setPosition({})
    buffer.addBytes("123456", false)
    Swag.require(buffer.count() == 6)
    Swag.require(buffer.toString() == "123456")
}

#test
{
    var buffer: ConcatBuffer
    buffer.setBucketSize(4)
    buffer.addBytes("abcd")
    buffer.addBytes("efgh")
    buffer.clear()
    buffer.addBytes("xy")
    buffer.setPosition({})
    buffer.advance(6)
    Swag.require(buffer.count() == 6)
    Swag.require(ConcatBuffer.offsetOf(buffer.position()) == 6)
    buffer.addBytes("z")
    Swag.require(buffer.count() == 7)
}

#test
{
    var buffer: ConcatBuffer
    buffer.setPosition({})
    buffer.truncate({})
    buffer.advance(0)
    Swag.require(buffer.count() == 0)
    buffer.addBytes("usable")
    Swag.require(buffer.toString() == "usable")
}

#test
{
    let storage = cast([*] u8, Memory.alloc(8))
    var source: ConcatBuffer
    source.setFirstBucket(Swag.makeSlice(storage, 8))
    source.addBytes("abc")
    var moved: ConcatBuffer
    moved = #move source
    Swag.require(source.count() == 0)
    Swag.require(moved.toString() == "abc")
    moved.addBytes("d")
    Swag.require(moved.toString() == "abcd")
}

#test
{
    let buffer = buildConcatBuffer()
    var visits = 0
    for bucket in buffer
    {
        visits += 1
        Swag.require(visits <= 3)
        if visits == 1
        {
            continue
        }

        Swag.require(bucket.count > 0)
    }

    Swag.require(visits == 3)
    visits = 0
    for bucket in buffer.reversed()
    {
        visits += 1
        Swag.require(visits <= 3)
        if visits == 1
        {
            continue
        }

        Swag.require(bucket.count > 0)
    }

    Swag.require(visits == 3)
}

#test
{
    var buffer: ConcatBuffer
    buffer.addBytes("a")
    buffer.setPosition({})
    buffer.addNative('b'_u8)
    buffer.addBytes("c")
    Swag.require(buffer.toString() == "bc")
}

// Linearizing combines multiple buckets and moves the write cursor to the end.
#test
{
    var buffer: ConcatBuffer
    buffer.setBucketSize(4)
    buffer.addBytes("abcd")
    buffer.addBytes("efgh")
    Swag.require(buffer.toSlice() == null)

    buffer.setPosition({})
    buffer.advance(2)
    buffer.makeLinear()

    let bytes = unwrap buffer.toSlice()
    Swag.require(bytes.count == 8)
    Swag.require(Memory.compare(bytes.buffer, "abcdefgh".buffer, 8) == 0)
    Swag.require(ConcatBuffer.offsetOf(buffer.position()) == 8)

    buffer.makeLinear()
    Swag.require(buffer.toSlice() != null and buffer.toString() == "abcdefgh")
}

#test
{
    var buffer: ConcatBuffer
    buffer.setBucketSize(4)
    buffer.addBytes("tiny")
    var text  = buffer.moveToString()
    var moved = #move text
    Swag.require(moved == "tiny")
    Swag.require(moved.storage()[moved.count] == 0)
    Swag.require(buffer.count() == 0)
    moved.append(" again")
    Swag.require(moved == "tiny again")
}

#test
{
    var buffer: ConcatBuffer
    buffer.setBucketSize(32)
    buffer.addBytes("0123456789abcdef0123456789abcdef")
    let text = buffer.moveToString()
    Swag.require(text == "0123456789abcdef0123456789abcdef")
    Swag.require(text.capacity > text.count)
    Swag.require(text.storage()[text.count] == 0)
}

#test
{
    var allocator: Swag.Allocator
    allocator.setup()
    allocator.configure(false, false, false, false, false)
    let backing: Swag.IAllocator = ref allocator
    var buffer:  ConcatBuffer
    scope
    {
        let context  = Swag.getContext()
        let original = context.allocator
        context.allocator = backing
        defer context.allocator = original
        buffer.setFirstBucket(Swag.makeSlice(cast([*] u8, Memory.alloc(8)), 8))
    }

    let captured = buffer.allocator == backing
    buffer.allocator = backing
    buffer.addBytes("owned")
    buffer.release()
    Swag.require(captured)
    Swag.require(allocator.stats().countAlloc == 0)
}

#test
{
    var buffer: ConcatBuffer
    buffer.setBucketSize(4)
    buffer.addBytes("abcd")
    buffer.addBytes("efgh")
    buffer.setPosition({})
    buffer.advance(2)
    buffer.addBytes("12345")
    Swag.require(buffer.toString() == "ab12345h")
    Swag.require(ConcatBuffer.offsetOf(buffer.position()) == 7)
    buffer.addNative('X'_u8)
    buffer.addBytes("!")
    Swag.require(buffer.toString() == "ab12345X!")
}

#test
{
    var buffer: ConcatBuffer
    buffer.setBucketSize(4)
    buffer.addBytes("abcd")
    let bytes = unwrap buffer.toSlice()
    buffer.addBytes("efgh")
    buffer.setPosition({})
    buffer.advance(2)
    #[Swag.Trusted("addBytes detects its own borrowed storage and copies it before overwriting or merging buckets")]
    {
        buffer.addBytes(bytes)
    }

    Swag.require(buffer.toString() == "ababcdgh")
}

#test
{
    var buffer: ConcatBuffer
    buffer.setBucketSize(4)
    buffer.addBytes("ab")
    let first = buffer.position().bucket
    buffer.setPosition({})
    buffer.advance(1)
    let bytes = buffer.reserveInPlace(3)
    Slice.copy(bytes, "xyz")
    Swag.require(buffer.position().bucket == first)
    Swag.require(buffer.toString() == "axyz")
    let saved = buffer.position()
    discard buffer.reserveInPlace(0)
    Swag.require(buffer.position().bucket == saved.bucket)
    Swag.require(buffer.position().offset == saved.offset)
}

// Moving a linear buffer keeps its allocation when the requested allocator matches.
#test
{
    var allocator: Swag.Allocator
    allocator.setup()
    allocator.configure(false, false, false, false, false)
    let backing: Swag.IAllocator = ref allocator
    scope
    {
        var source: ConcatBuffer
        source.setAllocator(backing)
        source.addBytes([1_u8, 2, 3])
        let original = unwrap source.toSlice()

        let copied = source.moveToArray()
        Swag.require(copied.storage() != original.buffer and copied.count == 3)
        Swag.require(source.count() == 3 and allocator.stats().countAlloc == 2)

        let moved = source.moveToArray(backing)
        Swag.require(moved.storage() == original.buffer and moved.count == 3 and moved[2] == 3)
        Swag.require(source.count() == 0 and allocator.stats().countAlloc == 1)
        #[Swag.Trusted("moveToArray transferred the old allocation; the empty source allocates independent storage")]
        {
            source.addNative(9_u8)
            Swag.require(moved[0] == 1 and source.count() == 1)
        }
    }

    Swag.require(allocator.stats().countAlloc == 0)

    var multiple = buildConcatBuffer()
    let copied   = multiple.moveToArray()
    Swag.require(copied.count == 8 and copied[7] == 8 and multiple.count() == 8)
}

#test
{
    // Both byte orders state the same bytes on every host, also across an overwrite.
    var buffer: ConcatBuffer
    buffer.addLittleEndian(0x1234_u16)
    buffer.addBigEndian(0x1234_u16)
    let middle = buffer.position()
    buffer.addLittleEndian(0x01020304_u32)
    buffer.addBigEndian(0x0102030405060708_u64)

    const Expected: [16] u8 = [0x34, 0x12, 0x12, 0x34, 4, 3, 2, 1, 1, 2, 3, 4, 5, 6, 7, 8]
    Swag.require(Slice.equals(unwrap buffer.toSlice(), Expected))

    buffer.setPosition(middle)
    buffer.addBigEndian(0x01020304_u32)
    Swag.require(buffer.count() == Expected.count)
    Swag.require(Slice.equals(buffer.toSlice()![4 until 8], Expected[8 until 12]))
}

#test
{
    // Bytes are replaced in place, inside a bucket and across two of them, and the cursor stays at the end.
    var buffer: ConcatBuffer
    buffer.granularity = 8
    var expected: Array!{u8}
    for value in 1_u8 to 40
    {
        buffer.addNative(value)
        expected.add(value)
    }

    var buckets: u64
    for _ in buffer
    {
        buckets += 1
    }

    Swag.require(buckets > 1)
    for offset in [0_u64, 5, 30, 37]
    {
        let bytes: [3] u8 = [100, 101, 102]
        buffer.overwrite(offset, bytes)
        Slice.copy(expected[offset until offset + 3], bytes)
        Swag.require(buffer.count() == 40)
        Swag.require(Slice.equals(buffer.toArray().toSlice(), expected.toSlice()))
    }

    var all: Array!{u8}
    all.resize(40)
    buffer.overwrite(0, all.toSlice())
    Swag.require(Slice.equals(buffer.toArray().toSlice(), all.toSlice()))

    // Nothing to replace is valid, also in an empty buffer and at the end.
    buffer.overwrite(40, [])
    var empty: ConcatBuffer
    empty.overwrite(0, [])

    buffer.addNative(9_u8)
    Swag.require(buffer.count() == 41 and buffer.toArray()[40] == 9)
}

// A position is looked for in the buckets of the buffer, the spare ones included, and one of another buffer panics.
#test
{
    var buffer, other: ConcatBuffer
    buffer.setBucketSize(4)
    buffer.addBytes("abcd")
    buffer.addBytes("efgh")
    let last = buffer.position()
    other.addBytes("other")
    let foreign = other.position()

    let moved = Swag.catchPanic(func|ref buffer, foreign|() { buffer.setPosition(foreign) })
    Swag.require(moved.raised)
    let truncated = Swag.catchPanic(func|ref buffer, foreign|() { buffer.truncate(foreign) })
    Swag.require(truncated.raised)
    Swag.require(buffer.toString() == "abcdefgh")
    Swag.require(buffer.position().bucket == last.bucket and buffer.position().offset == last.offset)

    // The written bytes of each bucket, without the room that is left.
    buffer.addBytes("ij")
    var text: String
    for bucket in buffer
    {
        text.append(cast(string, bucket.bytes()))
    }

    Swag.require(text.toString() == "abcdefghij")
}

// A position past the written bytes, or in a bucket that is only kept for reuse, is not in the buffer.
#test
{
    var buffer: ConcatBuffer
    buffer.setBucketSize(8)
    buffer.addBytes("abcd")
    let start = buffer.position()
    buffer.addBytes("efgh")
    let end = buffer.position()
    buffer.addBytes("next")
    let spare = buffer.position()

    buffer.truncate(start)
    for position in [end, spare]
    {
        let seek = Swag.catchPanic(func|ref buffer, position|() { buffer.setPosition(position) })
        Swag.require(seek.raised and seek.message() == "the position is not in this buffer")
        let truncated = Swag.catchPanic(func|ref buffer, position|() { buffer.truncate(position) })
        Swag.require(truncated.raised and truncated.message() == "the position is not in this buffer")
    }

    buffer.addBytes("!")
    Swag.require(buffer.toString() == "abcd!")
}

// Positions in the last bucket can be restored and truncated without losing offset validation.
#test
{
    var buffer: ConcatBuffer
    buffer.setBucketSize(4)
    buffer.addBytes("abcd")
    buffer.addBytes("ef")
    let saved = buffer.position()
    buffer.addBytes("gh")
    let end = buffer.position()
    Swag.require(saved.bucket == end.bucket and saved.offset < end.offset)

    buffer.setPosition(saved)
    buffer.addBytes("XY")
    Swag.require(buffer.toString() == "abcdefXY")
    buffer.setPosition({}) // Leave curBucket at the first bucket before truncating the last.
    buffer.truncate(saved)
    Swag.require(buffer.toString() == "abcdef")

    let invalid = Swag.catchPanic(func|ref buffer, end|() { buffer.setPosition(end) })
    Swag.require(invalid.raised and invalid.message() == "the position is not in this buffer")
    let invalidTruncate = Swag.catchPanic(func|ref buffer, end|() { buffer.truncate(end) })
    Swag.require(invalidTruncate.raised and invalidTruncate.message() == "the position is not in this buffer")
    buffer.addBytes("!")
    Swag.require(buffer.toString() == "abcdef!")
}
