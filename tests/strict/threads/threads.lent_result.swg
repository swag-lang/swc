#global #[Swag.StrictSafety]
#global private
using Core

// Tasks can fill the result that a function makes: nobody else has it before the function returns, when they have ended.

struct Row
{
    values: [64] u32
}

func leavesItToATask(group: *Swag.TaskGroup)->Row
{
    var result: #returntype
    group.spawn(func|ref result|() { result.values[0] = 1; })     // swc-expected-error {{strict_err_not_sendable}}
    return result
}

func readsItMeanwhile()->Row
{
    var result: #returntype
    var group:  Swag.TaskGroup
    group.spawn(func|ref result|() { result.values[0] = 1; })
    result.values[1] = 2     // swc-expected-error {{strict_err_lent_storage}}
    assume group.join()
    return result
}

func fill(row: *Row)
{
    let values: [..] u32 = row.values
    parallel for |values| index in 64_u64
    {
        values[index] = cast(u32, index)
    }
}

// Right.
func makes()->Row
{
    var result: #returntype
    fill(ref result)
    return result
}

// Right.
func makesInALoop()->Row
{
    var result: #returntype
    parallel for |ref result| index in 64_u64
    {
        result.values[index] = cast(u32, index)
    }

    return result
}

// Right: the task has ended.
func makesInATask()->Row
{
    var result: #returntype
    var group:  Swag.TaskGroup
    group.spawn(func|ref result|() { result.values[0] = 1; })
    assume group.join()
    return result
}
