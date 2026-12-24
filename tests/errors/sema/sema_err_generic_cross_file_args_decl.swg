#global namespace GenericCrossFileArgs

// The callers live in 'sema_err_generic_cross_file_args_use.swg'. Each failure must be
// reported there, at the generic argument, not resolved against this file's syntax tree.
func repeatCount!{Count: u64}()->u64 => Count

struct SizedBox!{Size: s32}
    where Size > 0
{
    value: s32
}
