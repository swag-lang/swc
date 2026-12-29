#global if #os == Swag.TargetOs.Windows
#global private
#global #[Swag.StrictSafety]

#[Swag.Trusted("The slot belongs to the test, which reads it before 'value' ends and clears it")]
#test
{
    let slot = TlsAlloc()
    Swag.require(slot != TLS_OUT_OF_INDEXES)
    defer discard TlsFree(slot)
    Swag.require(TlsGetValue(slot) == null)
    var value = 42
    Swag.require(TlsSetValue(slot, ref value) != 0)
    Swag.require(TlsGetValue(slot) == ref value)
    Swag.require(TlsSetValue(slot, null) != 0)
    Swag.require(TlsGetValue(slot) == null)
}
