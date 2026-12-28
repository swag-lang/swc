#global private

#test
{
    for _ in "a" to 4 {}     // swc-expected-error {{sema_err_invalid_range_type}}
}

#test
{
    for _ in 0 to "a" {}     // swc-expected-error {{sema_err_invalid_range_type}}
}
