#global private

using Core, Vulkan.Shader

// What precedes each text here, whose first line is line 1.
const Version = "#version 460\n#line 1\n"

func joined(start, end: string)->String
{
    var result = String.from(start)
    result.append(end)
    return result
}

func tokensOf(text: string, stream: *Glsl.TokenStream, defines: [..] const Define = []) fail
{
    // A text of several lines starts after its quotes.
    let body  = Utf8.startsWith(text, "\n") ? text[1 to] : text
    let whole = joined(Version, body)
    try Glsl.preprocess(Source{text: whole, stage: .Fragment, fileName: "test", defines: defines}, stream)
}

// Returns whether two tokens of two streams are the same one, line included.
func isSameToken(left, right: *const Glsl.TokenStream, index: u64)->bool
{
    let token = left.tokens[index]
    let other = right.tokens[index]
    if token.kind != other.kind or (token.kind != .EndOfFile and token.line != other.line)
    {
        return false
    }

    switch token.kind
    {
    case .Identifier, .Keyword, .TypeName: return left.names.text(token.value) == right.names.text(other.value)
    case .Int64Literal, .UInt64Literal, .FloatLiteral, .DoubleLiteral, .Float16Literal: return left.wide[token.value] == right.wide[other.value]
    default: return token.value == other.value
    }
}

// Requires that `text` gives the tokens that `expected` holds, on the same lines. `expected` has no
// directive but the `#line` that places it.
func requireTokens(text, expected: string, defines: [..] const Define = [], loc: Swag.SourceCodeLocation = #callerlocation)
{
    var stream, plain: Glsl.TokenStream
    expect tokensOf(text, ref stream, defines)
    expect tokensOf(expected, ref plain)
    for index in Math.min(stream.tokens.count, plain.tokens.count)
    {
        if not isSameToken(ref stream, ref plain, index)
        {
            Swag.panic(Format.toString("token % on line % differs from '%'", index, stream.tokens[index].line, expected), loc)
        }
    }

    Swag.require(stream.tokens.count == plain.tokens.count, loc: loc)
}

// Requires that `text` fails with this diagnostic.
func requireDiagnostic(text, expected: string, defines: [..] const Define = [], loc: Swag.SourceCodeLocation = #callerlocation)
{
    var stream: Glsl.TokenStream
    discard catch tokensOf(text, ref stream, defines) as error
    {
        let message = Errors.message(error)
        if message != expected
        {
            Swag.panic(Format.toString("found '%' instead of '%'", message, expected), loc)
        }

        return
    }

    Swag.panic("the text is valid", loc)
}

// Each character sequence gives its token, with its value.
#test
{
    var stream: Glsl.TokenStream
    expect tokensOf("in vec4 a1;\n{ a1 <<= ++b.x /* c */ - 7u; } // d", ref stream)
    const Expected: [?] Glsl.TokenKind = [
        .Keyword, .TypeName, .Identifier, .Semicolon,
        .LeftBrace, .Identifier, .LeftShiftEqual, .PlusPlus, .Identifier, .Dot, .Identifier, .Minus,
        .UIntLiteral, .Semicolon, .RightBrace, .EndOfFile]
    for kind, index in Expected
    {
        Swag.require(stream.tokens[index].kind == kind)
        Swag.require(kind == .EndOfFile or stream.tokens[index].line == (index < 4 ? 1 : 2))
    }

    Swag.require(stream.version == 460)
    Swag.require(stream.names.text(stream.tokens[2].value) == "a1")
    Swag.require(stream.tokens[2].value == stream.tokens[5].value)
    Swag.require(stream.tokens[12].value == 7)
    Swag.require(stream.tokens[4].value == 14)
    Swag.require(stream.uses(cast(u32, Glsl.Word.T_vec4)) and not stream.uses(cast(u32, Glsl.Word.T_vec3)))
}

// `##` joins names with numbers and operators with operators, and leaves its operands unexpanded.
#test
{
    requireTokens("""
                  #define N 3
                  #define CAT(a, b) a##b
                  #define EXPAND(a, b) CAT(a, b)
                  #define CHAIN(a) x ## a ## _1
                  CAT(v, N) EXPAND(v, N) CAT(v, 2x) CHAIN(N) CAT(v, )
                  CAT(<, =) CAT(<<, =) CAT(+, +) CAT(&, &)
                  EXPAND(image, 1 D) EXPAND(image1, D)
                  """,
                  """
                  #line 5
                  vN v3 v2x xN_1 v
                  <= <<= ++ &&
                  image1D image1D
                  """)
}

// An argument expands on its own before it takes its place, and a macro never expands in itself.
#test
{
    requireTokens("""
                  #define ADD(a, b) a + b
                  #define SELF(x) (x + SELF(x))
                  #define A B x
                  #define B A y
                  #define EMPTY
                  ADD(ADD(1, 2), (3, 4)) ADD(, EMPTY) ADD(v[1], 2)
                  SELF(SELF(1))
                  A B EMPTY
                  """,
                  """
                  #line 6
                  1 + 2 + (3, 4) + v[1] + 2
                  ((1 + SELF(1)) + SELF((1 + SELF(1))))
                  A y x B x y
                  """)
}

// A call can span lines, start with a name another macro makes, and close after the definition that
// opens it. Its tokens are on the line it ends on.
#test
{
    requireTokens("""
                  #define TWICE(a) a * 2
                  #define OPEN TWICE(
                  #define ALIAS TWICE
                  #define ODD(a) a EVEN
                  #define EVEN(a) a ODD
                  TWICE
                      (1 +
                       __LINE__)
                  OPEN 3) ALIAS (4)
                  ODD(1)(2)(3)
                  TWICE + ALIAS
                  """,
                  """
                  #line 8
                  1 + 8 * 2
                  3 * 2 4 * 2
                  1 2 3 EVEN
                  TWICE + TWICE
                  """)
}

// Conditions have the operators and the precedence of C, on 32-bit integers that wrap.
#test
{
    const TrueConditions: [?] string = [
        "1 + 2 * 3 == 7 && (1 + 2) * 3 == 9",
        "7 / 2 == 3 && -7 % 3 == -1",
        "(6 & 3 | 8 ^ 1) == 11",
        "5 > 4 > 0 && 1 << 33 == 2 && -8 >> 1 == -4",
        "0xFFFFFFFF < 0 && 2147483647 + 1 < 0",
        "!!1 && - - 1 && ~0 == -1 && 010 == 8",
        "defined(ONE) && !defined TWO && TWO == 0",
        "TWICE(ONE) == 2",
        "VULKAN == 100 && __VERSION__ == 460 && GL_core_profile && GL_FRAGMENT_SHADER"]
    for condition in TrueConditions
    {
        const Text = """
                     #define ONE 1
                     #define TWICE(a) (a * 2)
                     #if %
                     yes
                     #else
                     no
                     #endif
                     """
        requireTokens(Format.toString(Text, condition), "#line 4\nyes")
    }
}

// Only one part of a group is active, and the text of the others is free but for its directives.
#test
{
    requireTokens("""
                  #if 0
                  #if 1
                  #elif not a condition (
                  #else
                  #endif
                  #unknown " ' $ @
                  #error skipped
                  /* #endif
                  */ // /* #endif
                  /* */ # /* */ elif 1 // comment
                  first /*
                  */ line
                  #elif 1 / 0
                  #else
                  third
                  #endif
                  #ifndef MISSING
                  #ifdef MISSING
                  #else
                  last
                  #endif
                  #endif
                  """,
                  """
                  #line 11
                  first
                  line
                  #line 20
                  last
                  """)
}

// `#line` numbers the line after it, and `__LINE__` and `__FILE__` read what it sets.
#test
{
    requireTokens("""
                  a __LINE__ __FILE__
                  #line 100 7
                  b __LINE__ __FILE__
                  #define BASE 200
                  #line BASE + 1
                  c __LINE__
                  #line 5 "included.glsl"
                  d
                  """,
                  """
                  a 1 0
                  #line 100
                  b 100 7
                  #line 201
                  c 201
                  #line 5
                  d
                  """)
}

// A backslash joins two lines, whatever ends them, even inside a token.
#test
{
    var text: String = "#define SUM 1 + \\\n 2\nSUM\n// comment \\\nstill comment\nna\\\nme 1\\\n2 <\\\n<= x"
    let expected     = "#line 3\n1 + 2\n#line 7\nname\n12\n<<= x"
    for 2
    {
        requireTokens(text, expected)
        text.replace("\n", "\r\n")
    }
}

// Definitions of a source stand before its text. One without a value is empty.
#test
{
    const Defines: [?] Define = [{"COUNT", "16"}, {"FLAG"}, {"F(x)", "(x)"}]
    requireTokens("a COUNT FLAG b F(1)\n#ifdef FLAG\nc\n#endif",
                  "a 16 b (1)\n#line 3\nc",
                  Defines)
}

const ExplicitTypes = "#extension GL_EXT_shader_explicit_arithmetic_types : require\n"

// Integers keep their bits and their type.
#test
{
    struct IntegerCase { text: string, kind: Glsl.TokenKind, bits: u64 }

    const Cases: [?] IntegerCase = [
        {"0",                      .IntLiteral,    0},
        {"4294967295",             .IntLiteral,    0xFFFFFFFF},
        {"0777",                   .IntLiteral,    0x1FF},
        {"0xaBcDu",                .UIntLiteral,   0xABCD},
        {"17s",                    .Int16Literal,  17},
        {"65535US",                .UInt16Literal, 65535},
        {"0x7FFFFFFFFFFFFFFFl",    .Int64Literal,  0x7FFFFFFFFFFFFFFF},
        {"18446744073709551615ul", .UInt64Literal, 0xFFFFFFFFFFFFFFFF}]
    var stream: Glsl.TokenStream
    for ref case_ in Cases
    {
        expect tokensOf(joined(ExplicitTypes, case_.text), ref stream)
        let token  = stream.tokens[0]
        let isWide = token.kind == .Int64Literal or token.kind == .UInt64Literal
        Swag.require(token.kind == case_.kind, case_.text)
        Swag.require((isWide ? stream.wide[token.value] : token.value) == case_.bits, case_.text)
        Swag.require(stream.tokens[1].kind == .EndOfFile, case_.text)
    }
}

// Floats of every type are the nearest `f64`.
#test
{
    struct FloatCase { text: string, kind: Glsl.TokenKind, bits: u64 }

    const Cases: [?] FloatCase = [
        {"1.0",                                   .FloatLiteral,   0x3FF0000000000000},
        {".1",                                    .FloatLiteral,   0x3FB999999999999A},
        {"08.5f",                                 .FloatLiteral,   0x4021000000000000},
        {"1e23",                                  .FloatLiteral,   0x44B52D02C7E14AF6},
        {"9007199254740993.",                     .FloatLiteral,   0x4340000000000000},
        {"3.14159265358979323846264338327950288", .FloatLiteral,   0x400921FB54442D18},
        {"2.2250738585072014E-308",               .FloatLiteral,   0x0010000000000000},
        {"5e-324",                                .FloatLiteral,   1},
        {"1.5LF",                                 .DoubleLiteral,  0x3FF8000000000000},
        {"0.25hf",                                .Float16Literal, 0x3FD0000000000000}]
    var stream: Glsl.TokenStream
    for ref case_ in Cases
    {
        expect tokensOf(joined(ExplicitTypes, case_.text), ref stream)
        let token = stream.tokens[0]
        Swag.require(token.kind == case_.kind, case_.text)
        Swag.require(stream.wide[token.value] == case_.bits, case_.text)
        Swag.require(stream.tokens[1].kind == .EndOfFile, case_.text)
    }
}

// A word of an extension is an ordinary name until the extension is on.
#test
{
    var stream: Glsl.TokenStream
    expect tokensOf("""
                    rayQueryEXT
                    #extension GL_EXT_ray_query : enable
                    rayQueryEXT
                    #extension GL_EXT_ray_query : disable
                    rayQueryEXT
                    #extension GL_UNKNOWN : enable
                    """,
                    ref stream)
    Swag.require(stream.tokens[0].kind == .Identifier)
    Swag.require(stream.tokens[1].kind == .TypeName)
    Swag.require(stream.tokens[2].kind == .Identifier)
    Swag.require(not (stream.extensions & .RayQuery))

    // Each token knows the extensions of its place.
    Swag.require(not (stream.extensionsAt(0) & .RayQuery))
    Swag.require(cast(bool, stream.extensionsAt(1) & .RayQuery))
    Swag.require(not (stream.extensionsAt(2) & .RayQuery))
}

// The stream tells where `#pragma STDGL invariant(all)` starts to act and where a file starts. The
// other pragmas change nothing.
#test
{
    var stream: Glsl.TokenStream
    expect tokensOf("""
                    #pragma optimize(off)
                    a
                    #line 10 "included.glsl"
                    b
                    #pragma STDGL invariant(all)
                    #line 5 0
                    c
                    #pragma STDGL invariant(all)
                    """,
                    ref stream)
    Swag.require(stream.invariantFrom == 2)
    Swag.require(stream.files.count == 2)
    Swag.require(stream.files[0].at == 1 and stream.names.text(stream.files[0].name) == "included.glsl")
    Swag.require(stream.files[1].at == 2 and stream.files[1].name == 0)

    expect tokensOf("a", ref stream)
    Swag.require(stream.invariantFrom == Swag.U32.Max and stream.files.count == 0)
}

// Each mistake stops the shader with its line and its reason.
#test
{
    struct ErrorCase { text, message: string }

    const Cases: [?] ErrorCase = [
        {"a\n$", "2: error: the character '$' starts no token"},
        {"\"text\"", "1: error: a string has no use outside of a directive, and GL_EXT_debug_printf is not supported"},
        {"half", "1: error: 'half' is a reserved word"},
        {"a\n/* b\nc", "2: error: the comment has no '*/'"},
        {"{\n{ }", "1: error: '{' has no '}'"},
        {"{ }\n}", "2: error: '}' closes no '{'"},

        // Literals
        {"0x", "1: error: the hexadecimal literal has no digit"},
        {"08", "1: error: the octal literal has a digit above 7"},
        {"4294967296", "1: error: the integer literal is too large"},
        {"1l", "1: error: a 64-bit integer literal needs an extension the shader does not enable"},

        // Directives
        {"#define F(a, a)", "1: error: two parameters of the macro have the same name"},
        {"#define F(a", "1: error: the parameters of the macro have no closing parenthesis"},
        {"#define F(1)", "1: error: a parameter of the macro is not a name"},
        {"#define GL_A", "1: error: the macro 'GL_A' belongs to the language"},
        {"#define A 1\n#define A 1\n#define A 2", "3: error: the macro 'A' is already defined another way"},
        {"#undef A B", "1: error: '#undef' ends before the end of its line"},
        {"#version 460", "1: error: '#version' does not come first"},
        {"#extension GL_NONE : require", "1: error: the extension 'GL_NONE' is not supported"},
        {"#extension all : enable", "1: error: '#extension all' can only be 'warn' or 'disable'"},
        {"#include \"a\"", "1: error: '#include' is not expanded before the shader compiles"},
        {"#error  no luck ", "1: error: no luck "},
        {"#nothing", "1: error: '#nothing' is not a directive"},
        {"#pragma use_vulkan_memory_model", "1: error: '#pragma use_vulkan_memory_model' is not supported"},
        {"#pragma STDGL invariant(some)", "1: error: '#pragma STDGL' is not followed by 'invariant(all)'"},
        {"#pragma STDGL invariant(all) a", "1: error: '#pragma' ends before the end of its line"},
        {"a #define B", "1: error: a directive starts its line, and a token precedes this one"},

        // Groups and conditions
        {"a\n#if 1\n#if 0\n#endif", "2: error: '#if' has no '#endif'"},
        {"#if 0\n\n#ifdef A", "3: error: '#if' has no '#endif'"},
        {"#endif", "1: error: '#endif' closes no '#if'"},
        {"#else", "1: error: '#else' belongs to no '#if'"},
        {"#if 0\n#else\n#elif 1\n#endif", "3: error: '#elif' follows the '#else' of its group"},
        {"#if\n#endif", "1: error: the condition lacks a value"},
        {"#if (1\n#endif", "1: error: the condition lacks a closing parenthesis"},
        {"#if 1 2\n#endif", "1: error: the condition of '#if' ends before the end of its line"},
        {"#if 0 && 1 / 0\n#endif", "1: error: the condition divides by zero"},

        // Macros
        {"#define F(a, b) a\nF(1)", "2: error: the call of the macro 'F' has fewer than 2 arguments"},
        {"#define F(a) a\nF(1, 2)", "2: error: the call of the macro 'F' has more than 1 arguments"},
        {"#define F(a) a\nF(1", "3: error: the call of the macro 'F' has no closing parenthesis"},
        {"#define F(a) a\n#if F(\n1)\n#endif", "2: error: the call of the macro 'F' continues on the next line"},
        {"#define P ## a\nP", "2: error: '##' has nothing on its left"},
        {"#define P a ##\nP", "2: error: '##' has nothing on its right"},
        {"#define P(a, b) a##b\nP(+, *)", "2: error: '##' makes '+*', which is not a token"},
        {"#define P(a, b) a##b\nP(1, 2)", "2: error: '##' joins a name or an operator, and has something else on its left"}]
    for ref case_ in Cases
    {
        requireDiagnostic(case_.text, joined("test:", case_.message))
    }
}

// A definition of the source is named, since it has no line, and `#version` cannot be missing.
#test
{
    const Defines: [?] Define = [{"GOOD", "1"}, {"BAD", "1 /*"}]
    requireDiagnostic("a", "test: error: in the definition of 'BAD': the comment has no '*/'", Defines)

    var stream: Glsl.TokenStream
    requireError(try Glsl.preprocess(Source{text: "", stage: .Vertex}, ref stream), Vulkan.Shader.CompileError)
    requireError(try Glsl.preprocess(Source{text: "void main() {}", stage: .Vertex}, ref stream), Vulkan.Shader.CompileError)
    requireError(try Glsl.preprocess(Source{text: "#version 330", stage: .Vertex}, ref stream), Vulkan.Shader.CompileError)
}

// What grows or nests without end stops with an error.
#test
{
    var doubling: String = "#define A0 x x\n"
    for index in 40_u32
    {
        doubling.appendFormat("#define A% A% A%\n", index + 1, index, index)
    }

    requireDiagnostic(joined(doubling, "A40"), "test:42: error: the shader has too many tokens")

    const Double = "#define D(x) x x\n"
    requireDiagnostic(joined(Double, nested("D(", "1", ")", 40)), "test:2: error: the arguments of macros expand to too many tokens")
    requireDiagnostic(joined("#define SAME(x) x\n", nested("SAME(", "1", ")", 500)), "test:2: error: the calls of macros are nested too deeply")
    requireDiagnostic(joined("#if ", nested("(", "1", ")", 5000)), "test:1: error: the condition is nested too deeply")
    requireDiagnostic(nested("#if 1\n", "", "#endif\n", 100), "test:66: error: the '#if' groups are nested too deeply")
    requireDiagnostic(nested("aaaaaaaa", "", "", 5000), "test:1: error: the name is too long")
}

// Returns `middle` between `count` times `left` and `count` times `right`.
func nested(left, middle, right: string, count: u32)->String
{
    var result: #returntype
    for count
    {
        result.append(left)
    }

    result.append(middle)
    for count
    {
        result.append(right)
    }

    return result
}

// A shader cut at any place gives its tokens or an error, and a stream that failed serves again.
#test
{
    const Text = """
                 #define JOIN(a, b) a##b /* one */ // two
                 #if defined(JOIN) && (0x1F > 1) || 1.5e3
                 #extension GL_EXT_ray_query : enable
                 #elif 0
                 #line 7 "file"
                 #endif
                 void main() { vec4 JOIN(col, or1) = vec4(1.5e+3f, .5, 0x1Fu, JOIN(x, y)) <<= 2; }
                 """
    var stream: Glsl.TokenStream
    for count in Text.count
    {
        discard catch tokensOf(Text[0 until count], ref stream)
    }

    expect tokensOf("#undef JOIN\nJOIN", ref stream)
    Swag.require(stream.tokens[0].kind == .Identifier and stream.tokens[1].kind == .EndOfFile)
}
