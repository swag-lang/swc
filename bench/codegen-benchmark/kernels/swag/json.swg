const Most = 40000000

var g_Doc:    [Most] u8
var g_Size:   s64
var g_At:     s64
var g_Seed:   u32 = 12345
var g_Total:  s64
var g_Hash:   u32 = 2166136261
var g_Counts: [6] s64

const Tens: [16] f64 = [1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15]

func next()->u32
{
    g_Seed = g_Seed * 1664525 + 1013904223
    return g_Seed >> 8
}

func putByte(b: u8)
{
    g_Doc[g_Size] = b
    g_Size        += 1
}

func put(s: string)
{
    for b in s
    {
        putByte(b)
    }
}

func putNumber(value: u32)
{
    var digits: [10] u8
    var n = 0
    var v = value
    while true
    {
        digits[n] = cast(u8, '0' + v % 10)
        n         += 1
        v         /= 10
        if v == 0
        {
            break
        }
    }

    while n > 0
    {
        n -= 1
        putByte(digits[n])
    }
}

func putWord()
{
    let n = 3 + next() % 9
    putByte('"')
    for n
    {
        if next() % 40 == 0
        {
            put("\\n")
        }
        else
        {
            putByte(cast(u8, 'a' + next() % 26))
        }
    }

    putByte('"')
}

func writeDoc()
{
    put("[")
    for i in 200000_u32
    {
        if i != 0
        {
            put(",\n")
        }

        put("  {\"id\": ")
        putNumber(i)
        put(", \"name\": ")
        putWord()
        put(", \"tags\": [")
        for k in next() % 4
        {
            if k != 0
            {
                put(", ")
            }

            putWord()
        }

        put("], \"place\": [-")
        putNumber(next() % 1000)
        put(".")
        putNumber(100 + next() % 900)
        put(", ")
        putNumber(next() % 100)
        put(".5e2], \"on\": ")
        put(next() % 2 != 0 ? "true" : "false")
        put(", \"next\": null}")
    }

    put("]\n")
}

func skipBlanks()
{
    while g_Doc[g_At] == ' ' or g_Doc[g_At] == '\n' or g_Doc[g_At] == '\t' or g_Doc[g_At] == '\r'
    {
        g_At += 1
    }
}

func take()->u8
{
    g_At += 1
    return g_Doc[g_At - 1]
}

func expectWord(s: string)->bool
{
    for b in s
    {
        if take() != b
        {
            return false
        }
    }

    return true
}

func readText()->bool
{
    g_At += 1
    while true
    {
        var c = take()
        if c == '"'
        {
            return true
        }

        if c < ' '
        {
            return false
        }

        if c == '\\'
        {
            c = take()
            switch c
            {
            case 'n':       c = '\n'
            case 't':       c = '\t'
            case '"', '\\': break
            default:        return false
            }
        }

        g_Hash = (g_Hash ^ c) * 16777619
    }

    return false
}

func isDigit()->bool => g_Doc[g_At] >= '0' and g_Doc[g_At] <= '9'

func readNumber()->bool
{
    let isMinus = g_Doc[g_At] == '-'
    if isMinus
    {
        g_At += 1
    }

    if not isDigit()
    {
        return false
    }

    var v     = 0_u64
    var scale = 0
    while isDigit()
    {
        v = v * 10 + (take() - '0')
    }

    if g_Doc[g_At] == '.'
    {
        g_At += 1
        while isDigit()
        {
            v     = v * 10 + (take() - '0')
            scale -= 1
        }
    }

    if g_Doc[g_At] == 'e'
    {
        g_At += 1
        let isLess = g_Doc[g_At] == '-'
        var e      = 0
        if isLess
        {
            g_At += 1
        }

        while isDigit()
        {
            e = e * 10 + (take() - '0')
        }

        scale += isLess ? -e : e
    }

    if scale < -15 or scale > 15
    {
        return false
    }

    let whole = cast(f64, cast(s64, v))
    let d     = scale < 0 ? whole / Tens[-scale] : whole * Tens[scale]
    g_Total += cast(s64, (isMinus ? -d : d) * 100)
    return true
}

func readObject(depth: s32)->bool
{
    g_At += 1
    skipBlanks()
    if g_Doc[g_At] == '}'
    {
        g_At += 1
        return true
    }

    while true
    {
        skipBlanks()
        if g_Doc[g_At] != '"' or not readText()
        {
            return false
        }

        skipBlanks()
        if take() != ':' or not readValue(depth + 1)
        {
            return false
        }

        skipBlanks()
        let c = take()
        if c == '}'
        {
            return true
        }

        if c != ','
        {
            return false
        }
    }

    return false
}

func readArray(depth: s32)->bool
{
    g_At += 1
    skipBlanks()
    if g_Doc[g_At] == ']'
    {
        g_At += 1
        return true
    }

    while true
    {
        if not readValue(depth + 1)
        {
            return false
        }

        skipBlanks()
        let c = take()
        if c == ']'
        {
            return true
        }

        if c != ','
        {
            return false
        }
    }

    return false
}

func readValue(depth: s32)->bool
{
    if depth > 64
    {
        return false
    }

    skipBlanks()
    switch g_Doc[g_At]
    {
    case '{':
        g_Counts[0] += 1
        return readObject(depth)

    case '[':
        g_Counts[1] += 1
        return readArray(depth)

    case '"':
        g_Counts[2] += 1
        return readText()

    case 't':
        g_Counts[3] += 1
        return expectWord("true")

    case 'f':
        g_Counts[3] += 1
        return expectWord("false")

    case 'n':
        g_Counts[4] += 1
        return expectWord("null")

    default:
        g_Counts[5] += 1
        return readNumber()
    }
}

#main
{
    writeDoc()
    var ok = 1
    for 8
    {
        g_At = 0
        ok   &= readValue(0) ? 1 : 0
    }

    Swag.print(g_Size, " ", g_Total, " ", g_Hash)
    for count in g_Counts
    {
        Swag.print(" ", count)
    }

    Swag.print(" ", ok, "\n")
}
