#global #[Swag.StrictSafety]
#global private

// A closure can move the text or the list that it owns: this is then empty for the next call, and released once.

const Long = "a text that is too long to stay inside its value"

#test
{
    var name = String.from(Long)
    let take = func|#move name|()->u64
    {
        let text = #move name
        return text.length
    }

    Swag.require(take() == Long.count)
    Swag.require(take() == 0)
    var items: Array!{String}
    items.add(String.from(Long))
    let empty = func|#move items|()->u64
    {
        let list = #move items
        return list.count
    }

    Swag.require(empty() == 1)
    Swag.require(empty() == 0)
}

#test
{
    var total: Swag.AtomicValue!{u64}
    var group: Swag.TaskGroup
    for _ in 40
    {
        var name  = String.from(Long)
        var items: Array!{String}
        items.add(String.from(Long))
        group.spawn(func|#move name, ref total|()
        {
            let text = #move name
            discard total.add(text.length)
        })
        group.spawn(func|#move items, ref total|()
        {
            let list = #move items
            discard total.add(list.count)
        })
    }

    assume group.join()
    Swag.require(total.load() == 40 * (Long.count + 1))
}
