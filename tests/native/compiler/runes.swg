#global private

const Token = #runes("A😀B")

func runeCount(text: [..] const rune)->u64
{
    return text.count
}

func secondRune(text: [..] const rune)->rune
{
    return text[1]
}

#test
{
    #assert(#typeof(Token) == #type [..] const rune)
    Swag.require(Token.count == 3)
    Swag.require(Token[0] == 'A'_rune)
    Swag.require(Token[1] == '😀'_rune)
    Swag.require(Token[2] == 'B'_rune)

    Swag.require(runeCount(#runes("hé")) == 2)
    Swag.require(secondRune(#runes("hé")) == 'é'_rune)
}
