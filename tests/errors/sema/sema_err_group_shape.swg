#global private

// A group has a name, clauses and an empty body.

struct Window
{
    size: u32
}

#[Swag.EndsGroup]
{
    func empty() {}     // swc-expected-error {{sema_err_group_shape}}

    func takes(size: u32)     // swc-expected-error {{sema_err_group_shape}}
        where ends any Window
    {}

    func gives()->u32     // swc-expected-error {{sema_err_group_shape}}
        where ends any Window
    {}

    func short()     // swc-expected-error {{sema_err_group_shape}}
        where ends any Window => 1

    func works()     // swc-expected-error {{sema_err_group_shape}}
        where ends any Window
    {
        Swag.assert(true)
    }

    func generic!{T}()     // swc-expected-error {{sema_err_group_shape}}
        where ends any Window
    {}

    func fails() fail     // swc-expected-error {{sema_err_group_shape}}
        where ends any Window
    {}

    func tests()     // swc-expected-error {{sema_err_group_shape}}
        where #sizeof(Window) == 4
        where ends any Window
    {}
}

impl Window
{
    #[Swag.EndsGroup]
    mtd ofMethod()     // swc-expected-error {{sema_err_group_shape}}
        where ends any Window
    {}
}

#[Swag.EndsGroup]     // swc-expected-error {{sema_err_attribute_usage}}
struct Other {}
