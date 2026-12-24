#global private

// An untyped character literal passed to an untyped variadic parameter arrives as a rune, as it
// does when it is cast to 'any': the compile-time 'character' type never reaches run time.

func firstRune(values: ...)->rune
{
    Swag.assert(Swag.kindOf(values[0]) == rune)
    return assume cast (rune, values[0])
}

func kindName(values: ...)->maybe string => Swag.kindOf(values[0]).name

#test
{
    Swag.require(firstRune('A') == 'A')
    Swag.require(firstRune('é') == 'é')
    Swag.require(kindName('z') == "rune")

    let fromLiteral: any = 'x'
    Swag.require(Swag.kindOf(fromLiteral) == rune)
}
