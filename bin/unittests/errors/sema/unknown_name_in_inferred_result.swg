#global private

// Two functions whose bodies depend on an unknown name: each body reports it and nobody waits.

func missingInner(value: u32)->u32 => Swag.missingOperation(value)     // swc-expected-error {{sema_err_unknown_symbol}}
func missingOuter(value: u32)      => missingInner(value)

#test
{
    let value = 3_u32
    discard missingOuter(value)
    discard missingInner(value)
}
