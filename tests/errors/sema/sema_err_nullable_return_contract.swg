#global private

var Storage: s32

func neverReturnsNull(condition: bool)->maybe *s32     // swc-expected-error {{sema_err_nullable_return_contract}}
{
    if condition
    {
        return ref Storage
    }
    return ref Storage
}
