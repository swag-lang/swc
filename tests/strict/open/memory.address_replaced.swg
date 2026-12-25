#global #[Swag.StrictSafety]
#global private
using Core

// Right code that is refused: `best` has an address that was taken before `add`, and gets another one after it in one of the two ways. The two
// ways join, and the older time counts for the list too. The program must be accepted.

func lastOf(list: *Array!{u64})->u64
    where ends list.buffer
{
    let none = 1_u64
    var best = ref none
    list.add(5)
    if list.count != 0
    {
        best = ref list[0]
    }

    return deref best
}

// Accepted today: the first address is taken after `add`.
func lastAfter(list: *Array!{u64})->u64
    where ends list.buffer
{
    let none = 1_u64
    list.add(5)
    var best = ref none
    if list.count != 0
    {
        best = ref list[0]
    }

    return deref best
}
