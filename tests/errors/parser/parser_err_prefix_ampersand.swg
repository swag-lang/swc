#global private

// '&' is the binary bit-AND only. Taking an address is 'ref'.
func takeAddress(value: s32)->*s32
{
    var local = value
    return &local     // swc-expected-error {{parser_err_prefix_ampersand}}
}

func bitAnd(a, b: u32)->u32 => a & b

#test
{
    var number = 1
    let ptr    = &number     // swc-expected-error {{parser_err_prefix_ampersand}}
    Swag.require(bitAnd(3, 1) == 1)
}
