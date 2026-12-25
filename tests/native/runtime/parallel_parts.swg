#global private

// 'Swag.partsOf' and 'Swag.Partition' give each turn of a parallel loop something of its own.

#test
{
    var values: [1000] u32
    let parts = Swag.partsOf(values, 7)
    Swag.require(parts.count() == 143)
    Swag.require(parts[0].count == 7)
    Swag.require(parts[142].count == 6)

    parallel for |parts| index in parts.count()
    {
        for ref value in parts[index]
        {
            deref value = cast(u32, index)
        }
    }

    for value, i in values
    {
        Swag.require(value == cast(u32, i / 7))
    }

    let none: [..] u32 = []
    Swag.require(Swag.partsOf(none, 4).count() == 0)
}

#test
{
    var order: [1000] u64
    for ref value, i in order
    {
        deref value = (i * 7) % 1000
    }

    var values: [1000] u32
    let parts = Swag.Partition.from(order)
    Swag.require(parts.count() == 1000)
    parallel for |ref values, const parts| index in parts.count()
    {
        values[parts[index]] = cast(u32, index)
    }

    for value, i in order
    {
        Swag.require(values[value] == cast(u32, i))
    }

    Swag.require(Swag.Partition.from([]).count() == 0)
}

#test
{
    let isTwice = Swag.catchPanic(func() { discard Swag.Partition.from([4, 1, 4]); })
    Swag.require(isTwice.message() == "an index comes twice in a partition")
    let isEmpty = Swag.catchPanic(func() { var values: [2] u32; discard Swag.partsOf(values, 0); })
    Swag.require(isEmpty.raised)
    let isOutside = Swag.catchPanic(func() { var values: [2] u32; let parts = Swag.partsOf(values, 1); discard parts[2]; })
    Swag.require(isOutside.raised)
}
