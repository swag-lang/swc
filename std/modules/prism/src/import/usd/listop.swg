#global #[Swag.StrictSafety]
#global namespace Usd

using Core

// Returns `items` without the ones that repeat an earlier one or belong to `except`.
private func distinct(items: [..] const String, except: HashSet!{String} = {})->Array!{String}
{
    var result: #returntype
    var seen:   HashSet!{String}
    for ref item in items where not except.contains(deref item) and not seen.contains(deref item)
    {
        seen.add(deref item)
        result.add(deref item)
    }

    return result
}

private func setOf(items: [..] const String)->HashSet!{String}
{
    var result: #returntype
    for ref item in items
    {
        result.add(deref item)
    }

    return result
}

// Reorders `items` as `order` lists them. An item that `order` does not name stays behind the one
// it follows.
func reorderItems(items: *Array!{String}, order: [..] const String)
    where ends items
{
    if order.count == 0 or items.isEmpty()
    {
        return
    }

    let named    = setOf(order)
    var positions: HashTable!{String, u64}
    var result:    Array!{String}
    var hasNamed = false
    for index in items.count
    {
        positions.add(items[index], index, updateValue: false)
        hasNamed = hasNamed or named.contains(items[index])
        if not hasNamed
        {
            result.add(items[index])
        }
    }

    for ref name in distinct(order)
    {
        let position = positions.tryFind(deref name)
        if not position
        {
            continue
        }

        result.add(deref name)
        for index in position.value + 1 until items.count
        {
            if named.contains(items[index])
            {
                break
            }

            result.add(items[index])
        }
    }

    deref items = #move result
}

// Applies the edits of a stronger opinion to the list `items` of the weaker ones.
func applyListOp(items: *Array!{String}, op: ListOp!{String})
    where ends items
{
    if op.isExplicit
    {
        deref items = distinct(op.explicit.toSlice())
        return
    }

    if not op.deleted.isEmpty()
    {
        deref items = distinct(items.toSlice(), setOf(op.deleted.toSlice()))
    }

    if not op.added.isEmpty()
    {
        items.add(op.added.toSlice())
        deref items = distinct(items.toSlice())
    }

    if not op.prepended.isEmpty()
    {
        var result = distinct(op.prepended.toSlice())
        result.add(items.toSlice())
        deref items = distinct(result.toSlice())
    }

    if not op.appended.isEmpty()
    {
        var result = distinct(items.toSlice(), setOf(op.appended.toSlice()))
        result.add(distinct(op.appended.toSlice()).toSlice())
        deref items = #move result
    }

    reorderItems(items, op.ordered.toSlice())
}
