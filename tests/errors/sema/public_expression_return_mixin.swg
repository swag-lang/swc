#[Swag.Mixin]
func emit()
{
    func published() => 5 // swc-expected-error {{parser_err_public_expression_return}}
}

public { emit() }
