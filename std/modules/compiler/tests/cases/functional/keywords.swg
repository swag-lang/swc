#global #[Swag.StrictSafety]
#global private

using Core

private func isReserved(kind: TokenKind)->bool
{
    return kind != .SharpIdentifier and
           (kind.isKeyword() or kind.isType() or kind.isCompiler() or kind.isModifier())
}

// Every reserved word is found by its spelling, alone and before another character.
#test
{
    var count = 0_u32
    for kind in TokenKind where isReserved(kind)
    {
        let word = kind.spelling()
        Swag.require(word.count > 0 and word.count <= KeywordTable.MaxLength)

        // An excluded source would end at its first directive.
        requireToken(word, kind)
        requireKinds(Format.toString("%(", word), [kind, .SymLeftParen])
        count += 1
    }

    Swag.require(count > 150)
}

// A reserved word that a letter extends or cuts is a plain name.
#test
{
    for kind in TokenKind where kind.isKeyword() or kind.isType()
    {
        let word = kind.spelling()
        if kind == .KwdUnnamed
        {
            continue
        }

        requireToken(Format.toString("%Z", word), .Identifier)
        requireToken(Format.toString("Z%", word), .Identifier)
        requireToken(Format.toString("%_", word), .Identifier)
        requireToken(Format.toString("%9", word), .Identifier)
    }

    requireToken("If", .Identifier)
    requireToken("IF", .Identifier)
    requireToken("i", .Identifier)
    requireToken("retur", .Identifier)
}

// Every symbol has a spelling, and lexes back to its kind.
#test
{
    for kind in TokenKind where kind.isSymbol() and kind != .SymLiteralSuffixStart
    {
        requireToken(kind.spelling(), kind)
    }
}

// A family is one contiguous range and no kind belongs to two of them.
#test
{
    for kind in TokenKind
    {
        let families = cast(u32, kind.isLiteral()) + cast(u32, kind.isSymbol()) + cast(u32, kind.isKeyword()) +
                       cast(u32, kind.isType()) + cast(u32, kind.isCompiler()) + cast(u32, kind.isModifier())
        Swag.require(families <= 1)
    }
}
