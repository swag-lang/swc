#global internal
#global namespace Vulkan.Shader.Glsl

using Core
using Math

// What starts at a character.
enum CharClass: u8
{
    Unknown
    Letter
    Digit
    Blank
    LineFeed
    Punctuation     // A token by itself: [[Punctuation]] gives its kind.
    Operator        // One to three characters.
    Slash           // An operator or a comment.
    Dot
    Quote
    End
}

const CharClasses = #run
{
    var result: [256] CharClass
    for value in cast(u32, 'a'_u8) to 'z'_u8
    {
        result[value]      = .Letter
        result[value ^ 32] = .Letter
    }

    for value in cast(u32, '0'_u8) to '9'_u8
    {
        result[value] = .Digit
    }

    for value in "(){}[],:;?~#"
    {
        result[value] = .Punctuation
    }

    for value in "+-*%<>=!&|^"
    {
        result[value] = .Operator
    }

    result['_'_u8]  = .Letter
    result[' '_u8]  = .Blank
    result['\t'_u8] = .Blank
    result['\r'_u8] = .Blank
    result['\\'_u8] = .Blank
    result['\n'_u8] = .LineFeed
    result['/'_u8]  = .Slash
    result['.'_u8]  = .Dot
    result['"'_u8]  = .Quote
    result[0]       = .End
    return result
}

const Punctuation = #run
{
    var result: [128] TokenKind
    result['('_u8] = .LeftParen
    result[')'_u8] = .RightParen
    result['{'_u8] = .LeftBrace
    result['}'_u8] = .RightBrace
    result['['_u8] = .LeftBracket
    result[']'_u8] = .RightBracket
    result[','_u8] = .Comma
    result[':'_u8] = .Colon
    result[';'_u8] = .Semicolon
    result['?'_u8] = .Question
    result['~'_u8] = .Tilde
    result['#'_u8] = .Hash
    return result
}

// Zero bytes that follow a text, so a vector load can start at any of its characters.
const TextPadding = 64_u64

// The functions below read a text that ends with a line feed and [[TextPadding]] zeros.
#[Swag.Inline]
{
    // Returns one bit for each byte of `block` that can continue a name.
    func nameBytes(block: Simd.U8x16)->u32
    {
        // A byte belongs to a class when the row of its high half and the column of its low half
        // share a bit: 1 for digits, 2 for `A` to `O`, 4 for `P` to `Z`, 8 for the underscore.
        const Columns = cast(Simd.U8x16, [5_u8, 7, 7, 7, 7, 7, 7, 7, 7, 7, 6, 2, 2, 2, 2, 10])
        const Rows    = cast(Simd.U8x16, [0_u8, 0, 0, 1, 2, 12, 2, 4, 0, 0, 0, 0, 0, 0, 0, 0])

        let high    = cast #bit (Simd.U8x16, cast #bit (Simd.U16x8, block) >> 4) & Simd.splat(0x0F_u8)
        let classes = Simd.shuffle(Columns, block) & Simd.shuffle(Rows, high)
        return ~Simd.bitmask(classes == Simd.splat(0_u8)) & 0xFFFF
    }

    // Returns `block` with zeros from byte `length`, at most 16.
    func keepBytes(block: Simd.U8x16, length: u64)->Simd.U8x16
    {
        return block & Simd.load(KeepMask.buffer + 16 - length)
    }

    // Returns the place of the first character that is neither a space nor a tab.
    func skipBlanks(from: [*] const u8)->[*] const u8
    {
        var at = from
        while true
        {
            let block  = Simd.load(at)
            let blanks = Simd.bitmask((block == Simd.splat(' '_u8)) | (block == Simd.splat('\t'_u8)))
            if blanks != 0xFFFF
            {
                return at + Math.trailingZeros(~blanks)
            }

            at += 16
        }
    }
}

private const KeepMask: [32] u8 = [
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]

// Returns the place after the name that contains `from`.
func nameEnd(from: [*] const u8)->[*] const u8
{
    var at = from
    while true
    {
        let bytes = nameBytes(Simd.load(at))
        if bytes != 0xFFFF
        {
            return at + Math.trailingZeros(~bytes)
        }

        at += 16
    }
}

// Returns the place of the next line feed.
func lineEnd(from: [*] const u8)->[*] const u8
{
    let needle = Simd.splatWide('\n'_u8)
    var at     = from
    while true
    {
        let found = Simd.bitmask(Simd.loadWide(at) == needle)
        if found
        {
            return at + Math.trailingZeros(found)
        }

        at += 32
    }
}

// Returns the place after the `*/` that ends the comment whose text starts at `from`, or null when
// the text ends first. Adds the lines it crosses to `line`.
func blockCommentEnd(from, limit: [*] const u8, line: *u32)->maybe [*] const u8
    where result from from
{
    var at = from
    while at < limit
    {
        let block = Simd.loadWide(at)
        let lines = Simd.bitmask(block == Simd.splatWide('\n'_u8))
        let ends  = Simd.bitmask((block == Simd.splatWide('*'_u8)) & (Simd.loadWide(at + 1) == Simd.splatWide('/'_u8)))
        if ends
        {
            let before = (ends & (0 - #wrap ends)) - 1
            deref line += Math.countOnes(lines & before)
            return at + Math.trailingZeros(ends) + 2
        }

        deref line += Math.countOnes(lines)
        at         += 32
    }

    return null
}

// Returns whether a backslash at `at` joins its line with the next one.
#[Swag.Inline]
func isSplice(at: [*] const u8)->bool
{
    return at[0] == '\\' and (at[1] == '\n' or (at[1] == '\r' and at[2] == '\n'))
}
