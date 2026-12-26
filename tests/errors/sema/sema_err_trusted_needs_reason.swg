#global private

#[Swag.Trusted(" ")]     // swc-expected-error {{sema_err_trusted_needs_reason}}
func one() {}

func two()
{
    #[Swag.Trusted("")]     // swc-expected-error {{sema_err_trusted_needs_reason}}
    {
        one()
    }
}

#[Swag.NeedsTrust("")]     // swc-expected-error {{sema_err_trusted_needs_reason}}
func three() {}
