#global private

// A 'using' lends its names to the file that writes it: that of 'symbol_private_using' serves no other one.
#test
{
    discard FilePrivateShared     // swc-expected-error {{sema_err_unknown_symbol}}
}
