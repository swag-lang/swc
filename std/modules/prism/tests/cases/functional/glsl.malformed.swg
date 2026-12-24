#global private

using Core

// A shader that uses most of the grammar, to cut and to damage.
const Healthy = """
                #version 450
                #extension GL_EXT_nonuniform_qualifier : enable
                #define SCALE(x) ((x) * 2.0)
                #if defined(SCALE) && 1 + 1 == 2
                layout(local_size_x = 4) in;
                #endif
                struct Item { vec4 color; uint list[3]; };
                layout(std430, set = 0, binding = 0) buffer Items { Item items[]; };
                layout(set = 0, binding = 1) uniform sampler2D pictures[];
                const float Table[2] = float[](0.5, 1.5e1);
                float weigh(in vec3 v, inout float sum) { sum += dot(v, v.zyx); return sum > 1.0 ? sum : -v.x; }
                /* The entry point. */
                void main()
                {
                    uint index = gl_GlobalInvocationID.x;
                    float sum = Table[index & 1u];
                    for (int k = 0; k < 3; ++k) { if (k == 1) continue; sum -= SCALE(float(items[index].list[k])); }
                    switch (index) { case 0u: sum = 1.0; break; default: sum *= 2.0; }
                    items[index].color.xy = textureLod(pictures[nonuniformEXT(index)], vec2(sum), 0.0).yx; // Done.
                    items[index].color.w = weigh(items[index].color.xyz, sum);
                }

                """

// Compiles `text`, which may be invalid: the compiler returns either a module that parses or a
// diagnostic, and never stops the program.
func requireHandled(text: string)
{
    let words = catch compileGlsl(text) as error
    {
        Swag.require(Errors.message(error).count != 0)
        return
    }

    discard expect Vulkan.Shader.Reflection.parse(words.toSlice())
}

// A source cut before its last brace is refused, and never read past its end.
#test
{
    discard expect compileGlsl(Healthy)
    let end = Utf8.lastIndexOf(Healthy, "}")
    for length in end
    {
        // The copy ends where the source does, so a read past it leaves the allocation.
        var bytes: Array!{u8}
        bytes.add(cast([..] const u8, Healthy[0 until length]))
        discard glslFailure(cast(string, bytes.toSlice()), .Compute)
    }
}

// A body that closes more than it opens, then opens again, is refused.
#test
{
    for body in ["int x; ) ( x = 1;", "int x; ] [ x = 1;", "} } { int x = 1;"]
    {
        Swag.require(glslFailure(Format.toString("#version 450\nvoid main() { % }\n", body), .Compute).count > 0)
    }
}

// A source with damaged, removed or doubled bytes compiles or is refused.
#test
{
    const Damage = "(){}[];,.#\"\\\n\0\x7F=+-*/<>&|^?:0x9e_a "
    var random = 0x1234_5677_u32
    for 4000
    {
        var bytes: Array!{u8}
        bytes.add(cast([..] const u8, Healthy))
        for 1 + random % 3
        {
            random = random * #wrap 1664525 + #wrap 1013904223
            let at = (random >> 8) % bytes.count
            switch random >> 5 & 3
            {
            case 0:  bytes.removeAtOrdered(at)
            case 1:  bytes.insertAt(at, bytes[at])
            case 2:  bytes[at] = Damage[random >> 20 & 31]
            default: bytes[at] = cast(u8, random >> 24)
            }
        }

        requireHandled(cast(string, bytes.toSlice()))
    }
}

// A statement that repeats `opening` and `closing` around `middle`.
struct Nesting
{
    before, opening, middle, closing, after: string
}

// Returns a program whose body is `nesting`, `count` levels deep.
func nested(nesting: Nesting, count: u32)->String
{
    var result: #returntype = "#version 450\nlayout(local_size_x = 1) in;\nint a[2] = int[2](0, 1);\nvoid main() { int x = 1; "
    result += nesting.before
    for count
    {
        result += nesting.opening
    }

    result += nesting.middle
    for count
    {
        result += nesting.closing
    }

    result += nesting.after
    result += " }\n"
    return result
}

// A hundred levels compile. Twenty thousand compile or are refused, without exhausting the stack.
#test
{
    let nestings: [?] Nesting = [
        {"x = ",  "(",                        "1",      ")",    ";"},
        {"x = ",  "abs(",                     "x",      ")",    ";"},
        {"x = ",  "int(",                     "x",      ")",    ";"},
        {"x = ",  "a[",                       "0",      "]",    ";"},
        {"x = ",  "x == 1 ? 2 : ",            "3",      "",     ";"},
        {"x = ",  "x == 1 ? ",                "3",      " : 2", ";"},
        {"x = 1", " + 1",                     "",       "",     ";"},
        {"",      "x = ",                     "1",      "",     ";"},
        {"x = ",  "- ",                       "x",      "",     ";"},
        {"int b", "[1]",                      "",       "",     ";"},
        {"",      "struct { int m; ",         "",       "} s;", ""},
        {"",      "{ ",                       "x = 2;", " }",   ""},
        {"",      "if (x == 1) ",             "x = 2;", "",     ""},
        {"",      "if (x == 1) x = 2; else ", "x = 3;", "",     ""},
        {"",      "for (; x < 3;) ",          "x++;",   "",     ""},
        {"",      "switch (x) { default: ",   "x = 2;", " }",   ""}]
    for nesting in nestings
    {
        discard expect compileGlsl(nested(nesting, 100))
        requireHandled(nested(nesting, 20000))
    }
}

// Long chains of structs, each a member of the next, and of functions, each called by the next, compile
// or are refused in the same way.
#test
{
    func chained(count: u32)->[2] String
    {
        var structs:   String = "#version 450\nstruct S0 { int m; };\n"
        var functions: String = "#version 450\nint f0(int x) { return x; }\n"
        for level in 1 until count
        {
            structs.appendFormat("struct S% { S% m; };\n", level, level - 1)
            functions.appendFormat("int f%(int x) { return f%(x) + 1; }\n", level, level - 1)
        }

        structs.appendFormat("S% last;\nvoid main() { S% s = last; }\n", count - 1, count - 1)
        functions.appendFormat("void main() { int x = f%(1); }\n", count - 1)
        return [#move structs, #move functions]
    }

    for text in chained(100)
    {
        discard expect compileGlsl(deref text)
    }

    for text in chained(4000)
    {
        requireHandled(deref text)
    }
}

// Names, numbers and macros without end are refused or compiled, without exhausting the memory.
#test
{
    var name:   String = "#version 450\nint "
    var number: String = "#version 450\nfloat x = 1"
    var groups: String = "#version 450\n"
    for 20000
    {
        name   += "a"
        number += "0"
        groups += "#if 1\n"
    }

    name   += "; void main() {}\n"
    number += ".0; void main() {}\n"
    groups += "void main() {}\n"
    requireHandled(name)
    requireHandled(number)
    requireHandled(groups)

    // Each macro doubles the one before it.
    var doubling: String = "#version 450\n#define M0 1 + 1\n"
    for level in 1 until 40
    {
        doubling.appendFormat("#define M% M% + M%\n", level, level - 1, level - 1)
    }

    doubling += "void main() { int x = M39; }\n"
    requireHandled(doubling)
}

// Empty sources, sources without a supported version and binary data are refused.
#test
{
    discard glslFailure("")
    discard glslFailure("\n")
    discard glslFailure("void main() {}\n")
    discard glslFailure("#version 450")
    discard glslFailure("#version 100\nvoid main() {}\n")
    discard glslFailure("\0\0\0\0")
    discard glslFailure("\x03\x02\x23\x07\x01\x06\x01\x01")
}
