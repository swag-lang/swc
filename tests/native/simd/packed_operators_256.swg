#global private

alias ByteVector       = #simd [32] u8
alias SignedByteVector = #simd [32] s8
alias WordVector       = #simd [16] s16
alias DwordVector      = #simd [8] s32

#[Swag.CallingConvention(.C), Swag.NoInline]
func addByteScalar(value: ByteVector, amount: u8)->ByteVector => value + amount

#[Swag.CallingConvention(.WindowsX64), Swag.NoInline]
func invertBytes(value: ByteVector)->ByteVector => ~value

#[Swag.CallingConvention(.C), Swag.NoInline]
func shiftBytes(value: ByteVector, amount: u32)->ByteVector => value << amount

#[Swag.CallingConvention(.WindowsX64), Swag.NoInline]
func shiftBytesImmediate(value: ByteVector)->ByteVector => value >> 3

#[Swag.CallingConvention(.C), Swag.NoInline]
func multiplySignedBytes(value: SignedByteVector, factor: s8)->SignedByteVector => value * factor

#[Swag.CallingConvention(.WindowsX64), Swag.NoInline]
func shiftSignedBytes(value: SignedByteVector, amount: u32)->SignedByteVector => value >> amount

#[Swag.CallingConvention(.WindowsX64), Swag.NoInline]
func shiftSignedWords(value: WordVector, amount: u32)->WordVector => value >> amount

#[Swag.CallingConvention(.C), Swag.NoInline]
func shiftSignedWordsImmediate(value: WordVector)->WordVector => value >> 3

#[Swag.CallingConvention(.WindowsX64), Swag.NoInline]
func shiftSignedDwords(value: DwordVector, amount: u32)->DwordVector => value >> amount

#[Swag.CallingConvention(.C), Swag.NoInline]
func shiftSignedDwordsImmediate(value: DwordVector)->DwordVector => value >> 3

#test
{
    var input: [32] u8
    for lane in 32
    {
        input[lane] = cast(u8, lane * 7 + 3)
    }

    var packed   = cast(ByteVector, input)
    let plus     = cast([32] u8, addByteScalar(packed, 51))
    let inverted = cast([32] u8, invertBytes(packed))
    let right    = cast([32] u8, shiftBytesImmediate(packed))
    for lane in 32
    {
        Swag.require(plus[lane] == ((cast(u32, input[lane]) + 51) & 0xFF))
        Swag.require(inverted[lane] == 255 - input[lane])
        Swag.require(right[lane] == input[lane] >> 3)
    }

    for amount in [0_u32, 1, 3, 7, 8, 16, 31, 63, 255]
    {
        let shifted = cast([32] u8, shiftBytes(packed, amount))
        for lane in 32
        {
            let expected = amount < 8 ? (cast(u32, input[lane]) << amount) & 0xFF : 0
            Swag.require(shifted[lane] == expected)
        }
    }
}

#test
{
    var input: [32] s8
    for lane in 32
    {
        input[lane] = cast(s8, cast(s32, lane) * 7 - 117)
    }

    var packed   = cast(SignedByteVector, input)
    let products = cast([32] s8, multiplySignedBytes(packed, 5))
    for lane in 32
    {
        let product = cast(s32, input[lane]) * 5
        Swag.require((cast(s32, products[lane]) & 0xFF) == (product & 0xFF))
    }

    for amount in [0_u32, 1, 3, 7, 8, 15, 16, 31, 63, 255]
    {
        let shifted = cast([32] s8, shiftSignedBytes(packed, amount))
        for lane in 32
        {
            let value    = cast(s32, input[lane])
            let expected = amount < 8 ? value >> amount : (value < 0 ? -1 : 0)
            Swag.require(shifted[lane] == expected)
        }
    }
}

#test
{
    var words:  [16] s16
    var dwords: [8] s32
    for lane in 16
    {
        words[lane] = cast(s16, cast(s32, lane) * 843 - 6000)
    }
    for lane in 8
    {
        dwords[lane] = cast(s32, lane) * 836451 - 3300000
    }

    let packedWords    = cast(WordVector, words)
    let packedDwords   = cast(DwordVector, dwords)
    let wordImmediate  = cast([16] s16, shiftSignedWordsImmediate(packedWords))
    let dwordImmediate = cast([8] s32, shiftSignedDwordsImmediate(packedDwords))
    for lane in 16
    {
        Swag.require(wordImmediate[lane] == words[lane] >> 3)
    }
    for lane in 8
    {
        Swag.require(dwordImmediate[lane] == dwords[lane] >> 3)
    }

    for amount in [0_u32, 1, 3, 7, 15, 16, 31, 32, 63, 255]
    {
        let wordDynamic  = cast([16] s16, shiftSignedWords(packedWords, amount))
        let dwordDynamic = cast([8] s32, shiftSignedDwords(packedDwords, amount))
        for lane in 16
        {
            let value    = cast(s32, words[lane])
            let expected = amount < 16 ? value >> amount : (value < 0 ? -1 : 0)
            Swag.require(wordDynamic[lane] == expected)
        }
        for lane in 8
        {
            let value    = dwords[lane]
            let expected = amount < 32 ? value >> amount : (value < 0 ? -1 : 0)
            Swag.require(dwordDynamic[lane] == expected)
        }
    }
}
