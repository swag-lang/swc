#global #[Swag.StrictSafety]
#global private
using Core

// 'Swag.Work' starts a task, as 'Swag.Task' does.

func keepsALocal(work: *Swag.Work)
{
    var count = 0
    work.submit(func|ref count|() { count = 1; })     // swc-expected-error {{strict_err_escaping_view}}
}

func readsBeforeTheWait()->s32
{
    var count: s32
    var work:  Swag.Work
    work.submit(func|ref count|() { count = 1; })
    let early = count     // swc-expected-error {{strict_err_lent_storage}}
    work.wait()
    return early
}

// Right.
func readsAfterTheWait()->s32
{
    var count: s32
    var work:  Swag.Work
    work.submit(func|ref count|() { count = 1; })
    work.wait()
    return count
}
