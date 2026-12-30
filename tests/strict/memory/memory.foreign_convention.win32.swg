#global if #os == Swag.TargetOs.Windows
#global #[Swag.StrictSafety]
#global private

struct Pair
{
    first, second: u64
}

#[Swag.Foreign("c", callconv: Swag.CallConv.C)]
func ofPair(pair: Pair, name: *const u8, last: *const u32)->*const u32
    where result from last

// The C convention on Windows passes Pair by the address of a caller copy. Without
// a mapping to the source parameters, the result can show that local copy.
internal func ofPairSaid(pair: Pair, name: *const u8, last: *const u32)->*const u32
    where result from last
{
    #[Swag.Trusted("The system reads the numbers")]
    {
        return ofPair(pair, name, last)     // swc-expected-error {{strict_err_escaping_view}}
    }
}
