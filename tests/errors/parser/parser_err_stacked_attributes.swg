#global private

#[Swag.Inline] #[Swag.ConstExpr] func f() {} // swc-expected-error {{parser_err_stacked_attributes}}
func g(#[Swag.Named] #[Swag.Named] value: s32) {} // swc-expected-error {{parser_err_stacked_attributes}}
#[Swag.Inline] public #[Swag.ConstExpr] func h() {} // swc-expected-error {{parser_err_stacked_attributes}}
