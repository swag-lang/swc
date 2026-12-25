#global private

// A group only says what it ends everywhere: `ends any`, or `ends` with another group.

struct Window
{
    size: u32
}

var g_Window: Window

#[Swag.EndsGroup]
func ofVariable()
    where ends g_Window     // swc-expected-error {{sema_err_group_clause}}
{}

#[Swag.EndsGroup]
func ofThread()
    where ends tls     // swc-expected-error {{sema_err_group_clause}}
{}

#[Swag.EndsGroup]
func ofEffect()
    where ends any Window
    where never locks     // swc-expected-error {{sema_err_group_clause}}
{}

#[Swag.EndsGroup]
func ofValue()
    where drops Window     // swc-expected-error {{sema_err_group_clause}}
{}

#[Swag.EndsGroup]
func ofType()
    where ends any Window.name     // swc-expected-error {{sema_err_missing_struct_member}}
{}
