#global private

// Turning a check off inside a function that must prove it would emit no guard, and so
// satisfy the contract without a proof.
#[Swag.Proven(.BoundCheck)]
func firstUnchecked(values: [..] const u8)->u8
{
    #[Swag.Safety(.BoundCheck, false)]     // swc-expected-error {{sema_err_proven_safety_disabled}}
    return values[0]
}

// '.All' covers the proven class too.
#[Swag.Proven(.Overflow)]
func sumUnchecked(a, b: u32)->u32
{
    #[Swag.Safety(.All, false)]     // swc-expected-error {{sema_err_proven_safety_disabled}}
    return a + b
}

// On the declaration itself, after 'Swag.Proven'.
#[Swag.Proven(.BoundCheck), Swag.Safety(.BoundCheck, false)]     // swc-expected-error {{sema_err_proven_safety_disabled}}
func secondUnchecked(values: [..] const u8)->u8
{
    return values[1]
}

// Another class stays free to turn off.
#[Swag.Proven(.BoundCheck)]
func firstChecked(values: [..] const u8)->u8
{
    if values.count == 0
    {
        return 0
    }

    #[Swag.Safety(.Overflow, false)]
    return values[0]
}

// A scope states the contract for every function it declares.
#[Swag.Proven(.BoundCheck)]
impl Scoped
{
    #[Swag.Safety(.BoundCheck, false)]     // swc-expected-error {{sema_err_proven_safety_disabled}}
    func unchecked(values: [..] const u8)->u8 => values[0]
}

struct Scoped {}
