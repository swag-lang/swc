#global private

using Swag, CoreTests

#test
{
    var values: List!{s32}
    let first  = values.addBack(1)
    let middle = values.addBack(2)
    discard values.addBack(3)

    Swag.require(values.count == 3)
    values.remove(middle)
    Swag.require(values.count == 2)
    Swag.require(values.head == first)
    Swag.require(values.head!.next == values.tail)

    values.remove(first)
    Swag.require(values.count == 1)
    values.remove(unwrap values.tail)
    Swag.require(values.isEmpty())
    Swag.require(values.head == null and values.tail == null)
}

#test
{
    var source: List!{s32}
    source.addBack(7)
    source.addBack(8)

    var moved: List!{s32}
    moved = #move source

    let expected: [2] s32 = [7, 8]
    Swag.require(source.isEmpty())
    Swag.require(source.head == null)
    Swag.require(source.tail == null)
    Swag.require(assertIntList(ref moved, expected))
}

#test
{
    var values: List!{s32}
    values.addBack(1)
    values.addBack(2)
    values.addBack(3)

    values.clear()
    Swag.require(values.isEmpty())
    Swag.require(values.count == 0)
    Swag.require(values.head == null and values.tail == null)

    var emptyVisits = 0
    for _, _, _ in values
    {
        emptyVisits += 1
    }

    for _, _, _ in values.reversed()
    {
        emptyVisits += 1
    }

    Swag.require(emptyVisits == 0)

    values.addFront(4)
    values.addBack(5)
    let expected: [2] s32 = [4, 5]
    Swag.require(assertIntList(ref values, expected))
    Swag.require(values.head!.prev == null and values.tail!.next == null)
}

// A node stays at its address until it is removed: a pointer to it survives the removal of
// another node and every insertion, and the compiler accepts it.
#[Swag.Sanity(.Lifecycle | .Memory, true)]
#test
{
    var values: List!{s32}
    let first  = values.addBack(1)
    let second = values.addBack(2)
    let third  = values.addBack(3)

    values.remove(first)
    Swag.require(second.value == 2)

    values.remove(unwrap values.head)
    Swag.require(third.value == 3)

    values.addFront(0)
    values.insertAfter(third, 4)
    Swag.require(third.value == 3 and values.count == 3)
}
