using Swag, Core

// A fixed sweep of every function is folded into one 64-bit hash per function. The recorded values
// were produced on Linux x86-64 in the release and the devmode program configurations, which agree.
// Any other host, compiler or configuration that disagrees has found a determinism bug, and the
// failure message names the function and prints the hash it computed.

const Count = 4096_u32

// Counts a mismatch and prints the hash that was computed, so that one run reports every function.
func requireHash(mismatches: *u32, name: string, got, expected: u64)
{
    if got != expected
    {
        Console.print("HASH ", name, " 0x", hex64(got), " expected 0x", hex64(expected), "\n")
        deref mismatches += 1
    }
}

#test
{
    var mismatches = 0_u32
    requireHash(ref mismatches, "sin", hashUnary(ref Det.sin, Count, 1000), 0xE9E3A0944D5D9557)
    requireHash(ref mismatches, "cos", hashUnary(ref Det.cos, Count, 1001), 0xA072E5AF1229197A)
    requireHash(ref mismatches, "tan", hashUnary(ref Det.tan, Count, 1002), 0x38380803862C6A2E)
    requireHash(ref mismatches, "asin", hashUnary(ref Det.asin, Count, 1003), 0x1C74D2285D7958D4)
    requireHash(ref mismatches, "acos", hashUnary(ref Det.acos, Count, 1004), 0xA472E9F3464B7D50)
    requireHash(ref mismatches, "atan", hashUnary(ref Det.atan, Count, 1005), 0xE5AC141314315AE1)
    requireHash(ref mismatches, "sinh", hashUnary(ref Det.sinh, Count, 1006), 0x438023D6224BA5FF)
    requireHash(ref mismatches, "cosh", hashUnary(ref Det.cosh, Count, 1007), 0xD39C106CC21C36B8)
    requireHash(ref mismatches, "tanh", hashUnary(ref Det.tanh, Count, 1008), 0xDD8C626D4D7D3444)
    requireHash(ref mismatches, "asinh", hashUnary(ref Det.asinh, Count, 1009), 0xD14436277ED1B98B)
    requireHash(ref mismatches, "acosh", hashUnary(ref Det.acosh, Count, 1010), 0xAFFAEC76BFE8088E)
    requireHash(ref mismatches, "atanh", hashUnary(ref Det.atanh, Count, 1011), 0x886B56925ADD74CD)
    requireHash(ref mismatches, "exp", hashUnary(ref Det.exp, Count, 1012), 0x8BD7A75F2B908E24)
    requireHash(ref mismatches, "exp2", hashUnary(ref Det.exp2, Count, 1013), 0x7827FFBA71F06B63)
    requireHash(ref mismatches, "log", hashUnary(ref Det.log, Count, 1014), 0xD30D91A503690089)
    requireHash(ref mismatches, "log2", hashUnary(ref Det.log2, Count, 1015), 0x6647720FF84557BE)
    requireHash(ref mismatches, "sqrt", hashUnary(ref Det.sqrt, Count, 1016), 0xD70C21B2FA98D874)
    requireHash(ref mismatches, "inverseSqrt", hashUnary(ref Det.inverseSqrt, Count, 1017), 0x7727F973E0E5DC18)
    requireHash(ref mismatches, "floor", hashUnary(ref Det.floor, Count, 1018), 0x2CBD35BA5B75EE5B)
    requireHash(ref mismatches, "ceil", hashUnary(ref Det.ceil, Count, 1019), 0x11B1A26F0F87F03F)
    requireHash(ref mismatches, "trunc", hashUnary(ref Det.trunc, Count, 1020), 0x5A1DA81F3396D75B)
    requireHash(ref mismatches, "round", hashUnary(ref Det.round, Count, 1021), 0x187C5748A915A450)
    requireHash(ref mismatches, "roundEven", hashUnary(ref Det.roundEven, Count, 1022), 0xB847FD7CE67804D2)
    requireHash(ref mismatches, "fract", hashUnary(ref Det.fract, Count, 1023), 0x393C524D19E241AD)
    requireHash(ref mismatches, "atan2", hashBinary(ref Det.atan2, Count, 2000), 0x51666690D8E3A2F4)
    requireHash(ref mismatches, "pow", hashBinary(ref Det.pow, Count, 2001), 0x20478797DB35BE8A)
    Swag.require(mismatches == 0)
}

// A binary32 value that is not a number must hash like any other NaN.
#test
{
    var a: FnvHash
    var b: FnvHash
    a.mixFloat(Det.f32FromBits(0x7FC00000))
    b.mixFloat(Det.f32FromBits(0xFFC12345))
    Swag.require(a.state == b.state)
}
