#global namespace GenericCrossFileArgs

#test
{
    discard repeatCount!{-1}()     // swc-expected-error {{sema_err_signed_unsigned}}
}

#test
{
    var box: SizedBox!{0}     // swc-expected-error {{sema_err_generic_struct_where_failed}}
    box.value = 1
}
