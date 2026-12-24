#global private

struct Owner
{
    value: s32
}

impl Owner
{
    mtd opDrop() {}
}

func run(work: #move Swag.MovedFunc!{func||()->s32})->s32 => work()
func lend(work: func||()->s32)->s32 => work()

// The closure cannot be copied.
#test
{
    var owner = Owner{1}
    var work  = func|#move owner|()->s32 => owner.value
    let other = work     // swc-expected-error {{sema_err_cannot_copy_nocopy}}
    discard other
}

// It is not a closure that anything can copy.
#test
{
    var owner = Owner{1}
    discard lend(func|#move owner|()->s32 => owner.value)     // swc-expected-error {{sema_err_cannot_cast}}
}

// A closure that owns nothing is not one that does.
#test
{
    discard run(func()->s32 => 1)     // swc-expected-error {{sema_err_cannot_cast}}
}

// The partitions of a loop share its body.
#test
{
    var owner = Owner{1}
    parallel for |#move owner| i in 4     // swc-expected-error {{sema_err_closure_capture_move_parallel}}
    {
        discard owner.value + cast(s32, i)
    }
}
