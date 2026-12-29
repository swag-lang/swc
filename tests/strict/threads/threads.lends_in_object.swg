#global #[Swag.StrictSafety]
#global private
using Core

// 'lends total to groups' does not say which group of the object has the task, so that no wait ends the loan.

struct Groups
{
    first, second: Swag.TaskGroup
}

func start(groups: *Groups, total: *u32)
    where lends total to groups
{
    groups.second.spawn(func|total|() { deref total += 1 })
}

func otherGroup() fail
{
    var total = 0_u32
    var groups: Groups
    start(ref groups, ref total)
    try groups.first.join()
    total += 1     // swc-expected-error {{strict_err_lent_storage}}
    try groups.second.join()
}
