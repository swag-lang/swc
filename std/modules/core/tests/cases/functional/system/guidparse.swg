#global #[Swag.StrictSafety]
#global private

using Swag

#test
{
    var guid64: Guid64
    Swag.require(Guid64.tryParse("0Xabcdef0123456789", ref guid64))
    Swag.require(guid64.value == 0xABCDEF0123456789_u64)
    Swag.require(guid64.toString() == "ABCDEF0123456789")

    let expected = guid64.value
    Swag.require(not Guid64.tryParse("ABCDEF012345678", ref guid64))
    Swag.require(guid64.value == expected)
    Swag.require(not Guid64.tryParse("ABCDEF012345678G", ref guid64))
    Swag.require(guid64.value == expected)
}

#test
{
    var guid128  = expect Guid128.parse("00112233-4455-6677-8899-aabbccddeeff")
    let expected = guid128

    Swag.require(not Guid128.tryParse("001122334455-6677-8899-aabbccddeeff", ref guid128))
    Swag.require(guid128 == expected)
    Swag.require(not Guid128.tryParse("00112233-4455-6677-8899-aabbccddeefg", ref guid128))
    Swag.require(guid128 == expected)
}

// The bytes of an identifier make the same identifier again.
#test
{
    let id   = expect Guid128.parse("00112233-4455-6677-8899-aabbccddeeff")
    let same = Guid128.fromBytes([0_u8, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF])
    Swag.require(same == id)
    Swag.require(Guid128.fromBytes(id.bytes) == id)
}
