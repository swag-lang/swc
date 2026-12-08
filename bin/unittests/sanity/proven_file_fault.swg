#global #[Swag.Proven(.BoundCheck)]
#global private

// The file requires every bound check proven: a read no test decided is rejected.
func fileUntestedRead(values: [..] const s32, index: u64)->s32
{
    return values[index]     // swc-expected-error {{sanity_err_unproven_guard}}
}

// A scope adds its own class: the borrow of an unchecked decrement is rejected too.
#[Swag.Proven(.Overflow)]
impl Scoped
{
    func decrement(value: u32)->u32
    {
        return value - 1     // swc-expected-error {{sanity_err_unproven_guard}}
    }
}

struct Scoped {}

// Only a function the program reaches is compiled, and so judged.
#test
{
    let values = [1, 2, 3, 4]
    Swag.require(fileUntestedRead(values, 1) == 2)
    Swag.require(Scoped.decrement(3) == 2)
}
