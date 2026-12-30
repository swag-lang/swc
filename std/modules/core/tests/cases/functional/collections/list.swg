#global #[Swag.StrictSafety]
#global private

using Swag, CoreTests

struct ListStructProbe
{
    value: s32
}

func visitStructList(values: *List!{ListStructProbe})->s32
{
    var code = 0
    for value, node in deref values
    {
        #assert(#typeof(node) == *ListEntry!{ListStructProbe})
        if value.value == 12
        {
            continue
        }

        code = code * 10 + value.value
        if value.value == 13
        {
            return code
        }
    }

    return code
}

func visitStructListReverse(values: *List!{ListStructProbe})->s32
{
    var code = 0
    for value, node in values.reversed()
    {
        #assert(#typeof(node) == *ListEntry!{ListStructProbe})
        code = code * 10 + value.value
        if value.value == 12
        {
            return code
        }
    }

    return code
}

func assertConstReversedListBorrows(values: *const List!{s32})->s32
{
    var total = 0
    for ref item, node, index in values.reversed()
    {
        #assert(#typeof(item) == *const s32)
        #assert(#typeof(node) == *const ListEntry!{s32})
        Swag.require(node.value == deref item)
        total += deref item + cast(s32, index)
    }

    return total
}

#test
{
    var values: List!{s32}
    values.addBack(2)
    values.addFront(1)
    values.addBack(4)
    let tail = unwrap values.tail
    values.insertBefore(tail, 3)

    let expected: [4] s32 = [1, 2, 3, 4]
    Swag.require(assertIntList(ref values, expected))
}

#test
{
    var values: List!{s32}
    let oldHead = values.addBack(2)
    let newHead = values.insertBefore(oldHead, 1)

    Swag.require(values.head == newHead and values.tail == oldHead)
    Swag.require(newHead.prev == null and newHead.next == oldHead)
    Swag.require(oldHead.prev == newHead and oldHead.next == null)
    let expected: [2] s32 = [1, 2]
    Swag.require(assertIntList(ref values, expected))
}

#test
{
    var values: List!{s32}
    let one = values.addBack(1)
    let two = values.insertAfter(one, 2)
    discard values.insertAfter(two, 4)
    let tail = unwrap values.tail
    values.insertBefore(tail, 3)

    var code = 0
    for value, node in values
    {
        #assert(#typeof(value) == s32)
        #assert(#typeof(node) == *ListEntry!{s32})
        code = code * 10 + value
    }

    Swag.require(code == 1234)
}

#test
{
    var values: List!{s32}
    let one = values.addBack(1)
    let two = values.insertAfter(one, 2)
    discard values.insertAfter(two, 4)
    let tail = unwrap values.tail
    values.insertBefore(tail, 3)

    var code = 0
    for value, node in values.reversed()
    {
        #assert(#typeof(value) == s32)
        #assert(#typeof(node) == *ListEntry!{s32})
        code = code * 10 + value
    }

    Swag.require(code == 4321)
}

#test
{
    var values: List!{s32}
    values.addBack(1)
    values.addBack(2)
    values.addBack(3)

    Swag.require(assertConstReversedListBorrows(ref values) == 9)

    for ref value, node in values
    {
        #assert(#typeof(value) == *s32)
        #assert(#typeof(node) == *ListEntry!{s32})
        deref value += 10
    }

    let expected: [3] s32 = [11, 12, 13]
    Swag.require(assertIntList(ref values, expected))
}

#test
{
    var values: List!{ListStructProbe}
    values.addBack({value: 1})
    values.addBack({value: 2})
    values.addBack({value: 3})

    for ref value in values
    {
        value.value += 10
    }

    let head = unwrap values.head
    Swag.require(head.value.value == 11)
    Swag.require(head.next!.value.value == 12)
    Swag.require(values.tail!.value.value == 13)
    Swag.require(visitStructList(ref values) == 123)
    Swag.require(visitStructListReverse(ref values) == 142)
}

#test
{
    var original: List!{s32}
    original.addBack(1)
    original.addBack(2)
    original.addBack(3)

    var copy = original
    copy.addBack(4)

    let originalExpected: [3] s32 = [1, 2, 3]
    let copyExpected:     [4] s32 = [1, 2, 3, 4]
    Swag.require(assertIntList(ref original, originalExpected))
    Swag.require(assertIntList(ref copy, copyExpected))
}
