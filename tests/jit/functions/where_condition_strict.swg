#global #[Swag.StrictSafety]
#global private

// A strict source proves the conditions, which leaves no test and the same results.

struct List
{
    items: [4] u32
    count: u64
}

func at(list: *const List, index: u64)->u32
    where index < list.count
    where never writes => list.items[index]

func sumOf(list: *const List)->u32
{
    var sum = 0_u32
    for i in list.count
    {
        sum += #wrap at(list, i)
    }

    return sum
}

func largest(list: *const List, first, second: u64)->u32
    where first < list.count and second < list.count
{
    Swag.prove(first < list.count)
    let left  = at(list, first)
    let right = at(list, second)
    return left < right ? right : left
}

#test
{
    let list = List{[1, 7, 3, 4], 4}
    Swag.require(sumOf(ref list) == 15)
    Swag.require(list.count == 4)
    if list.count == 4
    {
        Swag.require(largest(ref list, 0, 1) == 7)
    }
}
