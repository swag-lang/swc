#global internal
#global namespace Formatting

using Core

// Sets the blanks between the pieces of each line.
func arrangeSpaces(model: *Model)
{
    let isStrict = model.options.normalizeHorizontalWhitespace == .Yes
    var previous = NoPiece
    for i in model.count() where not model.pieces[i].removed
    {
        let left = previous
        previous = i
        if left == NoPiece or model.hasBreak(i) or not model.canEditGap(i) or model.pieces[left].frozen
        {
            continue
        }

        if model.pieces[i].comment != .None or model.pieces[left].comment != .None
        {
            continue
        }

        // What no option rules keeps its blank, reduced to one space: alignment comes later.
        let current = model.gapColumns(i)
        let wanted  = spaceBetween(model, left, i)
        if wanted == .Preserve
        {
            if isStrict and current > 1
            {
                model.setSpaces(i, 1)
            }
        }
        else if wanted == .No
        {
            if current != 0
            {
                model.setSpaces(i, 0)
            }
        }
        else if current == 0 or (isStrict and current != 1)
        {
            model.setSpaces(i, 1)
        }
    }
}

// Returns whether a token is an arithmetic, bitwise, relational or logical operator.
func isExpressionOperator(kind: TokenKind)->bool
{
    switch kind
    {
    case .SymPlus, .SymMinus, .SymAsterisk, .SymSlash, .SymPercent:                                       return true
    case .SymAmpersand, .SymPipe, .SymCircumflex, .SymLowerLower, .SymGreaterGreater:                     return true
    case .SymEqualEqual, .SymBangEqual, .SymLess, .SymLessEqual, .SymLessEqualGreater:                    return true
    case .SymGreater, .SymGreaterEqual, .KwdIs, .SymAmpersandAmpersand, .SymPipePipe, .KwdAnd, .KwdOr: return true
    default:                                                                                               return false
    }
}

private func endsItem(kind: TokenKind)->bool => isCloser(kind) or kind == .SymComma or kind == .SymSemiColon

// Returns whether a space stands between two pieces that follow each other.
private func spaceBetween(model: *const Model, left, right: u32)->Toggle
{
    let options = ref model.options
    let a       = ref model.pieces[left]
    let b       = ref model.pieces[right]
    if a.kind == .SymLiteralSuffixStart or b.kind == .SymLiteralSuffixStart
    {
        return .No
    }

    if (a.kind == .SymBang and b.kind == .SymLeftCurly) or (a.kind == .Identifier and b.kind == .SymBang)
    {
        return .No
    }

    if a.has(.GenericArgsOpen) or b.has(.GenericArgsClose)
    {
        return .No
    }

    if a.kind == .SymLeftParen and b.kind == .SymRightParen
    {
        return options.spaceInEmptyParentheses
    }

    if a.kind == .SymLeftCurly and b.kind == .SymRightCurly
    {
        return options.spaceInEmptyBraces
    }

    if b.kind == .SymComma
    {
        return options.spaceBeforeComma
    }

    if a.kind == .SymComma and not endsItem(b.kind)
    {
        let isAttribute = a.has(.AttrComma) and options.spaceAfterAttributeComma != .Preserve
        return isAttribute ? options.spaceAfterAttributeComma : options.spaceAfterComma
    }

    let both = a.roles | b.roles
    if (both & .Arrow) != .Zero
    {
        return options.spaceAroundArrow
    }

    if (both & .FatArrow) != .Zero
    {
        return options.spaceAroundFatArrow
    }

    if (both & (Roles.AssignOp | Roles.InitAssign | Roles.EnumAssign)) != .Zero
    {
        return options.spaceAroundAssignmentOperator
    }

    const Operators = Roles.BinaryOp | Roles.TernaryOp
    if (both & Operators) != .Zero
    {
        let kind = b.has(Operators) ? b.kind : a.kind
        if isExpressionOperator(kind) or kind == .SymQuestion or kind == .SymColon
        {
            return options.spaceAroundBinaryOperators
        }

        // Another word never loses its space.
        return options.spaceAroundBinaryOperators == .Yes ? Toggle.Yes : Toggle.Preserve
    }

    if a.has(.UnaryOp) and (a.kind == .SymMinus or a.kind == .SymPlus or a.kind == .SymTilde or a.kind == .SymAsterisk)
    {
        return options.spaceAfterUnaryOperator
    }

    if b.kind == .SymColon
    {
        if b.has(.DeclColon)
        {
            return options.spaceBeforeColonInDeclarations
        }

        if b.has(.BaseClauseColon)
        {
            return options.spaceBeforeColonInBaseClause
        }

        if b.has(.NamedArgumentColon)
        {
            return options.spaceBeforeColonInNamedArguments
        }
    }

    if a.kind == .SymColon
    {
        if a.has(Roles.DeclColon | Roles.BaseClauseColon)
        {
            return options.spaceAfterColonInDeclarations
        }

        if a.has(.NamedArgumentColon)
        {
            return options.spaceAfterColonInNamedArguments
        }
    }

    if b.has(.AttrOpen)
    {
        return options.spaceBeforeAttributeBracket
    }

    if a.has(.ControlKeyword) and a.kind.isKeyword()
    {
        if b.kind == .SymLeftParen
        {
            let result = spaceBeforeParen(model, right)
            if result != .Preserve
            {
                return result
            }
        }

        if not endsItem(b.kind) and b.kind != .SymColon
        {
            let isGlued = options.spaceAfterKeyword == .No and b.kind == .SymLeftParen
            return options.spaceAfterKeyword == .Preserve ? Toggle.Preserve : isGlued ? Toggle.No : Toggle.Yes
        }
    }

    if a.kind == .SymLeftParen or b.kind == .SymRightParen
    {
        return options.spaceInsideParentheses
    }

    if a.kind == .SymLeftBracket or b.kind == .SymRightBracket
    {
        return options.spaceInsideBrackets
    }

    if (a.kind == .SymLeftCurly and a.has(.LiteralOpen)) or (b.kind == .SymRightCurly and b.has(.LiteralClose))
    {
        return options.spaceInsideBraces
    }

    return .Preserve
}

// Returns whether a space stands between a control keyword and the parenthesis `open`.
//
// A space before any other parenthesis would change what the source means.
private func spaceBeforeParen(model: *const Model, open: u32)->Toggle
{
    switch model.options.spaceBeforeParentheses
    {
    case .Never:                      return .No
    case .Always, .ControlStatements: return .Yes
    case .Functions, .Preserve:       return .Preserve

    case .NonEmpty:
        let next = model.next(open)
        return next == NoPiece or model.pieces[next].kind == .SymRightParen ? Toggle.No : Toggle.Yes
    }
}
