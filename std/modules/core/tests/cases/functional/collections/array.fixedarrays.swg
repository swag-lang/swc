#global #[Swag.StrictSafety]
#global private

using Swag

// Elements that are fixed arrays are initialized, copied and dropped whole.

#test
{
    for _ in 4
    {
        var dirty: Array!{u32}
        dirty.resize(33 * 3)
        for ref value in dirty
        {
            deref value = 7
        }

        dirty.free()

        var counters: Array!{#type [33] u32}
        counters.resize(3)
        for i in 3
        {
            for j in 33
            {
                Swag.require(counters[i][j] == 0)
            }
        }
    }
}

#test
{
    var names: Array!{#type [3] String}
    names.resize(2)
    for i in 2
    {
        for j in 3
        {
            names[i][j] = Format.toString("a name long enough to live on the heap %/%", i, j)
        }
    }

    var copy = #copy names
    names.clear()
    names.resize(2)
    for i in 2
    {
        for j in 3
        {
            Swag.require(names[i][j].isEmpty())
            Swag.require(copy[i][j] == Format.toString("a name long enough to live on the heap %/%", i, j))
        }
    }
}

#test
{
    var names: StaticArray!{#type [2] String, 4}
    names.resize(3)
    names[1][0] = "first"
    names[1][1] = "second"
    names[2][1] = "last"
    names.removeAtOrdered(0)
    Swag.require(names.count == 2)
    Swag.require(names[0][0] == "first" and names[0][1] == "second" and names[1][1] == "last")
    names.clear()
    names.resize(2)
    Swag.require(names[0][0].isEmpty() and names[1][1].isEmpty())
}
