#global private
using Swag

// A chain of equality tests of one value against nearby constants is one bit
// test. Every input byte must give the source answer: the `or` chain, its
// `and` of inequalities dual, constants away from zero, a span too wide for a
// word, and signed values that wrap.

#[Swag.Optimize(true), Swag.NoInline]
func isSpace(c: u8)->bool => c == ' ' or c == '\t' or c == '\n' or c == '\r'

#[Swag.Optimize(true), Swag.NoInline]
func isVowel(c: u8)->bool => c == 'a' or c == 'e' or c == 'i' or c == 'o' or c == 'u'

#[Swag.Optimize(true), Swag.NoInline]
func notDelimiter(c: u8)->bool => c != ',' and c != ';' and c != ':'

#[Swag.Optimize(true), Swag.NoInline]
func wideSpan(c: u32)->bool => c == 1 or c == 40 or c == 200

#[Swag.Optimize(true), Swag.NoInline]
func smallSigned(v: s32)->bool => v == -1 or v == 0 or v == 3

#[Swag.Optimize(true), Swag.NoInline]
func tags(v: u32)->bool => v == 100 or v == 101 or v == 140 or v == 163

// The same tests as conditions: each selects code instead of a value, and the
// byte is still wanted afterwards.
#[Swag.Optimize(true), Swag.NoInline]
func hashWords(text: [..] const u8)->u64
{
    var result = 0_u64
    var hash   = 0_u64
    for c in text
    {
        if c == ' ' or c == '\t' or c == '\n' or c == '\r'
        {
            result ^= hash
            hash   = 0
            continue
        }

        hash = (hash * 31 + cast(u64, c)) & 0xFFFFFFFF
    }

    return result + hash * 3
}

#[Swag.Optimize(true), Swag.NoInline]
func escape(output: [*] u8, text: [..] const u8)->u64
{
    var count = 0_u64
    for c in text
    {
        if c == '"' or c == '\\' or c == '$' or c == '`'
        {
            output[count] = '\\'
            count         += 1
        }

        output[count] = c
        count         += 1
    }

    return count
}

#[Swag.Optimize(true), Swag.NoInline]
func nameEnd(text: [..] const u8, start: u64)->u64
{
    for i in start until text.count
    {
        let c = text[i]
        if c == '<' or c == ' ' or c == '\t' or c == '\n' or c == '\r'
        {
            return i
        }
    }

    return text.count
}

#[Swag.Optimize(true), Swag.NoInline]
func countBlanks(text: [..] const u8)->u64
{
    var count = 0_u64
    for c in text
    {
        if c == ' ' or c == '\t' or c == '\n' or c == '\r'
        {
            count += 1
        }
    }

    return count
}

#[Swag.Optimize(true), Swag.NoInline]
func signedKind(v: s32)->s32
{
    switch v
    {
    case -1, 2, 5, 60: return v + 100
    case 70, 80:       return v * 2
    default:           return v
    }
}

#test
{
    for i in 256
    {
        let c = cast(u8, i)
        Swag.require(isSpace(c) == (c == 32 or c == 9 or c == 10 or c == 13))
        Swag.require(isVowel(c) == (c == 97 or c == 101 or c == 105 or c == 111 or c == 117))
        Swag.require(notDelimiter(c) == not (c == 44 or c == 59 or c == 58))
        Swag.require(wideSpan(cast(u32, i)) == (i == 1 or i == 40 or i == 200))
        Swag.require(tags(cast(u32, i)) == (i == 100 or i == 101 or i == 140 or i == 163))
    }
    Swag.require(smallSigned(-1) and smallSigned(0) and smallSigned(3))
    Swag.require(not smallSigned(1) and not smallSigned(-2) and not smallSigned(0x7FFFFFFF))

    var text:   [256] u8
    var output: [512] u8
    for i in 256
    {
        text[i] = cast(u8, i)
    }

    var words   = 0_u64
    var hash    = 0_u64
    var written = 0_u64
    let escaped = escape(ref output[0], text)
    for i in 256
    {
        if i == 9 or i == 10 or i == 13 or i == 32
        {
            words ^= hash
            hash  = 0
        }
        else
        {
            hash = (hash * 31 + cast(u64, i)) & 0xFFFFFFFF
        }

        if i == 34 or i == 36 or i == 92 or i == 96
        {
            Swag.require(output[written] == '\\')
            written += 1
        }

        Swag.require(output[written] == cast(u8, i))
        written += 1
    }

    Swag.require(hashWords(text) == words + hash * 3)
    Swag.require(escaped == written and escaped == 260)
    Swag.require(countBlanks(text) == 4)
    Swag.require(nameEnd(text, 0) == 9 and nameEnd(text, 11) == 13 and nameEnd(text, 14) == 32)
    Swag.require(nameEnd(text, 33) == 60 and nameEnd(text, 61) == 256)
    for i in -70 to 140
    {
        let v        = cast(s32, i)
        var expected = v
        if v == -1 or v == 2 or v == 5 or v == 60
        {
            expected = v + 100
        }
        else if v == 70 or v == 80
        {
            expected = v * 2
        }

        Swag.require(signedKind(v) == expected)
    }
}
