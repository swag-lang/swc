#global if #command == Swag.CompilerCommand.Test
#global #[Swag.StrictSafety, Swag.NeverLocks]
#global namespace Swag

// These seams call the runtime printers with space for every possible spelling and its terminator.
// Each result is the index of the null terminator in the caller's buffer.

#[Swag.NoDoc]
public func testSignedText(result: *[32] u8, value: s64)->u64
{
    let first: [*] u8 = ref (deref result)[0]
    return cast(u64, __itoa(first, value) - first)
}

#[Swag.NoDoc]
public func testUnsignedText(result: *[32] u8, value: u64)->u64
{
    let first: [*] u8 = ref (deref result)[0]
    return cast(u64, __utoa(first, value) - first)
}

#[Swag.NoDoc]
public func testFloatText(result: *[64] u8, value: f64)->u64
{
    let first: [*] u8 = ref (deref result)[0]
    return cast(u64, __ftoa(first, value) - first)
}
