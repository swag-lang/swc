// 

#global private

func stringEq(a: string, b: string)->bool
{
    return a == b
}

func stringNe(a: string, b: string)->bool
{
    return a != b
}

#[Swag.NoInline]
func classifyLiteral(value: maybe string)->u8
{
    if value == ""
    {
        return 1
    }
    if "x" == value
    {
        return 2
    }
    if value == "é1"
    {
        return 3
    }
    if value == "shade"
    {
        return 4
    }
    if value == "123456789"
    {
        return 5
    }
    if "0123456789abcdef" != value
    {
        return 0
    }
    return 6
}

#test
{
    Swag.require(stringEq("toto", "toto"))
    Swag.require(not stringEq("toto", "titi"))
    Swag.require(stringNe("toto", "titi"))
    Swag.require(not stringNe("toto", "toto"))
}

#test
{
    Swag.require(classifyLiteral(null) == 1)
    Swag.require(classifyLiteral("") == 1)
    Swag.require(classifyLiteral("x") == 2)
    Swag.require(classifyLiteral("é1") == 3)
    Swag.require(classifyLiteral("é2") == 0)
    Swag.require(classifyLiteral("shade") == 4)
    Swag.require(classifyLiteral("shady") == 0)
    Swag.require(classifyLiteral("123456789") == 5)
    Swag.require(classifyLiteral("1234567890") == 0)
    Swag.require(classifyLiteral("0123456789abcdef") == 6)
    Swag.require(classifyLiteral("0123456789abcdeg") == 0)
}
