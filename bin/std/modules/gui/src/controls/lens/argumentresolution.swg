#global public
#global namespace Lens

using Core

// The argument tokens of a console line, read as the options of a command and spelled the way
// [[Core.CommandLine.parse]] reads them.
//
// A command declares its options as the fields of a struct, and the console of the lens reads what
// follows the command name against them, in this order for each token:
//
// - `name:value` or `name=value`, with no dashes, gives the option its value: `column:2`;
// - the name of a bool option alone sets it, and `no-name` or `!name` clears it: `desc`, `!desc`;
// - a value of exactly one enum option not given yet goes to that option: `grid`;
// - any other word without dashes goes to the first option not given yet that can take it, in the
//   order the fields are declared: `2`.
//
// A dashed token keeps its form, but the name of its option may be shortened to the only option
// it starts, or to the start of its last segment when it is nested: `--desc`, `fog`. A name that
// starts several options is reported in `problem` and left as typed. The tokens a command accepts
// as they are come back unchanged, so a canonical line stays canonical.
struct ArgumentResolution
{
    public
    {
        tokens:  Array!{String}     // The tokens, each option with its value attached as `--name=value`.
        problem: String             // The typed option name that starts several options, or empty.
        hint:    String             // What the line can still go on with, as `[column:u32] [descending]`, or empty.
    }
}

impl ArgumentResolution
{
    // Reads the argument `tokens` typed for a command whose options are the fields of `type`.
    func resolve(tokens: [..] const String, type: typeinfo)->ArgumentResolution
    {
        var result: #returntype
        let options = CommandLine.options(type)
        var given   = 0_u64

        // The option whose value the next token is, as the token before it left it.
        var waiting = NoOption
        for token in tokens
        {
            let word = token.toString()
            if waiting != NoOption
            {
                let isBool = Reflection.isBool(options[waiting].type)
                if isBool ? isBoolWord(word) : not isOptionLike(word)
                {
                    result.tokens.add(token)
                    waiting = NoOption
                    continue
                }

                waiting = NoOption
            }

            if isOptionLike(word)
            {
                // A dashed token keeps its form; only the name of its option may be shortened.
                var start = 1_u64
                if word.count > 1 and word[1] == '-'
                {
                    start = 2
                }

                let end   = nameEnd(word, start)
                let found = findOption(options.toSlice(), word[start until end], prefix: true)
                if found == AmbiguousOption
                {
                    result.problem = String.from(word)
                    result.tokens.add(token)
                    continue
                }

                if found == NoOption
                {
                    result.tokens.add(token)
                    continue
                }

                given |= bit(found)
                if end == word.count
                {
                    waiting = found
                }

                if start == 2 and word[start until end] == options[found].name.toString()
                {
                    result.tokens.add(token)
                    continue
                }

                var spelled = String.from("--")
                spelled.append(options[found].name)
                spelled.append(word[end to])
                result.tokens.add(#move spelled)
                continue
            }

            // `name:value` or `name=value`, without dashes.
            let split = nameEnd(word, 0)
            if split > 0 and split < word.count
            {
                let found = findOption(options.toSlice(), word[0 until split], prefix: split > 1, notGiven: given)
                if found < AmbiguousOption
                {
                    given |= bit(found)
                    result.tokens.add(spellOption(options[found].name, enumSpelling(options[found].type, word[split + 1 to])))
                    continue
                }
            }

            // The name of a bool option sets it, `no-` or `!` before the name clears it.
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

            // The value of one enum option not given yet, then the first option that takes the word.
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
            }

            if taker == NoOption
            {
                result.tokens.add(token)
                continue
            }

            given |= bit(taker)
            result.tokens.add(spellOption(options[taker].name, enumSpelling(options[taker].type, word)))
        }

        // The options the line has not given yet, the bool ones by their name alone.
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
            if not Reflection.isBool(option.type)
            {
                result.hint.append(':'_u8)
                result.hint.append(option.type == #typeof(Core.String) ? String.from("text") : valueHint(option.type))
            }

            result.hint.append(']'_u8)
            shown += 1
        }

        return result
    }
}

// Most options a hint names before it ends with an ellipsis.
private const MaxHints = 5

// Writes the type of an option as a hint: the values of an enum, else the name of its type.
private func valueHint(type: typeinfo)->String => CommandLine.valueHelp(type)

// What kind of option a name may designate.
private enum OptionKind
{
    Any      // Any option.
    Bool     // A bool option alone.
}

// Stands for no option, or for several that a shortened name fits.
private const NoOption        = Swag.U64.Max
private const AmbiguousOption = Swag.U64.Max - 1

private func bit(index: u64)->u64 => index < 64 ? 1_u64 << index : 0

// Reports whether `word` is a dashed token, which is an option and not a negative number.
private func isOptionLike(word: string)->bool => word.count > 1 and word[0] == '-' and not Latin1.isDigit(word[1]) and word[1] != '.'

private func isBoolWord(word: string)->bool => Utf8.compare(word, "true", .Latin1NoCase) == 0 or Utf8.compare(word, "false", .Latin1NoCase) == 0

// Returns where the name that starts at `start` in `word` ends: at the first `=` or `:`.
private func nameEnd(word: string, start: u64)->u64
{
    var end = start
    while end < word.count and word[end] != '=' and word[end] != ':'
    {
        end += 1
    }

    return end
}

// Spells an option with its value attached.
private func spellOption(name: String, value: string)->String
{
    var result = String.from("--")
    result.append(name)
    result.append('='_u8)
    result.append(value)
    return result
}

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
private func findOption(options: [..] const CommandLine.Option, name: string, prefix: bool, notGiven = 0_u64, kind = OptionKind.Any)->u64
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

    var scratch: [4] u64
    var rest = word
    var ok   = true
    catch
    {
        rest = try StrConv.parseValue(ref scratch, type, word)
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
