#global namespace Usd

using Core

// Nesting of calls and lists, and of variables whose value is an expression.
private const MaxExpressionDepth = 64_u32

// Steps of one evaluation, and bytes of the strings it makes: a variable that repeats another one,
// which repeats another one, grows without end.
private const MaxExpressionWork = 1_u64 << 20

// Steps of all the evaluations of a stage.
const MaxStageExpressionWork = 1_u64 << 26

private enum ExpressionKind: u8
{
    None
    Bool
    Integer
    Text
    List
}

private struct ExpressionValue
{
    kind:    ExpressionKind
    integer: s64     // Zero or one for a boolean.
    text:    String
    items:   Array!{ExpressionValue}
}

private enum ExpressionNodeKind: u8
{
    Constant
    Variable     // `name`, with its fallback in `children` when it has one.
    Text         // Parts to join: constants, and variables to replace.
    List
    Call     // Function `name`.
}

private struct ExpressionNode
{
    kind:     ExpressionNodeKind
    value:    ExpressionValue
    name:     String
    children: Array!{u32}
}

// The syntax of an expression. The last node is the whole expression.
private struct ExpressionParser
{
    text:  string
    at:    u64
    depth: u32
    nodes: Array!{ExpressionNode}
}

private struct ExpressionEvaluator
{
    variables: [..] const DictionaryEntry
    pending:   Array!{String}     // Variables whose expression is being evaluated.
    work:      u64
    stageWork: *u64
}

// Reports whether `text`, an asset path or the name of a variant, is an expression to evaluate.
func isExpression(text: string)->bool
{
    return text.count > 2 and text[0] == '`' and text[text.count - 1] == '`'
}

// Evaluates an expression that gives a string, with the `expressionVariables` in `variables`.
// The result is empty for `None`. `work` counts the steps of a stage.
func evaluateExpression(text: string, variables: [..] const DictionaryEntry, work: *u64)->String fail
{
    var evaluator = ExpressionEvaluator{variables: variables, stageWork: work}
    let result    = try evaluator.evaluateText(text)
    if result.kind != .Text and result.kind != .None
    {
        fail invalidError("the expression gives no string")
    }

    return result.text
}

private impl ExpressionParser
{
    mtd const peek()->u8 => .at < .text.count ? .text[.at] : 0

    mtd accept(char: u8)->bool
    {
        if .peek() != char
        {
            return false
        }

        .at += 1
        return true
    }

    mtd require(char: u8) fail
    {
        if not .accept(char)
        {
            fail invalidError("the expression misses a '%' at character %", cast(rune, char), .at)
        }
    }

    mtd skipSpaces()
    {
        while .peek() == ' ' or .peek() == '\t' or .peek() == '\n' or .peek() == '\r'
        {
            .at += 1
        }
    }

    mtd add(node: ExpressionNode)->u32
    {
        .nodes.add(node)
        return cast(u32, .nodes.count - 1)
    }

    // Reads an identifier, empty when there is none.
    mtd readName()->string
    {
        func isLetter(char: u8)->bool => char == '_' or (char >= 'a' and char <= 'z') or (char >= 'A' and char <= 'Z')

        let start = .at
        while isLetter(.peek()) or (.at > start and .peek() >= '0' and .peek() <= '9')
        {
            .at += 1
        }

        return .text[start until .at]
    }

    mtd readInteger()->u32 fail
    {
        let isNegative = .accept('-')
        let start      = .at
        var magnitude  = 0_u64
        while .peek() >= '0' and .peek() <= '9'
        {
            let digit = cast(u64, .peek() - '0')
            if magnitude > (cast(u64, Swag.S64.Max) - digit) / 10 and
               not (isNegative and magnitude == cast(u64, Swag.S64.Max) / 10 and digit == 8)
            {
                fail invalidError("the expression has an integer out of range at character %", start)
            }

            magnitude = magnitude * 10 + digit
            .at       += 1
        }

        if .at == start
        {
            fail invalidError("the expression is not valid at character %", start)
        }

        let number = isNegative ? cast #wrap(s64, 0 - #wrap magnitude) : cast(s64, magnitude)
        return .add(ExpressionNode{kind: .Constant, value: ExpressionValue{kind: .Integer, integer: number}})
    }

    // Reads the rest of a variable, after `${`.
    mtd readVariable()->u32 fail
    {
        var node = ExpressionNode{kind: .Variable, name: .readName()}
        if node.name.isEmpty()
        {
            fail invalidError("the expression needs the name of a variable at character %", .at)
        }

        if .accept(':')
        {
            node.children.add(try .readConstant())
        }

        try .require('}')
        return .add(node)
    }

    // Reads a string. A constant one cannot refer to variables.
    mtd readText(isConstant: bool)->u32 fail
    {
        let quote = .peek()
        var node  = ExpressionNode{kind: .Text}
        var part  = ExpressionValue{kind: .Text}
        .at += 1
        while not .accept(quote)
        {
            if .at >= .text.count
            {
                fail invalidError("the expression misses a '%' at character %", cast(rune, quote), .at)
            }

            if .peek() == '$' and .at + 1 < .text.count and .text[.at + 1] == '{'
            {
                if isConstant
                {
                    fail invalidError("the expression refers to a variable in a fallback at character %", .at)
                }

                .at += 2
                node.children.add(.add(ExpressionNode{kind: .Constant, value: part}))
                node.children.add(try .readVariable())
                part.text.clear()
                continue
            }

            var char = .peek()
            .at += 1
            if char == '\\' and .at < .text.count
            {
                char = .peek()
                .at  += 1
                switch char
                {
                case 'n': char = '\n'
                case 't': char = '\t'
                case 'r': char = '\r'
                default:  break
                }
            }

            part.text.append(char)
        }

        if node.children.isEmpty()
        {
            return .add(ExpressionNode{kind: .Constant, value: part})
        }

        node.children.add(.add(ExpressionNode{kind: .Constant, value: part}))
        return .add(node)
    }

    // Reads the items of a list, after its bracket.
    mtd readList(isConstant: bool)->u32 fail
    {
        var node = ExpressionNode{kind: .List}
        if .accept(']')
        {
            return .add(node)
        }

        for
        {
            if .peek() == '['
            {
                fail invalidError("the expression has a list in a list at character %", .at)
            }

            node.children.add(isConstant ? try .readConstant() : try .readExpression())
            if not .accept(',')
            {
                break
            }

            .skipSpaces()
        }

        try .require(']')
        return .add(node)
    }

    // Reads the fallback of a variable, which depends on nothing.
    mtd readConstant()->u32 fail
    {
        let char = .peek()
        switch char
        {
        case '"', '\'':
            return try .readText(isConstant: true)

        case '[':
            .at += 1
            return try .readList(isConstant: true)

        default:
            break
        }

        if char == '-' or (char >= '0' and char <= '9')
        {
            return try .readInteger()
        }

        let start = .at
        let name  = .readName()
        if name == "true" or name == "True" or name == "false" or name == "False"
        {
            let isTrue = name == "true" or name == "True"
            return .add(ExpressionNode{kind: .Constant, value: ExpressionValue{kind: .Bool, integer: isTrue ? 1 : 0}})
        }

        fail invalidError("the expression is not valid at character %", start)
    }

    mtd readCall(name: string)->u32 fail
    {
        var least = 2_u64
        var most  = 2_u64
        switch name
        {
        case "if":
            most = 3

        case "and", "or":
            most = Swag.U64.Max

        case "not", "len":
            least = 1
            most  = 1

        case "defined":
            least = 1
            most  = Swag.U64.Max

        case "eq", "neq", "lt", "leq", "gt", "geq", "contains", "at":
            break

        default:
            fail invalidError("the expression calls the unknown function \"%\"", name)
        }

        var node = ExpressionNode{kind: .Call, name: name}
        try .require('(')
        .skipSpaces()
        while .peek() != ')'
        {
            node.children.add(try .readExpression())
            .skipSpaces()
            if not .accept(',')
            {
                break
            }

            .skipSpaces()
        }

        try .require(')')
        if node.children.count < least or node.children.count > most
        {
            fail invalidError("the expression calls \"%\" with % arguments", name, node.children.count)
        }

        return .add(node)
    }

    mtd readExpression()->u32 fail
    {
        if .depth >= MaxExpressionDepth
        {
            fail invalidError("the expression is nested too deep")
        }

        .depth += 1
        defer .depth -= 1

        if .peek() == '$' and .at + 1 < .text.count and .text[.at + 1] == '{'
        {
            .at += 2
            return try .readVariable()
        }

        switch .peek()
        {
        case '"', '\'':
            return try .readText(isConstant: false)

        case '[':
            .at += 1
            return try .readList(isConstant: false)

        default:
            break
        }

        let start = .at
        let name  = .readName()
        if name == "None" or name == "none"
        {
            return .add(ExpressionNode{kind: .Constant})
        }

        if name.count
        {
            .skipSpaces()
            if .peek() == '('
            {
                return try .readCall(name)
            }
        }

        .at = start
        return try .readConstant()
    }
}

private impl ExpressionEvaluator
{
    // Evaluates an expression with its back quotes.
    mtd evaluateText(text: string)->ExpressionValue fail
    {
        try .charge(text.count)
        var parser = ExpressionParser{text: text[1 until text.count - 1]}
        let root   = try parser.readExpression()
        if parser.at != parser.text.count
        {
            fail invalidError("the expression does not end at character %", parser.at)
        }

        return try .evaluate(parser.nodes.toSlice(), root)
    }

    mtd charge(work: u64) fail
    {
        .work += work
        deref .stageWork += work
        if .work > MaxExpressionWork or deref .stageWork > MaxStageExpressionWork
        {
            fail invalidError("the expression is too long to evaluate")
        }
    }

    mtd evaluate(nodes: [..] const ExpressionNode, index: u32)->ExpressionValue fail
    {
        let node = ref nodes[index]
        try .charge(1 + node.value.text.count)
        switch node.kind
        {
        case .Constant:
            return node.value

        case .Variable:
            let value = try .variable(node.name)
            if value.kind != .None or .isDefined(node.name)
            {
                return value
            }

            if node.children.isEmpty()
            {
                fail invalidError("the expression needs the variable \"%\", which has no value", node.name)
            }

            return try .evaluate(nodes, node.children[0])

        case .Text:
            var result = ExpressionValue{kind: .Text}
            for child in node.children
            {
                // An unknown variable stays as it is written.
                let part = ref nodes[child]
                if part.kind == .Variable and part.children.isEmpty() and not .isDefined(part.name)
                {
                    result.text += Format.toString("${%}", part.name)
                    continue
                }

                let value = try .evaluate(nodes, child)
                if value.kind != .Text
                {
                    fail invalidError("the expression puts the variable \"%\", which is not a string, in a string", part.name)
                }

                try .charge(value.text.count)
                result.text += value.text
            }

            return result

        case .List:
            var result = ExpressionValue{kind: .List}
            for child in node.children
            {
                let item = try .evaluate(nodes, child)
                if item.kind == .None or
                   item.kind == .List or
                   (not result.items.isEmpty() and item.kind != result.items[0].kind)
                {
                    fail invalidError("the expression has a list of mixed types")
                }

                result.items.add(item)
            }

            return result

        case .Call:
            return try .call(nodes, node)
        }
    }

    mtd const isDefined(name: string)->bool
    {
        for ref entry in .variables where entry.name == name
        {
            return true
        }

        return false
    }

    // Returns the value of a variable, `None` when it has none. A string can be an expression.
    mtd variable(name: string)->ExpressionValue fail
    {
        var result: #returntype
        for ref entry in .variables where entry.name == name
        {
            let source = ref entry.value
            let kind   = ExpressionKind.Text
            var found  = kind
            switch source.type
            {
            case .Bool:           found = .Bool
            case .Int, .Int64:    found = .Integer
            case .String, .Token: break
            default:              fail invalidError("the expression variable \"%\" is not a string, a boolean, an integer or a list of them", name)
            }

            let isText = found == .Text
            let count  = source.count()
            try .charge(count)
            if source.isArray
            {
                result.kind = .List
                for index in count
                {
                    var item = ExpressionValue{kind: found}
                    if isText
                    {
                        try .charge(source.strings[index].count)
                        item.text = source.strings[index]
                    }
                    else
                    {
                        item.integer = integerOf(source, index)
                    }

                    result.items.add(item)
                }

                return result
            }

            if not isText
            {
                result.kind    = found
                result.integer = integerOf(source, 0)
                return result
            }

            if not isExpression(source.text())
            {
                try .charge(source.text().count)
                result.kind = .Text
                result.text = source.text()
                return result
            }

            if .pending.contains(entry.name) or .pending.count >= MaxExpressionDepth
            {
                fail invalidError("the expression variable \"%\" depends on itself", name)
            }

            .pending.add(entry.name)
            defer .pending.removeBack()
            return try .evaluateText(source.text())
        }

        return result
    }

    func integerOf(value: *const Value, index: u64)->s64
    {
        let bytes = value.bytes.toSlice().buffer
        switch value.type
        {
        case .Int64: return index < value.bytes.count / 8 ? cast([*] const s64, bytes)[index] : 0
        case .Int:   return index < value.bytes.count / 4 ? cast([*] const s32, bytes)[index] : 0
        default:     return index < value.bytes.count and bytes[index] ? 1 : 0
        }
    }

    func ofBool(value: bool)->ExpressionValue => {kind: .Bool, integer: value ? 1 : 0}

    // Returns the boolean value of a node.
    mtd condition(nodes: [..] const ExpressionNode, index: u32)->bool fail
    {
        let value = try .evaluate(nodes, index)
        if value.kind != .Bool
        {
            fail invalidError("the expression has a condition that is not a boolean")
        }

        return value.integer != 0
    }

    mtd call(nodes: [..] const ExpressionNode, node: *const ExpressionNode)->ExpressionValue fail
    {
        let arguments = node.children.toSlice()
        switch node.name.toString()
        {
        case "if":
            let isTrue = try .condition(nodes, arguments[0])
            if arguments.count == 2
            {
                return isTrue ? try .evaluate(nodes, arguments[1]) : ExpressionValue{}
            }

            // The branch that is not taken can fail, but not have another type.
            let result = try .evaluate(nodes, arguments[isTrue ? 1 : 2])
            let other  = catch .evaluate(nodes, arguments[isTrue ? 2 : 1]) as error
            {
                discard error
                return result
            }

            if result.kind != .None and
               other.kind != .None and
               (result.kind != other.kind or itemKind(result) != itemKind(other))
            {
                fail invalidError("the expression chooses between values of two types")
            }

            return result

        case "and", "or":
            let stop = node.name == "or"
            for argument in arguments
            {
                if (try .condition(nodes, argument)) == stop
                {
                    return ofBool(stop)
                }
            }

            return ofBool(not stop)

        case "not":
            return ofBool(not try .condition(nodes, arguments[0]))

        case "defined":
            var result = true
            for argument in arguments
            {
                let name = try .evaluate(nodes, argument)
                if name.kind != .Text
                {
                    fail invalidError("the expression looks for a variable whose name is not a string")
                }

                result = result and .isDefined(name.text)
            }

            return ofBool(result)

        case "len":
            let value = try .evaluate(nodes, arguments[0])
            if value.kind != .Text and value.kind != .List
            {
                fail invalidError("the expression takes the length of neither a string nor a list")
            }

            let count = value.kind == .Text ? value.text.count : value.items.count
            return {kind: .Integer, integer: cast(s64, count)}

        case "contains", "at":
            return try .search(node.name, try .evaluate(nodes, arguments[0]), try .evaluate(nodes, arguments[1]))

        default:
            return try .compare(node.name, try .evaluate(nodes, arguments[0]), try .evaluate(nodes, arguments[1]))
        }
    }

    func itemKind(value: ExpressionValue)->ExpressionKind
    {
        return value.items.isEmpty() ? ExpressionKind.None : value.items[0].kind
    }

    // Applies `contains` or `at` to a string or a list.
    func search(name: string, value, what: ExpressionValue)->ExpressionValue fail
    {
        if value.kind != .Text and value.kind != .List
        {
            fail invalidError("the expression searches in neither a string nor a list")
        }

        if name == "at"
        {
            let count = cast(s64, value.kind == .Text ? value.text.count : value.items.count)
            let index = what.integer < 0 and what.integer >= -count ? what.integer + count : what.integer
            if what.kind != .Integer or index < 0 or index >= count
            {
                fail invalidError("the expression has an index that is not valid")
            }

            let place = cast(u64, index)
            if value.kind == .List
            {
                return value.items[place]
            }

            return {kind: .Text, text: String.from(value.text[place until place + 1])}
        }

        if value.kind == .Text
        {
            if what.kind != .Text
            {
                fail invalidError("the expression searches a string for something else")
            }

            return ofBool(Utf8.contains(value.text.toString(), what.text.toString()))
        }

        for ref item in value.items
        {
            if item.kind != what.kind
            {
                fail invalidError("the expression searches a list for a value of another type")
            }

            if item.integer == what.integer and item.text == what.text
            {
                return ofBool(true)
            }
        }

        return ofBool(false)
    }

    func compare(name: string, left, right: ExpressionValue)->ExpressionValue fail
    {
        let isEquality = name == "eq" or name == "neq"
        if left.kind != right.kind or left.kind == .List or (left.kind == .None and not isEquality)
        {
            fail invalidError("the expression compares values that have no order between them")
        }

        let order = left.kind == .Text ? left.text <=> right.text : left.integer <=> right.integer
        switch name
        {
        case "eq":  return ofBool(order == 0)
        case "neq": return ofBool(order != 0)
        case "lt":  return ofBool(order < 0)
        case "leq": return ofBool(order <= 0)
        case "gt":  return ofBool(order > 0)
        default:    return ofBool(order >= 0)
        }
    }
}
