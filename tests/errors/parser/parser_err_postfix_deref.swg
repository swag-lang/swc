#global private

// 'deref' reads and writes through a pointer. Empty brackets after an expression do not.
#test
{
    var number = 1
    let ptr    = ref number
    let value  = ptr[]     // swc-expected-error {{parser_err_postfix_deref}}
    ptr[] = 2     // swc-expected-error {{parser_err_postfix_deref}}
    Swag.require(deref ptr == 1 and value == 1)
}
