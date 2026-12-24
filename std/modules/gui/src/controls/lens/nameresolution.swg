#global public
#global namespace Lens

using Core

// Whether the first words of a console line name one command.
enum NameStatus
{
    None          // No command answers the words.
    Found         // Exactly one command answers them.
    Ambiguous     // Several commands answer them equally well, so none is guessed.
}

// The command a console line names, and what is left of the line once its name is read.
//
// The console of the lens accepts the stable name of a command, such as `capture.screen.area`, and
// every shorter handle that cannot mean another command:
//
// - the last segments alone, `area` or `screen area`, the application prefix being optional;
// - a space or a dot between segments, `screen area` or `screen.area`;
// - a prefix of a segment, `rec`, or the humps of a camel-case segment, `raw` or `recAW` for
//   `recordActiveWindow`.
//
// The words are read from the left and the longest run of them that answers one command is its
// name, as in `git remote add`; the words after it are its arguments. A segment typed whole ranks
// above a prefix of one, and that above humps. When two commands answer equally well, nothing is
// guessed.
//
// ```swag
// let names = ["capture.screen.area", "capture.screen.recordActiveWindow"]
// let found = Lens.NameResolution.resolve("screen area delay: 2", names)
// Swag.assert(found.status == .Found and found.name == "capture.screen.area")
// Swag.assert(found.rest == "delay: 2")
// ```
struct NameResolution
{
    public
    {
        status: NameStatus     // Whether the words name a command.
        name:   string         // Stable name of the command, when `status` is `Found`.
        rest:   string         // The line after the words that name the command, without its leading blanks.
    }
}

impl NameResolution
{
    // Reads the command that the first words of `line` name among `names`, the stable names of the
    // commands a console may run.
    func resolve(line: string, names: [..] const string)->NameResolution
        where result from line or names
    {
        var result: #returntype
        result.status = .None
        result.name   = ""
        result.rest   = ""

        // The words that can spell a name: letters, digits, underscores and dots, from the left.
        var words: Array!{string}
        var ends:  Array!{u64}
        var at = 0_u64
        while words.count < MaxWords
        {
            while at < line.count and isBlank(line[at])
            {
                at += 1
            }

            var end = at
            while end < line.count and isNameByte(line[end])
            {
                end += 1
            }

            if end == at or not isLetter(line[at]) or (end < line.count and not isBlank(line[end]))
            {
                break
            }

            words.add(Swag.makeString(line.buffer + at, end - at))
            ends.add(end)
            at = end
        }

        // The longest run of words that names a command wins.
        var count = words.count
        while count > 0
        {
            var typed: Array!{string}
            for i in count
            {
                for part in Tokenize.split(words[i], '.'_u8) where part.count
                {
                    typed.add(part)
                }
            }

            var best     = NoMatch
            var tied     = false
            var bestName = ""
            for name in names
            {
                let tier = rank(typed.toSlice(), name)
                if tier == NoMatch
                {
                    continue
                }

                if tier < best
                {
                    best     = tier
                    bestName = name
                    tied     = false
                }
                else if tier == best and name != bestName
                {
                    tied = true
                }
            }

            if best != NoMatch
            {
                if tied
                {
                    result.status = .Ambiguous
                    return result
                }

                var rest = ends[count - 1]
                while rest < line.count and isBlank(line[rest])
                {
                    rest += 1
                }

                result.status = .Found
                result.name   = bestName
                result.rest   = Swag.makeString(line.buffer + rest, line.count - rest)
                return result
            }

            count -= 1
        }

        return result
    }
}

// How the words typed answer a name: a whole segment, a prefix of one, or the humps of one.
private const NoMatch  = 3_s32
private const MaxWords = 6_u64

// How well `typed`, the segments of the words, answer `name`, the best tier being the lowest, and
// the whole name spelled exactly the lowest of all.
//
// The last segment typed answers the last segment of the name, and each segment before it one
// that comes earlier, in order. The worst tier among them is the tier of the name.
private func rank(typed: [..] const string, name: string)->s32
{
    var segments: Array!{string}
    for part in Tokenize.split(name, '.'_u8) where part.count
    {
        segments.add(part)
    }

    if typed.count == 0 or typed.count > segments.count
    {
        return NoMatch
    }

    var worst = 0_s32
    var next  = segments.count
    var i     = typed.count
    while i > 0
    {
        i -= 1
        var tier: s32 = NoMatch
        if i == typed.count - 1
        {
            next -= 1
            tier = segmentTier(typed[i], segments[next])
        }
        else
        {
            while next > 0 and tier == NoMatch
            {
                next -= 1
                tier = segmentTier(typed[i], segments[next])
            }
        }

        if tier == NoMatch
        {
            return NoMatch
        }

        worst = Math.max(worst, tier)
    }

    // The whole stable name, typed as it is, is the command it spells even when a longer name ends alike.
    return worst == 0 and typed.count == segments.count ? -1 : worst
}

// Returns 0 when `typed` is `segment`, 1 when it starts it, 2 when it spells its humps, else `NoMatch`.
private func segmentTier(typed, segment: string)->s32
{
    if typed.count > segment.count or not Utf8.startsWith(segment, typed, .Latin1NoCase)
    {
        return humpsAnswer(typed, 0, segment, 0) ? 2 : NoMatch
    }

    return typed.count == segment.count ? 0 : 1
}

// Reports whether `typed`, from `at`, spells characters of `segment` taken from `from` on: each run
// of them starts a hump of the segment, and goes on inside it.
private func humpsAnswer(typed: string, at: u64, segment: string, from: u64)->bool
{
    if from >= segment.count or Latin1.toLower(typed[at]) != Latin1.toLower(segment[from])
    {
        return false
    }

    if at + 1 == typed.count
    {
        return true
    }

    for p in from + 1 until segment.count where p == from + 1 or isHumpStart(segment, p)
    {
        if humpsAnswer(typed, at + 1, segment, p)
        {
            return true
        }
    }

    return false
}

private func isHumpStart(segment: string, at: u64)->bool
{
    return at > 0 and isUpper(segment[at]) and not isUpper(segment[at - 1])
}

private func isUpper(c: u8)->bool    => c >= 'A' and c <= 'Z'
private func isLetter(c: u8)->bool   => isUpper(c) or (c >= 'a' and c <= 'z')
private func isBlank(c: u8)->bool    => c == ' ' or c == '\t'
private func isNameByte(c: u8)->bool => isLetter(c) or (c >= '0' and c <= '9') or c == '_' or c == '.'
