#global private

#[Swag.Extensible, Swag.Incomplete] // swc-expected-error {{sema_err_extensible_enum_needs_closed_values}}
enum OpenExtensible { First, Second }

#[Swag.Extensible, Swag.EnumFlags] // swc-expected-error {{sema_err_extensible_enum_needs_closed_values}}
enum FlagExtensible { First, Second }
