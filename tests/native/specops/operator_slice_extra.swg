#global private

// ============================================================================
// opSlice: single-element slice, empty slice, boundary cases
// ============================================================================

struct RuntimeSliceEdgeBox
{
    values:     [5] s32
    sliceCalls: s32
    lastFirst:    u64
    lastEnd:     u64
}

impl RuntimeSliceEdgeBox
{
    #[Swag.NoInline]
    mtd opCount()->u64
    {
        return 5
    }

    #[Swag.NoInline]
    mtd opSlice(first, end: u64)->[..] s32
    {
        .sliceCalls += 1
        .lastFirst    = first
        .lastEnd     = end
        return .values[first until end]
    }
}

// Test: single-element slice [2 to 2]
#test
{
    var box   = RuntimeSliceEdgeBox{values: [10, 20, 30, 40, 50]}
    let slice = box[2 to 2]

    Swag.require(slice.count == 1)
    Swag.require(slice[0] == 30)
    Swag.require(box.sliceCalls == 1)
    Swag.require(box.lastFirst == 2)
    Swag.require(box.lastEnd == 3)
}

// Test: first element only [0 to 0]
#test
{
    var box   = RuntimeSliceEdgeBox{values: [10, 20, 30, 40, 50]}
    let slice = box[0 to 0]

    Swag.require(slice.count == 1)
    Swag.require(slice[0] == 10)
}

// Test: last element only [4 to 4]
#test
{
    var box   = RuntimeSliceEdgeBox{values: [10, 20, 30, 40, 50]}
    let slice = box[4 to 4]

    Swag.require(slice.count == 1)
    Swag.require(slice[0] == 50)
}

// Test: single element via 'until' [2 until 3]
#test
{
    var box   = RuntimeSliceEdgeBox{values: [10, 20, 30, 40, 50]}
    let slice = box[2 until 3]

    Swag.require(slice.count == 1)
    Swag.require(slice[0] == 30)
}

// Test: two-element slice at boundaries [0 to 1]
#test
{
    var box   = RuntimeSliceEdgeBox{values: [10, 20, 30, 40, 50]}
    let slice = box[0 to 1]

    Swag.require(slice.count == 2)
    Swag.require(slice[0] == 10)
    Swag.require(slice[1] == 20)
}

// Test: two-element slice at end [3 to 4]
#test
{
    var box   = RuntimeSliceEdgeBox{values: [10, 20, 30, 40, 50]}
    let slice = box[3 to 4]

    Swag.require(slice.count == 2)
    Swag.require(slice[0] == 40)
    Swag.require(slice[1] == 50)
}

// Test: multiple slices on same box
#test
{
    var box  = RuntimeSliceEdgeBox{values: [1, 2, 3, 4, 5]}
    let head = box[to 1]
    let mid  = box[2 to 2]
    let tail = box[3 to]

    Swag.require(head.count == 2)
    Swag.require(mid.count == 1)
    Swag.require(tail.count == 2)
    Swag.require(head[0] == 1)
    Swag.require(head[1] == 2)
    Swag.require(mid[0] == 3)
    Swag.require(tail[0] == 4)
    Swag.require(tail[1] == 5)
    Swag.require(box.sliceCalls == 3)
}

// ============================================================================
// opSlice: const overload with computed bounds
// ============================================================================

struct RuntimeConstSliceBox
{
    values: [4] s32
}

impl RuntimeConstSliceBox
{
    #[Swag.NoInline]
    mtd const opCount()->u64
    {
        return 4
    }

    // A read-only receiver gives a read-only view.
    #[Swag.NoInline]
    mtd const opSlice(first, end: u64)->[..] const s32
    {
        return .values[first until end]
    }
}

// Test: const slice from const variable
#test
{
    const box = RuntimeConstSliceBox{values: [100, 200, 300, 400]}
    let slice = box[1 to 2]

    Swag.require(slice.count == 2)
    Swag.require(slice[0] == 200)
    Swag.require(slice[1] == 300)
}

// Test: const full slice
#test
{
    const box = RuntimeConstSliceBox{values: [5, 6, 7, 8]}
    let slice = box[to]

    Swag.require(slice.count == 4)
    Swag.require(slice[0] == 5)
    Swag.require(slice[3] == 8)
}

#test
{
    var box = RuntimeSliceEdgeBox{values: [10, 20, 30, 40, 50]}
    let emptyPrefix = box[until 0]
    Swag.require(emptyPrefix.count == 0)
    Swag.require(box.lastFirst == 0 and box.lastEnd == 0)

    let emptyMiddle = box[2 until 2]
    Swag.require(emptyMiddle.count == 0)
    Swag.require(box.lastFirst == 2 and box.lastEnd == 2)

    let emptySuffix = box[box.count to]
    Swag.require(emptySuffix.count == 0)
    Swag.require(box.lastFirst == 5 and box.lastEnd == 5)
    Swag.require(box.sliceCalls == 3)
}

struct BoundaryObserver
{
    lastEnd: u64
}

impl BoundaryObserver
{
    mtd opSlice(first, end: u64)->string
    {
        discard first
        .lastEnd = end
        return ""
    }
}

#test
{
    var observer: BoundaryObserver
    discard observer[to Swag.U64.Max - 1]
    Swag.require(observer.lastEnd == Swag.U64.Max)
    discard observer[until Swag.U64.Max]
    Swag.require(observer.lastEnd == Swag.U64.Max)
}
