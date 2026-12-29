#global #[Swag.StrictSafety]
#global private
using Core

// `waitUnlessCancelled` can return while the task still runs, so it ends no loan.

func early()
{
    var total = 0_u32
    var task: Swag.Task!{u32}
    task.submit(func|ref total|()->u32
    {
        total += 1
        return 0
    })

    discard task.waitUnlessCancelled()
    total += 1     // swc-expected-error {{strict_err_lent_storage}}
}

// Right: `wait` returns when the task is done.
func done()
{
    var total = 0_u32
    var task: Swag.Task!{u32}
    task.submit(func|ref total|()->u32
    {
        total += 1
        return 0
    })

    discard task.wait()
    total += 1
}
