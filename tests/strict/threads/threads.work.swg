#global #[Swag.StrictSafety]
#global private
using Core

// 'Swag.Work' starts a task, as 'Swag.Task' does.

func keepsALocal(work: *Swag.Work)
{
    var count = 0
    work.submit(func|ref count|() { count = 1 })     // swc-expected-error {{strict_err_escaping_view}}
}

func readsBeforeTheWait()->s32
{
    var count: s32
    var work:  Swag.Work
    work.submit(func|ref count|() { count = 1 })
    let early = count     // swc-expected-error {{strict_err_lent_storage}}
    work.wait()
    return early
}

func readsEndedViewAfterTheWait()->s32
{
    var values: Array!{s32}
    values.add(5)
    let before = values.toSlice()
    var work: Swag.Work
    work.submit(func|ref values|() { discard values.popBack() })
    work.wait()
    return before[0]     // swc-expected-error {{strict_err_ended_view}}
}

// Right.
func readsAfterTheWait()->s32
{
    var count: s32
    var work:  Swag.Work
    work.submit(func|ref count|() { count = 1 })
    work.wait()
    return count
}
