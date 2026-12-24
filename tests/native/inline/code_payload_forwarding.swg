#global private

// The code of a caller resolves its names in the caller, however many macros forward it.

#[Swag.Macro]
func injectWithValue(stmt: #code(v: s32))
{
    #inject(stmt, v = 3_s32)
}

#[Swag.Macro]
func forwardInBlock(stmt: #code(value: s32))
{
    let hidden = "macro local"
    discard hidden
    injectWithValue() #code(v) { #inject(stmt, value = v) }
}

#[Swag.Macro]
func forwardTwice(stmt: #code(value: s32))
{
    let hidden = "outer macro local"
    discard hidden
    forwardInBlock() #code(value) { #inject(stmt, value = value + 1) }
}

#[Swag.Macro]
func injectOnce(stmt: #code)
{
    let hidden = "inner macro local"
    discard hidden
    #inject(stmt)
}

#[Swag.Macro]
func forwardAsArgument(stmt: #code)
{
    let hidden = "macro local"
    discard hidden
    injectOnce(stmt)
}

#[Swag.NoInline]
func sumForwarded(hidden: s32)->s32
{
    var result: s32
    forwardInBlock()
    {
        let sum: s32 = hidden + value
        result = sum
    }
    return result
}

#[Swag.NoInline]
func sumForwardedTwice(hidden: s32)->s32
{
    var result: s32
    forwardTwice()
    {
        let sum: s32 = hidden + value
        result = sum
    }
    return result
}

#[Swag.NoInline]
func addForwardedArgument(hidden: s32)->s32
{
    var result = 1_s32
    forwardAsArgument()
    {
        result += hidden
    }
    return result
}

#test
{
    Swag.require(sumForwarded(4) == 7)
    Swag.require(sumForwardedTwice(4) == 8)
    Swag.require(addForwardedArgument(4) == 5)
}

struct Digits
{
    values: [3] s32
}

impl Digits
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: s32, index: u64))
    {
        let hidden = "visitor local"
        discard hidden
        for digit, position in .values
        {
            injectVisited() #code { #inject(stmt, item = digit, index = position) }
        }
    }

    #[Swag.Macro]
    func injectVisited(stmt: #code)
    {
        let hidden = "nested visitor local"
        discard hidden
        #inject(stmt)
    }
}

#[Swag.NoInline]
func sumVisited(digits: Digits, hidden: s32)->s32
{
    var result: s32
    for digit in digits
    {
        result += digit * hidden
    }
    return result
}

#test
{
    Swag.require(sumVisited({[1, 2, 3]}, 10) == 60)
}
