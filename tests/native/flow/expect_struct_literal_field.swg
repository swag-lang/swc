#global private

// A handler inside a struct literal field opens its error scope, even when no other statement of
// the function defers an action.

struct ExpectFieldPair
{
    a: u32
    b: u32
}

#[Swag.NoInline]
func expectFieldOne(x: u32)->u32 fail
{
    return x
}

#[Swag.NoInline]
func expectFieldCreate()->ExpectFieldPair
{
    let values: [2] u32 = [1, 2]
    return {a: 1, b: expect expectFieldOne(values[0])}
}

#test
{
    let pair = expectFieldCreate()
    Swag.require(pair.a == 1 and pair.b == 1)
}
