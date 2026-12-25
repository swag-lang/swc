// Files have no order, so a '#run' cannot change a variable that a '#run' of another file uses.
// The '#run' of one file run in the order they are written.

#global internal

var g_SharedByTwoFiles: s32

var g_OwnedByOneFile: s32

// swc-expected-error@(+1) {{sema_err_run_shared_variable}}
#run
{
    g_SharedByTwoFiles = g_SharedByTwoFiles * 10 + FirstDigit
}

#run
{
    g_OwnedByOneFile = 1
}

#run
{
    g_OwnedByOneFile += 1
}
