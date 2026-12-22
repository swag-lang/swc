#global private

using Swag

func pushAllocatorAcceptsNull()->bool
{
    Memory.withAllocator(null)
    {
        return Swag.getContext().allocator == null
    }

    return false
}

var g_MemoryArrayDropCount: u32

struct MemoryArrayDropProbe
{
    value: s32
}

impl MemoryArrayDropProbe
{
    mtd opDrop()
    {
        g_MemoryArrayDropCount += 1
    }
}

#test
{
    var src: [4] u8 = [1, 2, 3, 4]
    var dst: [4] u8

    Memory.copy(dst.buffer, src.buffer, #sizeof(src))
    Swag.require(Slice.equals(dst, src))
    Swag.require(Memory.compare(dst.buffer, src.buffer, #sizeof(src)) == 0)

    Memory.set(dst.buffer, 0xAB, #sizeof(dst))
    let filled: [4] u8 = [0xAB, 0xAB, 0xAB, 0xAB]
    Swag.require(Slice.equals(dst, filled))

    Memory.clear(dst.buffer, #sizeof(dst))
    let zeroed: [4] u8 = [0, 0, 0, 0]
    Swag.require(Slice.equals(dst, zeroed))
    Swag.require(Memory.bytesEqual(ref dst, ref zeroed))
}

#test
{
    Swag.require(Memory.align(13, 8) == 16)
    Swag.require(Memory.align(16, 8) == 16)
    Swag.require(Memory.align(17, 4) == 20)
    Swag.require(Memory.align(13, 0) == #sizeof(*void) * 2)

    var buffer: [32] u8
    let misaligned = cast([*] u8, buffer.buffer) + 1
    Swag.require(cast(u64, misaligned) == cast(u64, buffer.buffer) + 1)
    let alignedValue = Memory.align(cast(u64, misaligned), 8)
    let aligned      = Memory.align(misaligned, 8)
    Swag.require(cast(u64, aligned) % 8 == 0)
    Swag.require(cast(u64, aligned) == alignedValue)
    Swag.require(cast(u64, aligned) >= cast(u64, misaligned))
}

#test
{
    Swag.require(Memory.align(Swag.U64.Max - 7, 8) == Swag.U64.Max - 7)
    let result = Swag.catchPanic(func||() { discard Memory.align(Swag.U64.Max, 8) })
    Swag.require(result.raised)
    Swag.require(result.message() == "aligned value exceeds addressable range")
}

#test
{
    let result = Swag.catchPanic(func||() { discard Memory.align(13, 3) })
    Swag.require(result.raised)
    Swag.require(result.message() == "alignment must be a power of two")
}

#test
{
    let count     = Swag.U64.Max / #sizeof(s32) + 1
    let allocated = Swag.catchPanic(func|count|() { discard Memory.new!{s32}(count) })
    Swag.require(allocated.raised)
    Swag.require(allocated.message() == "memory region size exceeds addressable range")

    let value = Memory.new!{s32}()
    defer Memory.delete(value)
    let released = Swag.catchPanic(func|value, count|() { Memory.delete(value, count) })
    Swag.require(released.raised)
    Swag.require(released.message() == "memory region size exceeds addressable range")
}

#test
{
    g_MemoryArrayDropCount = 0
    let values = Memory.new!{MemoryArrayDropProbe}(3)
    for index in 3
    {
        values[index].value = cast(s32, index)
    }

    Memory.delete(values, 3)
    Swag.require(g_MemoryArrayDropCount == 3)
}

#test
{
    Swag.require(Swag.getContext().allocator != null)
    Swag.require(pushAllocatorAcceptsNull())
    Swag.require(Swag.getContext().allocator != null)
}

// The temporary-allocator scope switches the context allocator and restores it afterward.
#test
{
    let originalAllocator      = Swag.getContext().allocator
    var usedTemporaryAllocator = false

    Memory.withTemporaryAllocator()
    {
        usedTemporaryAllocator = Swag.getContext().allocator != originalAllocator
    }

    Swag.require(usedTemporaryAllocator)
    Swag.require(Swag.getContext().allocator == originalAllocator)
}

#test
{
    let zeroSize = Swag.catchPanic(func||() { discard Memory.tempAlloc(0) })
    Swag.require(zeroSize.raised)

    let bytes = cast([*] u8, Memory.tempAlloc(4))
    bytes[0] = 0x5A
    Swag.require(bytes[0] == 0x5A)
    Memory.releaseTemporaryAllocations()
}

// Zero-byte operations still take valid addresses and leave their storage unchanged.
#test
{
    var source: [4] u8 = [1, 2, 3, 4]
    var target: [4] u8 = [5, 6, 7, 8]
    Memory.copy(target, source, 0)
    Memory.copyOverlapping(target, target, 0)
    Memory.set(target, 0xFF, 0)
    Memory.clear(target, 0)
    Swag.require(Memory.compare(target, source, 0) == 0)
    Swag.require(target == [5, 6, 7, 8])
}

#test
{
    var bytes: [6] u8 = [1, 2, 3, 4, 5, 6]
    Memory.copyOverlapping(bytes.buffer + 1, bytes.buffer, 5)
    Swag.require(bytes == [1, 1, 2, 3, 4, 5])

    bytes = [1, 2, 3, 4, 5, 6]
    Memory.copyOverlapping(bytes.buffer, bytes.buffer + 1, 5)
    Swag.require(bytes == [2, 3, 4, 5, 6, 6])
}

// Runtime-sized copies of every length up to 80, at unaligned source and target offsets, write
// exactly the bytes a byte-by-byte copy writes and nothing around them.
#test
{
    var source: [96] u8
    for i in source.count
    {
        source[i] = cast(u8, (i * 7 + 1) % 251)
    }

    for size in 81
    {
        for sourceOffset in 8
        {
            for targetOffset in 8
            {
                var target:   [96] u8
                var expected: [96] u8
                Memory.set(target, 0xEE, #sizeof(target))
                Memory.set(expected, 0xEE, #sizeof(expected))
                for i in size
                {
                    expected[targetOffset + i] = source[sourceOffset + i]
                }

                Memory.copy(ref target[targetOffset], ref source[sourceOffset], cast(u64, size))
                Swag.require(target == expected)
            }
        }
    }
}

// Runtime-sized overlapping copies of every length up to 80, shifted either way by up to 40
// bytes, match a copy staged through a separate buffer.
#test
{
    const SourceStart = 40
    for size in 81
    {
        for targetStart in 2 * SourceStart + 1
        {
            var bytes: [176] u8
            for i in bytes.count
            {
                bytes[i] = cast(u8, (i * 5 + 3) % 251)
            }

            var expected = bytes
            for i in size
            {
                expected[targetStart + i] = bytes[SourceStart + i]
            }

            Memory.copyOverlapping(ref bytes[targetStart], ref bytes[SourceStart], cast(u64, size))
            Swag.require(bytes == expected)
        }
    }
}

// Runtime-sized fills of every length up to 80, at unaligned offsets and with several values,
// write exactly the filled range and leave the guard bytes around it unchanged.
#test
{
    const Values: [4] u8 = [0x00, 0x01, 0x5A, 0xFF]
    for size in 81
    {
        for offset in 16
        {
            for value in Values
            {
                var bytes: [112] u8
                for i in bytes.count
                {
                    bytes[i] = cast(u8, (i * 3 + 7) % 251)
                }

                var expected = bytes
                for i in size
                {
                    expected[offset + i] = value
                }

                if value == 0
                {
                    Memory.clear(ref bytes[offset], cast(u64, size))
                }
                else
                {
                    Memory.set(ref bytes[offset], value, cast(u64, size))
                }

                Swag.require(bytes == expected)
            }
        }
    }
}

#test
{
    let left:  [3] u8 = [0x7F, 0xFF, 0x00]
    let right: [3] u8 = [0x80, 0x00, 0x00]
    Swag.require(Memory.compare(left.buffer, right.buffer, 1) < 0)
    Swag.require(Memory.compare(right.buffer, left.buffer, 1) > 0)

    let lower: [3] u8 = [0x12, 0x34, 0x56]
    let upper: [3] u8 = [0x12, 0x34, 0x57]
    Swag.require(Memory.compare(lower.buffer, upper.buffer, 0) == 0)
    Swag.require(Memory.compare(lower.buffer, upper.buffer, 1) == 0)
    Swag.require(Memory.compare(lower.buffer, upper.buffer, 2) == 0)
    Swag.require(Memory.compare(lower.buffer, upper.buffer, 3) < 0)
    Swag.require(Memory.compare(upper.buffer, lower.buffer, 3) > 0)
}

// Every runtime compare length and first differing byte uses unsigned lexicographic order.
#test
{
    var left:  [84] u8
    var right: [84] u8
    for index in left.count
    {
        left[index]  = 0x7F
        right[index] = 0x7F
    }

    for size in 81
    {
        let leftBytes  = left.buffer + 1
        let rightBytes = right.buffer + 1
        Swag.require(Memory.compare(leftBytes, rightBytes, cast(u64, size)) == 0)

        for index in size
        {
            rightBytes[index] = 0x80
            Swag.require(Memory.compare(leftBytes, rightBytes, cast(u64, size)) < 0)

            rightBytes[index] = 0x7F
            leftBytes[index]  = 0x80
            Swag.require(Memory.compare(leftBytes, rightBytes, cast(u64, size)) > 0)

            leftBytes[index] = 0x7F
        }
    }
}

struct ExclusiveAllocator {}

impl Swag.IAllocator for ExclusiveAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest) { request.address = null }
    mtd impl realloc(request: *Swag.AllocatorRequest) { request.address = null }
    mtd impl free(_: *Swag.AllocatorRequest) {}
}

// Workers share the runtime allocator, never one that a thread installed for itself.
#test
{
    let previous = Swag.getContext().allocator
    var runtime:   Swag.Allocator
    var exclusive: ExclusiveAllocator
    Memory.withAllocator(runtime)
    {
        Swag.require(Memory.workerAllocator() != null)
    }

    Memory.withAllocator(exclusive)
    {
        Swag.require(Memory.workerAllocator() == null)
    }

    Memory.withAllocator(null)
    {
        Swag.require(Memory.workerAllocator() == null)
    }

    Swag.require(Swag.getContext().allocator == previous)
}

func failWith(allocator: maybe Swag.IAllocator) fail
{
    Memory.withAllocator(allocator)
    {
        fail Errors.InvalidFormatError{"inside"}
    }
}

func failWithTemporary() fail
{
    Memory.withTemporaryAllocator()
    {
        fail Errors.InvalidFormatError{"inside"}
    }
}

// An error that leaves the statement reaches the caller, and the previous allocator comes back.
#test
{
    let previous = Swag.getContext().allocator
    var error: Swag.Error
    catch failWith(previous) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
    Swag.require(Swag.getContext().allocator == previous)

    var temporary: Swag.Error
    catch failWithTemporary() into temporary
    Swag.require(temporary.value() is Errors.InvalidFormatError)
    Swag.require(Swag.getContext().allocator == previous)
}
