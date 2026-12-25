#global private

// A group cannot list itself, at once or through another one.

struct Window
{
    size: u32
}

#[Swag.EndsGroup]
func alone()
    where ends alone     // swc-expected-error {{sema_err_group_circle}}
{}

#[Swag.EndsGroup]
func one()
    where ends two
{}

#[Swag.EndsGroup]
func two()
    where ends three
{}

#[Swag.EndsGroup]
func three()
    where ends any Window
    where ends one     // swc-expected-error {{sema_err_group_circle}}
{}
