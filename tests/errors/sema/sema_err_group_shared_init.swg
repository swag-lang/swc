#global private

// Every invocation of a workgroup starts at once, so none of them can give the first value.

groupshared var Total: u32 = 4     // swc-expected-error {{sema_err_group_shared_init}}
