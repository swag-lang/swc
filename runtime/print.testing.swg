#global if #command == Swag.CompilerCommand.Test
#global namespace Swag
#global #[Swag.StrictSafety, Swag.NeverLocks]

// The conversions behind 'Swag.print' and the panic messages use names reserved to the runtime.
// These seams let a test read the text they write.

#[Swag.NoDoc]
public func testSignedText(result: [*] u8, value: s64)->[*] u8 => __itoa(result, value)

#[Swag.NoDoc]
public func testUnsignedText(result: [*] u8, value: u64)->[*] u8 => __utoa(result, value)

#[Swag.NoDoc]
public func testFloatText(result: [*] u8, value: f64)->[*] u8 => __ftoa(result, value)
