#global private

struct Owner
{
    value: s32
}

// The closure has the value now.
#test
{
    var owner = Owner{1}
    let work  = func|#move owner|()->s32 => owner.value
    Swag.require(owner.value == 1)     // swc-expected-error {{sanity_err_use_after_move}}
    Swag.require(work() == 1)
}

// Right: the variable has a new value.
#test
{
    var owner = Owner{1}
    let work  = func|#move owner|()->s32 => owner.value
    owner = Owner{2}
    Swag.require(work() + owner.value == 3)
}

func make()->Swag.MovedFunc!{func||()->s32}
{
    var owner = Owner{1}
    return func|#move owner|()->s32 => owner.value
}

// Right: what the closure owns does not depend on the function that made it.
#test
{
    let work = make()
    Swag.require(work() == 1)
}
