const N     = 24000000
const Names = 16384

const Words: [12] string = ["if", "else", "while", "for", "return", "func", "var", "let", "struct", "enum", "break", "continue"]
const Signs = "+-*/=<>(){}[];,."

enum Kind: s32
{
    Name
    Keyword
    Number
    Text
    Sign
}

struct Token
{
    kind:  Kind
    first: s32
    size:  s32
}

struct Entry
{
    hash:  u32
    first: s32
    size:  s32
    count: s32
}

var g_Source: [N + 64] u8
var g_Tokens: [N / 2] Token
var g_Names:  [Names] Entry
var g_Seed:   u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func put(at: s64, text: string)->s64
{
    var place = at
    for c in text
    {
        g_Source[place] = c
        place += 1
    }

    return place
}

func write()
{
    var at = 0_s64
    while at < N - 64
    {
        let kind = next() % 16
        if kind < 6
        {
            let name = next() % 3000
            g_Source[at] = cast(u8, 97 + name % 26)
            at += 1
            for i in 2 + name % 7
            {
                g_Source[at] = cast(u8, 97 + ((name * (i + 3)) >> 2) % 26)
                at += 1
            }

            if (name & 3) == 0
            {
                g_Source[at]     = '_'
                g_Source[at + 1] = cast(u8, 48 + name % 10)
                at += 2
            }
        }
        else if kind < 8
        {
            at = put(at, Words[next() % 12])
        }
        else if kind < 10
        {
            for _ in 1 + next() % 6
            {
                g_Source[at] = cast(u8, 48 + next() % 10)
                at += 1
            }
        }
        else if kind == 10
        {
            g_Source[at] = '"'
            at += 1
            var i = next() % 12
            while i > 0
            {
                at = put(at, i == 5 ? "\\\"" : "x")
                i  -= 1
            }

            g_Source[at] = '"'
            at += 1
        }
        else if kind == 11 and next() % 4 == 0
        {
            at = put(at, "// a comment, until the end\n")
        }
        else
        {
            g_Source[at] = Signs[next() % 16]
            at += 1
        }

        if next() % 3 != 0 or kind < 10
        {
            g_Source[at] = next() % 8 == 0 ? '\n' : ' '
            at += 1
        }
    }

    g_Source[at] = 0
}

func isLetter(c: u8)->bool => (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or c == '_'
func isDigit(c: u8)->bool  => c >= '0' and c <= '9'

func isKeyword(text: string)->bool
{
    for word in Words
    {
        if word == text
        {
            return true
        }
    }

    return false
}

func textAt(first, size: s32)->string => Swag.makeString(ref g_Source[first], cast(u64, size))

func count(hash: u32, first, size: s32)
{
    var at = hash % Names
    while g_Names[at].size != 0
    {
        let entry = ref g_Names[at]
        if entry.hash == hash and
           entry.size == size and
           textAt(entry.first, size) == textAt(first, size)
        {
            entry.count += 1
            return
        }

        at = (at + 1) % Names
    }

    g_Names[at] = Entry{hash, first, size, 1}
}

#main
{
    write()
    var made    = 0_s64
    var lines   = 0_s64
    var at      = 0_s32
    var numbers = 0_u64
    for
    {
        let c = g_Source[at]
        if c == 0
        {
            break
        }

        if c == ' '
        {
            at += 1
            continue
        }

        if c == '\n'
        {
            lines += 1
            at    += 1
            continue
        }

        let first = at
        var kind  = Kind.Sign
        if isLetter(c)
        {
            var hash = 2166136261_u32
            while isLetter(g_Source[at]) or isDigit(g_Source[at])
            {
                hash = (hash ^ g_Source[at]) * #wrap 16777619
                at   += 1
            }

            kind = isKeyword(textAt(first, at - first)) ? .Keyword : .Name
            if kind == .Name
            {
                count(hash, first, at - first)
            }
        }
        else if isDigit(c)
        {
            var v = 0_u64
            while isDigit(g_Source[at])
            {
                v  = v * 10 + cast(u64, g_Source[at] - '0')
                at += 1
            }

            numbers += v
            kind    = .Number
        }
        else if c == '"'
        {
            at += 1
            while g_Source[at] != '"'
            {
                at += g_Source[at] == '\\' ? 2 : 1
            }

            at   += 1
            kind = .Text
        }
        else if c == '/' and g_Source[at + 1] == '/'
        {
            while g_Source[at] != 0 and g_Source[at] != '\n'
            {
                at += 1
            }

            continue
        }
        else
        {
            at += 1
        }

        g_Tokens[made] = Token{kind, first, at - first}
        made += 1
    }

    var kinds: [5] s64
    var sum      = 0_u64
    var distinct = 0_s64
    for i in made
    {
        kinds[cast(s32, g_Tokens[i].kind)] += 1
        sum = sum * #wrap 31 + #wrap cast(u64, g_Tokens[i].first + g_Tokens[i].size)
    }

    for i in Names where g_Names[i].size != 0
    {
        distinct += 1
        sum      += #wrap cast(u64, g_Names[i].count) * g_Names[i].hash
    }

    Swag.print(lines, " ", kinds[0], " ", kinds[1], " ", kinds[2], " ", kinds[3], " ", kinds[4], " ", distinct, " ", numbers, " ", sum, "\n")
}
