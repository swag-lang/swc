#global private

// Only a clause `ends` names a group: it is no function that something can call, and it has no address.

struct Window
{
    size: u32
}

#[Swag.EndsGroup]
func released()
    where ends any Window
{}

func works()
    where ends released
{}

func calls()
{
    released()                     // swc-expected-error {{sema_err_group_use}}
    let one = released             // swc-expected-error {{sema_err_group_use}}
    let two = ref released         // swc-expected-error {{sema_err_group_use}}
    let run: func() = released     // swc-expected-error {{sema_err_group_use}}
}

alias Other = released     // swc-expected-error {{sema_err_group_use}}
