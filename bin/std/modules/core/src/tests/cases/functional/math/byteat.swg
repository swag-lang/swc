#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

#test
{
    #static if #safety(Swag.SafetyWhat.BoundCheck)
    {
        var byteIndex   = 1_u64
        var wordIndex   = 8_u64
        let byteFailure = Swag.catchPanic(func|ref byteIndex|() { discard Math.byteAt(0xA5_u8, byteIndex) })
        let wordFailure = Swag.catchPanic(func|ref wordIndex|() { discard Math.byteAt(0x0123456789ABCDEF_u64, wordIndex) })

        Swag.require(byteFailure.raised and byteFailure.message() == "byte index is out of range")
        Swag.require(wordFailure.raised and wordFailure.message() == "byte index is out of range")
    }
}
