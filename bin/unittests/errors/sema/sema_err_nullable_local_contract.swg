#global private

var Storage: s32

func neverStoresNull()->s32
{
    var value: maybe *s32 = ref Storage     // swc-expected-error {{sema_err_nullable_local_contract}}
    if value == null
    {
        return 0
    }
    return deref value
}
