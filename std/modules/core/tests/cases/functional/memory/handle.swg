#global #[Swag.StrictSafety]
#global private

#test
{
    var table: HandleTable!{s32}
    var values = [1_s32, 2, 3]
    let first  = table.add(ref values[0])
    let second = table.add(ref values[1])
    Swag.require(table.count() == 2 and first != second and not first.isNone())
    Swag.require(deref unwrap table.find(first) == 1 and deref unwrap table.find(second) == 2)

    // The slot serves again, but the first handle does not find the new object.
    Swag.require(table.remove(first) and not table.remove(first))
    let third = table.add(ref values[2])
    Swag.require(table.find(first) == null and not table.contains(first))
    Swag.require(deref unwrap table.find(third) == 3 and first != third)
    Swag.require(table.count() == 2)

    let none: Handle!{s32}
    Swag.require(none.isNone() and table.find(none) == null)
    Swag.require(table.remove(second) and table.remove(third) and table.count() == 0)
    Swag.require(table.find(none) == null)
}
