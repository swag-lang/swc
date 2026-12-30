#global if #os == Swag.TargetOs.Linux
#global #[Swag.StrictSafety]
#global private

struct Pair
{
    first, second: u64
}

#[Swag.Foreign("c", callconv: Swag.CallConv.C)]
func ofPair(pair: Pair, name: *const u8, last: *const u32)->*const u32
    where result from last

// The System V convention passes Pair in two words. Without a mapping from these
// arguments to the source parameters, the result can show name.
internal func ofPairSaid(pair: Pair, name: *const u8, last: *const u32)->*const u32
    where result from last
{
    #[Swag.Trusted("The system reads the numbers")]
    {
        return ofPair(pair, name, last)     // swc-expected-error {{strict_err_wrong_result}}
    }
}
