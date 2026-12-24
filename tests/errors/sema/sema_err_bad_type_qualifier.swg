#global private

var A: maybe const bool     // swc-expected-error {{sema_err_bad_type_qualifier}}
var B: const bool           // swc-expected-error {{sema_err_bad_type_qualifier}}
var C: maybe bool           // swc-expected-error {{sema_err_bad_type_qualifier}}
