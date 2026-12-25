#global private

// A binary operator that starts a line continues the line above. When it touches what follows, it reads as a
// prefix instead, so it is refused.
#test
{
    var a = 1
    let b = a
        -2     // swc-expected-error {{parser_err_line_start_operator}}
    discard b
}

#test
{
    var a = 1
    let b = a
        &a     // swc-expected-error {{parser_err_line_start_operator}}
    discard b
}

// There is no '++': the line is '+ +i', added to the line above.
#test
{
    var i = 0
    ++i     // swc-expected-error {{parser_err_line_start_operator}}
}

// With a blank after it, or on the line of its operands, the operator is what it looks like.
#test
{
    let a = 1
    let b = a
        - 2
    let c = a -2
    Swag.require(b == -1)
    Swag.require(c == -1)
}
