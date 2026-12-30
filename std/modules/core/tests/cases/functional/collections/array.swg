#global private

using Swag

var ArrayDropCount: s32 = 0
var ArrayDropTrace: s64 = 0
var ArrayDropMask:  u32 = 0

struct RejectArraySetAllocator {}

impl IAllocator for RejectArraySetAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest) { request.address = null }
    mtd impl realloc(request: *Swag.AllocatorRequest) { request.address = null }
    mtd impl free(_: *Swag.AllocatorRequest) {}
}

struct ArrayDropTracked
{
    value: s32
}

struct ArrayVisitProbe
{
    value: s32
}

struct FwdArrayPlane
{
    width, height: u32
    samples:       Array!{s32}
}

impl ArrayDropTracked
{
    mtd opDrop()
    {
        if .value == 0
        {
            return
        }

        let bit = 1_u32 << cast(u32, .value)
        if not (ArrayDropMask & bit)
        {
            ArrayDropCount += 1
            ArrayDropTrace = ArrayDropTrace * 100 + cast(s64, .value)
            ArrayDropMask  |= bit
        }

        .value = 0
    }
}

func resetArrayDropTrace()
{
    ArrayDropCount = 0
    ArrayDropTrace = 0
    ArrayDropMask  = 0
}

// Owned strings and their expected literals have different types, which 'Slice.equals' does not compare.
func sameStrings(values: [..] const String, expected: [..] const string)->bool
{
    if values.count != expected.count
    {
        return false
    }

    for i in values.count where values[i] != expected[i]
    {
        return false
    }

    return true
}

func visitStructArray(values: *Array!{ArrayVisitProbe})->s32
{
    for value, index in deref values where value.value != 12
    {
        if index == 0
        {
            continue
        }

        return value.value + cast(s32, index)
    }

    return 0
}

func visitStructArrayReverse(values: *Array!{ArrayVisitProbe})->s32
{
    var score = 0
    for value, index in values.reversed()
    {
        score += value.value + cast(s32, index)
        if value.value == 12
        {
            return score
        }
    }

    return score
}

func assertConstArrayBorrows(values: *const Array!{s32})->s32
{
    var total = 0
    for ref item, index in deref values
    {
        #assert(#typeof(item) == *const s32)
        total += deref item + cast(s32, index)
    }

    for item, index in values.reversed()
    {
        #assert(#typeof(item) == s32)
        total += item + cast(s32, index)
    }

    return total
}

func inspectFwdArrayPlane(value: #fwd FwdArrayPlane)->bool
{
    return value.width == 7 and
           value.height == 9 and
           value.samples.count == 0 and
           value.samples.capacity == 0 and
           not value.samples.buffer
}

func storedFwdArrayPlaneMatches(value: *const FwdArrayPlane, width, height: u32)->bool
{
    return value.width == width and
           value.height == height and
           value.samples.count == 0 and
           value.samples.capacity == 0 and
           not value.samples.buffer
}

#test
{
    Swag.require(inspectFwdArrayPlane({width: 7, height: 9}))
}

// Repeated fresh values with an owning Array field survive both Array.add paths.
#test
{
    var reserved: Array!{FwdArrayPlane}
    reserved.reserve(3)

    var copied:  Array!{FwdArrayPlane}
    var growing: Array!{FwdArrayPlane}
    for index in 3
    {
        let width  = cast(u32, index + 7)
        let height = cast(u32, index + 9)

        reserved.add({width, height})
        growing.add({width, height})
        let named = FwdArrayPlane{width, height}
        copied.add(named)
    }

    Swag.require(reserved.count == 3 and growing.count == 3 and copied.count == 3)
    for index in 3
    {
        let width  = cast(u32, index + 7)
        let height = cast(u32, index + 9)
        Swag.require(storedFwdArrayPlaneMatches(ref reserved[index], width, height))
        Swag.require(storedFwdArrayPlaneMatches(ref growing[index], width, height))
        Swag.require(storedFwdArrayPlaneMatches(ref copied[index], width, height))
    }
}

func assertConstArrayEnds!{T}(values: *const Array!{T})->T
{
    let front = values.frontPtr()
    let back  = values.backPtr()
    #assert(#typeof(front) == *const T)
    #assert(#typeof(back) == *const T)
    return deref front + deref back
}

#[Swag.Safety(.BoundCheck, true), Swag.Safety(.Overflow, false)]
func callArrayPtr2(values: *Array!{s32}, x, y, w: u64)
{
    #assert(#safety(Swag.SafetyWhat.BoundCheck))
    #assert(not #safety(Swag.SafetyWhat.Overflow))
    discard values.ptr2(x, y, w)
}

func arrayPtr2Rejects(values: *Array!{s32}, x, y, w: u64)->bool
{
    let result = Swag.catchPanic(func|values, x, y, w|() { callArrayPtr2(values, x, y, w) })
    return result.raised
}

#test
{
    Swag.require(isRangeInBounds(4, 0, 4))
    Swag.require(isRangeInBounds(4, 4, 0))
    Swag.require(not isRangeInBounds(4, 5, 0))
    Swag.require(not isRangeInBounds(4, Swag.U64.Max, 1))
    Swag.require(not isRangeInBounds(4, 1, Swag.U64.Max))
}

#test
{
    var values: Array!{s32}
    Swag.require(values.isEmpty())

    values.reserve(2)
    Swag.require(values.capacity >= 2)

    values.add(10)
    values.add(20)
    values.addOnce(20)
    values.addOnce(30)

    let extra = values.emplaceAddress()
    extra[0] = 40

    let tail = values.emplaceInitAddress(2)
    Swag.require(tail[0] == 0)
    Swag.require(tail[1] == 0)
    tail[0] = 50
    tail[1] = 60

    let expectedFilled: [6] s32 = [10, 20, 30, 40, 50, 60]
    Swag.require(Slice.equals(values.toSlice(), expectedFilled))
    Swag.require(values.contains(20))
    Swag.require(not values.contains(99))
    Swag.require(values.front() == 10)
    Swag.require(values.back() == 60)

    Swag.require(values.popBack() == 60)
    values.removeBack()
    let expectedAfterPop: [4] s32 = [10, 20, 30, 40]
    Swag.require(Slice.equals(values.toSlice(), expectedAfterPop))

    values.clear()
    Swag.require(values.isEmpty())
    Swag.require(values.count == 0)
}

// A rejected replacement leaves the array's existing elements available.
#test
{
    var reject: RejectArraySetAllocator
    var values: Array!{s32}
    values.reserve(1)
    values.add(10)

    let oldAllocator = values.allocator
    values.allocator = ref reject
    let replacement: [2] s32 = [20, 30]
    let failed = Swag.catchPanic(func|ref values, replacement|()
    {
        values.opSet(replacement)
    })
    values.allocator = oldAllocator

    Swag.require(failed.raised)
    Swag.require(values.count == 1 and values[0] == 10)
}

// Borrowed add-once handles duplicates and copies new values; pair views visit adjacent elements.
#test
{
    var values: Array!{s32}
    values.add(1)
    values.add(2)
    var candidate = 3
    values.addOnceBorrowed(ref candidate)
    values.addOnceBorrowed(ref candidate)
    values.addOnceBorrowed(ref values[0])

    Swag.require(Slice.equals(values.toSlice(), [1, 2, 3]))

    var pairCount = 0_u64
    var pairCode  = 0
    for left, right, index in values.pairs()
    {
        Swag.require(index == pairCount)
        pairCount += 1
        pairCode  = pairCode * 100 + left * 10 + right
    }

    Swag.require(pairCount == 2 and pairCode == 1223)

    var singleton: Array!{s32}
    singleton.add(9)
    for _, _, _ in singleton.pairs()
    {
        pairCount += 1
    }

    Swag.require(pairCount == 2)
}

#test
{
    var values: Array!{s32}
    let result = Swag.catchPanic(func|ref values|() { values.reserve(Swag.U64.Max) })
    Swag.require(result.raised)
    Swag.require(result.message() == "Array capacity exceeds addressable memory")
}

// The collection protocol follows the language rule for scalar bindings: copy the value.
#test
{
    var values: Array!{s32}
    values.add([10, 20, 30])

    var sum = 0
    for value, index in values
    {
        #assert(#typeof(value) == s32)
        values[index] = 100
        sum += value
    }

    Swag.require(sum == 60)
}

#test
{
    var values: Array!{s32}
    let seed:   [4] s32 = [4, 1, 3, 2]
    values.add(seed)

    let asSlice = cast([..] s32, values)
    Swag.require(asSlice.count == 4)
    Swag.require(asSlice[0] == 4)
    Swag.require(asSlice[3] == 2)

    let first = values.ptr1(0)
    deref first = 9

    let bottomRight = values.ptr2(1, 1, 2)
    deref bottomRight = 7

    #static if #safety(Swag.SafetyWhat.BoundCheck)
    {
        let rejectedRowOverflow      = arrayPtr2Rejects(ref values, Swag.U64.Max, 1, 2)
        let rejectedColumnOverflow   = arrayPtr2Rejects(ref values, 1, Swag.U64.Max / 2 + 1, 2)
        let rejectedColumnOutsideRow = arrayPtr2Rejects(ref values, 2, 0, 2)
        let rejectedZeroWidth        = arrayPtr2Rejects(ref values, 0, 0, 0)
        Swag.require(rejectedRowOverflow and
                     rejectedColumnOverflow and
                     rejectedColumnOutsideRow and
                     rejectedZeroWidth)
    }

    let expectedGrid: [4] s32 = [9, 1, 3, 7]
    Swag.require(Slice.equals(values.toSlice(), expectedGrid))

    var weightedSum: s32 = 0
    for value, ordinal in values
    {
        weightedSum += value * cast(s32, (ordinal + 1))
    }

    Swag.require(weightedSum == 48)

    for ref value, ordinal in values
    {
        deref value -= cast(s32, ordinal)
    }

    let expectedVisited: [4] s32 = [9, 0, 1, 4]
    Swag.require(Slice.equals(values.toSlice(), expectedVisited))

    let middle = values[1 to 2]
    Swag.require(middle.count == 2)
    Swag.require(middle[0] == 0)
    Swag.require(middle[1] == 1)

    values.sort()
    let expectedSorted: [4] s32 = [0, 1, 4, 9]
    Swag.require(Slice.equals(values.toSlice(), expectedSorted))

    values.sortReverse()
    let expectedReverse: [4] s32 = [9, 4, 1, 0]
    Swag.require(Slice.equals(values.toSlice(), expectedReverse))
}

#test
{
    var values:   Array!{s32}
    let seed:     [3] s32 = [1, 2, 3]
    let inserted: [2] s32 = [7, 8]
    values.add(seed)

    values.insertAt(0, 0)
    values.insertAt(2, inserted)
    values.insertAt(values.count, 9)

    let expectedInserted: [7] s32 = [0, 1, 7, 8, 2, 3, 9]
    Swag.require(Slice.equals(values.toSlice(), expectedInserted))

    values.removeAtOrdered(2, 2)
    let expectedOrderedRemove: [5] s32 = [0, 1, 2, 3, 9]
    Swag.require(Slice.equals(values.toSlice(), expectedOrderedRemove))

    values.removeAt(1)
    let expectedUnorderedRemove: [4] s32 = [0, 9, 2, 3]
    Swag.require(Slice.equals(values.toSlice(), expectedUnorderedRemove))

    values.removeOrdered(2)
    let expectedRemoveOrderedValue: [3] s32 = [0, 9, 3]
    Swag.require(Slice.equals(values.toSlice(), expectedRemoveOrderedValue))

    values.remove(9)
    let expectedRemoveValue: [2] s32 = [0, 3]
    Swag.require(Slice.equals(values.toSlice(), expectedRemoveValue))

    values.swap(0, 1)
    let expectedSwap: [2] s32 = [3, 0]
    Swag.require(Slice.equals(values.toSlice(), expectedSwap))
}

#test
{
    var values: Array!{s32}
    let seed:   [6] s32 = [0, 1, 2, 3, 4, 5]
    values.add(seed)

    values.remove(2, 2)

    let expected: [4] s32 = [0, 1, 4, 5]
    Swag.require(Slice.equals(values.toSlice(), expected))
}

// An empty array owns no block, and 'storage' still answers an address the caller can hold.
// Nothing reads through it: the walk is bounded by 'count', which is zero. That is what lets
// a caller take the storage without asserting anything.
#test
{
    var empty: Array!{s32}
    Swag.require(empty.isEmpty())
    Swag.require(empty.buffer == null)

    let raw = empty.storage()
    Swag.require(raw != null)

    var walked = 0
    for index in empty.count
    {
        walked += raw[index]
    }

    Swag.require(walked == 0)

    // Once the array owns a block, 'storage' answers that block.
    empty.add(7)
    Swag.require(empty.storage() == empty.buffer)
    Swag.require(empty.storage()[0] == 7)
}

#test
{
    var values: Array!{s32}
    Swag.require(values.isEmpty())
    Swag.require(values.buffer == null)

    let seed: [4] s32 = [5, 1, 9, 3]
    values.add(seed)

    Swag.require(values.count == 4)
    let raw = cast([*] const s32, values.storage())
    Swag.require(raw[0] == 5)
    Swag.require(raw[3] == 3)

    values[1] = 7
    values[1] += 2
    values[2] -= 4
    let expectedAssigned: [4] s32 = [5, 9, 5, 3]
    Swag.require(Slice.equals(values.toSlice(), expectedAssigned))

    var none: maybe [..] s32 = null
    values.add(none)
    Swag.require(Slice.equals(values.toSlice(), expectedAssigned))

    var movedFront: s32 = 4
    var movedBack:  s32 = 8
    values.insertAt(0, #move movedFront)
    values.add(#move movedBack)

    let expectedMoved: [6] s32 = [4, 5, 9, 5, 3, 8]
    Swag.require(Slice.equals(values.toSlice(), expectedMoved))

    values.sort(func||(a, b) => b <=> a)

    let expectedSortedByCallback: [6] s32 = [9, 8, 5, 5, 4, 3]
    Swag.require(Slice.equals(values.toSlice(), expectedSortedByCallback))
}

#test
{
    let seed: [3] s32 = [1, 2, 3]

    var values: Array!{s32}
    values = seed
    Swag.require(Slice.equals(values.toSlice(), seed))

    var copy: Array!{s32} = values
    let frontPtr = copy.frontPtr()
    let backPtr  = copy.backPtr()
    deref frontPtr = 9
    deref backPtr  = 7

    let expectedOriginal: [3] s32 = [1, 2, 3]
    let expectedCopy:     [3] s32 = [9, 2, 7]
    Swag.require(Slice.equals(values.toSlice(), expectedOriginal))
    Swag.require(Slice.equals(copy.toSlice(), expectedCopy))

    copy.fill(4)
    let expectedFilled: [3] s32 = [4, 4, 4]
    Swag.require(Slice.equals(copy.toSlice(), expectedFilled))

    copy.resize(1)
    let expectedShrunk: [1] s32 = [4]
    Swag.require(Slice.equals(copy.toSlice(), expectedShrunk))

    copy.growResize(4)
    let expectedRegrown: [4] s32 = [4, 0, 0, 0]
    Swag.require(Slice.equals(copy.toSlice(), expectedRegrown))
}

#test
{
    var values: Array!{ArrayVisitProbe}
    values.add({value: 1})
    values.add({value: 2})
    values.add({value: 3})

    for ref value in values
    {
        value.value += 10
    }

    Swag.require(values[0].value == 11)
    Swag.require(values[1].value == 12)
    Swag.require(values[2].value == 13)
    Swag.require(visitStructArrayReverse(ref values) == 28)
}

#test
{
    var values: Array!{s32}

    let seed:     [3] s32 = [1, 4, 5]
    var inserted: [2] s32 = [2, 3]
    values.add(seed)
    values.emplaceAt(1, inserted)

    let expectedEmplaced: [5] s32 = [1, 2, 3, 4, 5]
    Swag.require(Slice.equals(values.toSlice(), expectedEmplaced))

    values.growResize(7)
    Swag.require(values[5] == 0)
    Swag.require(values[6] == 0)

    values.reserve(14)
    let snapshot = values.toSlice()
    values.add(snapshot)

    let expectedSelfAppend: [14] s32 = [1, 2, 3, 4, 5, 0, 0, 1, 2, 3, 4, 5, 0, 0]
    Swag.require(Slice.equals(values.toSlice(), expectedSelfAppend))
}

// An emplace source borrowed from the destination stays intact while the copy is inserted.
#test
{
    var values: Array!{String}
    values.add(String.from("first"))
    values.add(String.from("second"))
    values.add(String.from("third"))

    let borrowed = values[1 to 2]
    values.emplaceAt(0, borrowed)

    let expected: [5] string = ["second", "third", "first", "second", "third"]
    Swag.require(sameStrings(values.toSlice(), expected))
}

#test
{
    var values: Array!{s32}
    let seed:   [4] s32 = [10, 20, 30, 40]
    values.add(seed)

    Swag.require(assertConstArrayBorrows(ref values) == 212)

    let readOnly: *const Array!{s32} = ref values
    let middle = readOnly[1 until 3]
    let tail   = readOnly[2 to]
    #assert(#typeof(middle) == #type [..] const s32)
    #assert(#typeof(tail) == #type [..] const s32)
    Swag.require(Slice.equals(middle, [20, 30]))
    Swag.require(Slice.equals(tail, [30, 40]))

    var reverseIndex = Swag.U64.Max
    for value, index in values.reversed()
    {
        if value == 30
        {
            reverseIndex = index
        }
    }

    Swag.require(reverseIndex == 2)
}

#test
{
    var values: Array!{String}
    values.add(String.from("11111111111111111111111111111111"))
    values.add(String.from("22222222222222222222222222222222"))
    values.add(String.from("33333333333333333333333333333333"))
    values.add(String.from("44444444444444444444444444444444"))

    let tail = values[1 to 3]
    values.opSet(tail)

    let expected: [3] string =
        ["22222222222222222222222222222222", "33333333333333333333333333333333", "44444444444444444444444444444444"]
    Swag.require(sameStrings(values.toSlice(), expected))
}

#test
{
    var values: StaticArray!{String, 4_u64}
    values.add(String.from("11111111111111111111111111111111"))

    let expected: [1] string =
        ["11111111111111111111111111111111"]
    Swag.require(sameStrings(values.toSlice(), expected))
}

#test
{
    var values: StaticArray!{String, 4_u64}
    values.add(String.from("11111111111111111111111111111111"))
    values.add(String.from("22222222222222222222222222222222"))
    values.add(String.from("33333333333333333333333333333333"))
    values.add(String.from("44444444444444444444444444444444"))

    let tail = values[1 to 3]
    values.opSet(tail)

    let expected: [3] string =
        ["22222222222222222222222222222222", "33333333333333333333333333333333", "44444444444444444444444444444444"]
    Swag.require(sameStrings(values.toSlice(), expected))
}

#test
{
    var values: Array!{String}
    values.reserve(8)
    values.add(String.from("11111111111111111111111111111111"))
    values.add(String.from("22222222222222222222222222222222"))
    values.add(String.from("33333333333333333333333333333333"))
    values.add(String.from("44444444444444444444444444444444"))

    let middle = values[1 to 2]
    values.insertAt(0, middle)

    let expected: [6] string =
        ["22222222222222222222222222222222", "33333333333333333333333333333333", "11111111111111111111111111111111",
         "22222222222222222222222222222222", "33333333333333333333333333333333", "44444444444444444444444444444444"]
    Swag.require(sameStrings(values.toSlice(), expected))
}

#test
{
    var values: StaticArray!{String, 8_u64}
    values.add(String.from("11111111111111111111111111111111"))
    values.add(String.from("22222222222222222222222222222222"))
    values.add(String.from("33333333333333333333333333333333"))
    values.add(String.from("44444444444444444444444444444444"))

    let tail = values[1 to 2]
    values.add(tail)

    let expected: [6] string =
        ["11111111111111111111111111111111", "22222222222222222222222222222222", "33333333333333333333333333333333",
         "44444444444444444444444444444444", "22222222222222222222222222222222", "33333333333333333333333333333333"]
    Swag.require(sameStrings(values.toSlice(), expected))
}

#test
{
    var values: StaticArray!{String, 8_u64}
    values.add(String.from("11111111111111111111111111111111"))
    values.add(String.from("22222222222222222222222222222222"))
    values.add(String.from("33333333333333333333333333333333"))
    values.add(String.from("44444444444444444444444444444444"))

    let middle = values[1 to 2]
    values.insertAt(0, middle)

    let expected: [6] string =
        ["22222222222222222222222222222222", "33333333333333333333333333333333", "11111111111111111111111111111111",
         "22222222222222222222222222222222", "33333333333333333333333333333333", "44444444444444444444444444444444"]
    Swag.require(sameStrings(values.toSlice(), expected))
}

#test
{
    var values = Array!{u8}.createBuffer(6)
    Swag.require(values.count == 6)
    Swag.require(values.capacity >= 6)

    for i in values.count
    {
        Swag.require(values[i] == 0)
    }

    values.fill(7)
    let frontPtr = values.frontPtr()
    let backPtr  = values.backPtr()
    deref frontPtr = 1
    deref backPtr  = 9

    Swag.require(values.front() == 1)
    Swag.require(values.back() == 9)
    Swag.require(assertConstArrayEnds(ref values) == 10)

    values.reserve(0)
    Swag.require(values.isEmpty())
    Swag.require(values.count == 0)
    Swag.require(values.capacity == 0)

    values.add(5)
    Swag.require(values.count == 1)
    Swag.require(values[0] == 5)
}

#test
{
    resetArrayDropTrace()

    scope
    {
        var values: StaticArray!{ArrayDropTracked, 5_u64}
        let seed = values.emplaceAddress(5)
        seed[0].value = 1
        seed[1].value = 2
        seed[2].value = 3
        seed[3].value = 4
        seed[4].value = 5

        values.remove(1, 3)

        Swag.require(values.count == 2)
        Swag.require(values[0].value == 1)
        Swag.require(values[1].value == 5)
    }

    Swag.require(ArrayDropCount == 5)
}

#test
{
    resetArrayDropTrace()

    scope
    {
        var values: Array!{ArrayDropTracked}
        let seed = values.emplaceAddress(5)
        seed[0].value = 1
        seed[1].value = 2
        seed[2].value = 3
        seed[3].value = 4
        seed[4].value = 5
        values.remove(1, 3)

        Swag.require(values.count == 2)
        Swag.require(values[0].value == 1)
        Swag.require(values[1].value == 5)

        values.clear()
        values.free()
    }

    Swag.require(ArrayDropCount == 5)
}

// Copying an array reallocates its buffer from null while its capacity still
// describes the source block, so the allocator receives a request whose address is
// null and whose old size is not. A scratch allocator is what reads that old size.
#test
{
    var alloc:   Allocator
    var scratch: ScratchAllocator
    alloc.setup()
    alloc.configure(false, false, false, false, false)

    let backing: IAllocator = ref alloc
    scratch.setCapacity(64 * 1024, backing)
    defer scratch.release()

    let context = Swag.getContext()
    let originalAllocator      = context.allocator
    let scratchItf: IAllocator = ref scratch
    context.allocator = scratchItf
    defer context.allocator = originalAllocator

    var source: Array!{u16}
    defer source.free()
    for i in 21
    {
        source.add(cast(u16, (i + 1)))
    }

    var copy = source
    defer copy.free()
    Swag.require(copy.count == 21)
    for i in 21
    {
        Swag.require(copy[i] == cast(u16, (i + 1)))
    }
}

var ArrayEmplaceDrops: s32

struct ArrayEmplaceOwned
{
    value: s32
}

impl ArrayEmplaceOwned
{
    mtd opDrop()
    {
        if .value != 0
        {
            ArrayEmplaceDrops += 1
        }
    }

    mtd opPostCopy() {}
}

// emplaceAt moves: the source is left empty, so each element is dropped once, at any index.
#test
{
    for index in 2_u64
    {
        ArrayEmplaceDrops = 0
        scope
        {
            var values: Array!{ArrayEmplaceOwned}
            values.add({1})
            var inserted: [2] ArrayEmplaceOwned = [ArrayEmplaceOwned{2}, ArrayEmplaceOwned{3}]
            values.emplaceAt(index, inserted)
            Swag.require(values.count == 3)
            Swag.require(inserted[0].value == 0 and inserted[1].value == 0)
        }

        Swag.require(ArrayEmplaceDrops == 3)
    }
}

#test
{
    // A byte array takes numbers in a stated byte order, whatever the order of the host.
    var bytes: Array!{u8}
    bytes.addLittleEndian(0x1234_u16)
    bytes.addBigEndian(0x1234_u16)
    bytes.addLittleEndian(0x01020304_u32)
    bytes.addBigEndian(0x0102030405060708_u64)

    const Expected: [16] u8 = [0x34, 0x12, 0x12, 0x34, 4, 3, 2, 1, 1, 2, 3, 4, 5, 6, 7, 8]
    Swag.require(Slice.equals(bytes.toSlice(), Expected))
}

#test
{
    var values: Array!{s32}
    Swag.require(values[until 0].count == 0)
    Swag.require(values[to].count == 0)
    values.add([10, 20, 30])
    Swag.require(values[values.count to].count == 0)

    let first = values[until 2]
    let tail  = values[2 to]
    Swag.require(first.count == 2 and first[1] == 20)
    Swag.require(tail.count == 1 and tail[0] == 30)
    tail[0] = 40
    Swag.require(values[2] == 40)
}
