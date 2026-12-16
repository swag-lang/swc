#global private

namespace Space
{
    const Value = 1
}

enum Mode
{
    A
}

struct Draw
{
    count: u32
}

struct Renderer
{
    n: u32
}

// A namespace, a struct and an enum are scopes that 'using' can import.
func okScopes()
{
    using Space
    using Draw
    using Mode
}

// A value is not a scope: it must be reported, never reinterpreted as a symbol map.
internal impl Renderer
{
    mtd badParameter(d: *Draw) fail
    {
        using d     // swc-expected-error {{sema_err_using_not_scope}}
        let q = 3
    }

    mtd badLocal() fail
    {
        var v: Draw
        using v     // swc-expected-error {{sema_err_using_not_scope}}
        let q = 3
    }
}
