#global public

func inherited() => 5 // swc-expected-error {{parser_err_public_expression_return}}

public func unused!{T}(value: T) => value // swc-expected-error {{parser_err_public_expression_return}}

struct Box!{T} { value: T }
impl Box
{
    mtd const read() => .value // swc-expected-error {{parser_err_public_expression_return}}
}

internal namespace Reduced
{
    public
    {
        func visible() => 5 // swc-expected-error {{parser_err_public_expression_return}}
    }
}
