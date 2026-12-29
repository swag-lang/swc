#global #[Swag.StrictSafety]
#global public
#global namespace Lens

using Core

// The argument tokens of a console line, read as the arguments of a command and spelled the way
// [[Core.Commands.parse]] reads them.
//
// A command declares its arguments as the fields of a struct, and the console of the lens reads what
// follows the command name against them, in this order for each token:
//
// - `name: value` gives the argument its value: `column: 2`;
// - the name of a bool argument alone sets it, and `no-name` or `!name` clears it: `desc`, `!desc`;
// - a value of exactly one enum argument not given yet goes to that argument: `grid`;
// - any other word goes to the first argument not given yet that can take it, in the order the
//   fields are declared: `2`.
//
// A name may be shortened to the only argument it starts, or to the start of its last segment when
// it is nested: `desc: true`, `fog: high`. A name that starts several arguments is reported in
// `problem` and left as typed.
struct ArgumentResolution
{
    public
    {
        tokens:  Array!{String}     // The tokens, each argument with its value as `name: value`; a last `name:` still waits for its value.
        problem: String             // The typed name that starts several arguments, or empty.
        partial: String             // The last word, when it only starts the name of an argument, or empty.
        hint:    String             // What the line can still go on with, as `[column] [descending]`, or empty.
    }
}

impl ArgumentResolution
{
    // Reads the argument `tokens` typed for a command whose arguments are the fields of `type`.
    func resolve(tokens: [..] const String, type: typeinfo)->ArgumentResolution
    {
        var result: #returntype
        let options = CommandLine.options(type)
        var given   = 0_u64

        // The argument whose value the next token is, and whether its first value was read.
        var waiting  = NoOption
        var isInList = false
        var isUnread = false
        for token, at in tokens
        {
            let word  = token.toString()
            let split = nameEnd(word)
            let named = split < word.count ? findOption(options.toSlice(), word[0 until split], prefix: split > 1 or split + 1 == word.count) : NoOption
            if isUnread
            {
                // The value of a name that is ambiguous or unknown goes to no other argument.
                isUnread = false
                if named == NoOption
                {
                    result.tokens.add(token)
                    continue
                }
            }

            if waiting != NoOption
            {
                // Another name ends a list, and tells a value was forgotten.
                let isName = named < AmbiguousOption and (isInList or split + 1 == word.count)
                if not isName
                {
                    let option = ref options[waiting]
                    if isInList
                    {
                        result.tokens.add(token)
                        continue
                    }

                    result.tokens[result.tokens.count - 1] = spellOption(option.name, enumSpelling(option.type, word))
                    isInList = Reflection.isDynamicArray(option.type)
                    if not isInList
                    {
                        waiting = NoOption
                    }

                    continue
                }

                waiting  = NoOption
                isInList = false
            }

            // `name: value`, split by its space or not.
            if named == AmbiguousOption
            {
                result.problem = String.from(word[0 until split])
                isUnread       = split + 1 == word.count
                result.tokens.add(token)
                continue
            }

            if named != NoOption
            {
                given |= bit(named)
                if split + 1 == word.count
                {
                    var name: String = options[named].name
                    name.append(':'_u8)
                    result.tokens.add(#move name)
                    waiting = named
                    continue
                }

                let value = Commands.valueOf(word) orelse word[split + 1 to]
                result.tokens.add(spellOption(options[named].name, enumSpelling(options[named].type, value)))
                if Reflection.isDynamicArray(options[named].type)
                {
                    waiting  = named
                    isInList = true
                }

                continue
            }

            // A name no argument has is not a value.
            if split and split + 1 == word.count
            {
                isUnread = true
                result.tokens.add(token)
                continue
            }

            // The name of a bool argument sets it, `no-` or `!` before the name clears it.
            var name  = word
            var value = "true"
            if Utf8.startsWith(name, "!")
            {
                name  = name[1 to]
                value = "false"
            }
            else if Utf8.startsWith(name, "no-", .Latin1NoCase)
            {
                name  = name[3 to]
                value = "false"
            }

            let flag = findOption(options.toSlice(), name, prefix: name.count > 1, notGiven: given, kind: .Bool)
            if flag < AmbiguousOption
            {
                given |= bit(flag)
                result.tokens.add(spellOption(options[flag].name, value))
                continue
            }

            // The value of one enum argument not given yet, then the first argument that takes the word.
            var taker = NoOption
            var count = 0
            for option, index in options where (given & bit(index)) == 0 and hasEnumValue(option.type, word)
            {
                taker = index
                count += 1
            }

            if count != 1
            {
                taker = NoOption
                for option, index in options where (given & bit(index)) == 0 and takesValue(option.type, word)
                {
                    taker = index
                    break
                }

                // A text takes any word, the start of a name being typed included. A last word nothing
                // takes narrows the names by its letters.
                if at + 1 == tokens.count and
                   (taker == NoOption or
                    (options[taker].type == #typeof(Core.String) and
                     findOption(options.toSlice(), word, prefix: true, notGiven: given) != NoOption))
                {
                    result.partial = String.from(word)
                }
            }

            if taker == NoOption
            {
                result.tokens.add(token)
                continue
            }

            given |= bit(taker)
            result.tokens.add(spellOption(options[taker].name, enumSpelling(options[taker].type, word)))
        }

        // The options the line has not given yet, by their name.
        var shown = 0
        for option, index in options where (given & bit(index)) == 0
        {
            if shown == MaxHints
            {
                result.hint.append(" ...")
                break
            }

            if shown
            {
                result.hint.append(' '_u8)
            }

            result.hint.append('['_u8)
            result.hint.append(option.name)
            result.hint.append(']'_u8)
            shown += 1
        }

        return result
    }
}

// Most options a hint names before it ends with an ellipsis.
private const MaxHints = 5

// What kind of option a name may designate.
private enum OptionKind
{
    Any      // Any option.
    Bool     // A bool option alone.
}

// Stands for no option, or for several that a shortened name fits.
internal const NoOption       = Swag.U64.Max
private const AmbiguousOption = Swag.U64.Max - 1

private func bit(index: u64)->u64 => index < 64 ? 1_u64 << index : 0

private func isBoolWord(word: string)->bool => Utf8.compare(word, "true", .Latin1NoCase) == 0 or Utf8.compare(word, "false", .Latin1NoCase) == 0

// Returns where the name of `word` ends: at its first `:`, or at its end when it starts no name.
private func nameEnd(word: string)->u64
{
    let length = Commands.nameLength(word)
    return length ? length : word.count
}

// Spells an argument with its value.
private func spellOption(name: String, value: string)->String => Format.toString("%: %", name, value)

// Returns the options a name is written without separators nor case, as an option compares them.
private func folded(name: string)->String
{
    var result: String
    for c in name where c != '-' and c != '_'
    {
        result.append(Latin1.toLower(c))
    }

    return result
}

// Returns the index of the option `name` designates among `options`: the one it spells, else the
// only one it starts when `prefix` allows it. A name that starts several is `AmbiguousOption`.
internal func findOption(options: [..] const CommandLine.Option, name: string, prefix: bool, notGiven = 0_u64, kind = OptionKind.Any)->u64
{
    var found = NoOption
    var count = 0
    let start = folded(name)
    for option, index in options
    {
        // A mask of zero given options asks for every one, so a given option is told by its bit.
        if (notGiven & bit(index)) != 0 or (kind == .Bool and not Reflection.isBool(option.type))
        {
            continue
        }

        if CommandLine.isSameName(option.name, name)
        {
            return index
        }

        // The name of a nested option may be shortened to its own last segment: `fog` for `render.fogQuality`.
        let full = option.name.toString()
        if prefix and
           start.count and
           (Utf8.startsWith(folded(full).toString(), start.toString()) or
            Utf8.startsWith(folded(lastSegment(full)).toString(), start.toString()))
        {
            found = index
            count += 1
        }
    }

    return count > 1 ? AmbiguousOption : found
}

// Reports whether the enum `type` has a value spelled `word`, ignoring case.
private func hasEnumValue(type: typeinfo, word: string)->bool
{
    return Reflection.isEnum(type) and enumSpelling(type, word) != word
}

// Returns the value of the enum `type` that `word` spells ignoring case, as it is declared, else `word`.
private func enumSpelling(type: typeinfo, word: string)->string
{
    if Reflection.isEnum(type)
    {
        let typeEnum = assume cast(*const Swag.TypeInfoEnum, type)
        for ref value in typeEnum.values
        {
            let name = value.name orelse ""
            if Utf8.compare(name, word, .Latin1NoCase) == 0
            {
                return name
            }
        }
    }

    return word
}

// Reports whether an option of type `type` can take `word` as its value.
private func takesValue(type: typeinfo, word: string)->bool
{
    if type == #typeof(Core.String)
    {
        return true
    }

    if Reflection.isBool(type)
    {
        return isBoolWord(word)
    }

    if Reflection.isEnum(type)
    {
        return hasEnumValue(type, word)
    }

    // The parser writes a whole value of the type, which can be a large struct or array.
    var scratch: Array!{u64}
    scratch.resize((cast(u64, type.sizeof) + 7) / 8)
    var rest = word
    var ok   = true
    catch
    {
        #[Swag.Trusted("The buffer is zeroed, aligned on eight bytes, and has no less than the 'type.sizeof' bytes of the value")]
        rest = try StrConv.parseValue(unwrap scratch.buffer, type, word)
    }
    {
        ok = false
    }

    return ok and rest.count == 0
}

// Returns the part of `name` after its last dot, or all of it without one.
internal func lastSegment(name: string)->string
{
    var at = name.count
    while at > 0 and name[at - 1] != '.'
    {
        at -= 1
    }

    return name[at to]
}
