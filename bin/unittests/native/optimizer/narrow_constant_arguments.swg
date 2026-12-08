#global private

// A byte, word, or bool literal passed to a call is loaded straight into its argument register.
// The callee reads only the argument's own width, whatever the register holds above it.

#[Swag.NoInline]
func applyOperator(left, right: u64, operator: u8)->u64
{
    switch operator
    {
    case '+':
        return left + right
    case '*':
        return left * right
    }

    return left * 10 + right
}

#[Swag.NoInline]
func pick(first, second: u64, takeFirst: bool)->u64 => takeFirst ? first : second

#[Swag.NoInline]
func shiftedWord(value: u64, shift: u16, mark: s8)->s64 => cast(s64, value << shift) + mark

#test
{
    Swag.require(applyOperator(6, 7, '+') == 13)
    Swag.require(applyOperator(6, 7, '*') == 42)
    Swag.require(applyOperator(6, 7, '|') == 67)
    Swag.require(pick(3, 4, true) == 3)
    Swag.require(pick(3, 4, false) == 4)
    Swag.require(shiftedWord(5, 3, -1) == 39)
    Swag.require(shiftedWord(1, 40, 127) == (1_s64 << 40) + 127)
}
