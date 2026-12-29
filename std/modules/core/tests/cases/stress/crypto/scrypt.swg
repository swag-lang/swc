#global #[Swag.StrictSafety]
#global private

using Swag

#[Swag.TestTag("stress")]
#test
{
    let expected = hexBytes("fdbabe1c9d3472007856e7190d01e9fe7c6ad7cbc8237830e77376634b3731622eaf30d92e22a3886ff109279d9830dac727afb94a83ee6d8360cbdfa2cc0640")
    var output: [64] u8
    expect Crypto.scrypt("password", "NaCl", 1024, 8, 16, 32 * 1024 * 1024, output)
    Swag.require(Crypto.constantTimeEqual(output, expected.toSlice()))
}
