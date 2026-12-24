#global private

using Core

const OpString = 7_u32
const OpLine   = 8_u32

// Compiles the fragment shader `text` with its debug information.
func compileDebug(text: string, optimization: Vulkan.Shader.OptimizationLevel = .None)->Array!{u32} fail
{
    var compiler: Vulkan.Shader.Compiler
    return try compiler.compile({text: text, stage: .Fragment, fileName: "test.glsl", compileOptions: {optimization: optimization, debugInfo: true}})
}

// Returns the `file:line` places the OpLine instructions of `words` name, in order.
func placesOf(words: [..] const u32)->String
{
    var result: #returntype
    var files:  HashTable!{u32, String}
    var at = 5_u64
    while at < words.count
    {
        let count = words[at] >> 16
        switch words[at] & 0xFFFF
        {
        case OpString:

            // The words of a text end with at least one zero byte.
            let bytes = Swag.makeSlice(cast([*] const u8, cast(*const void, ref words[at + 2])), (count - 2) * 4)
            discard files.add(words[at + 1], String.from(cast(string, bytes[0 until Utf8.indexOf(cast(string, bytes), '\0')])))

        case OpLine:
            result.appendFormat("%:% ", files[words[at + 1]], words[at + 2])
        }

        at += count
    }

    return result
}

// A module without optimization names the line of each statement and of each part of a loop. An
// optimized module names none.
#test
{
    const Text = """
                 #version 460
                 layout(location = 0) out vec4 o; layout(location = 1) flat in int n;
                 float g(float x)
                 {
                     return x * 2.0;
                 }
                 void main()
                 {
                     float s = 0.0;
                     for (int i = 0; i < n; i++)
                     {
                         if (i == 3)
                             continue;
                         s += g(float(i));
                     }
                     switch (n)
                     {
                     case 1: s = 2.0; break;
                     default: s += 1.0;
                     }
                     bool b = n > 2 && s > 3.0;
                     o = vec4(s, b ? 1.0 : 0.0,
                         0.0, 1.0);
                 }
                 """
    var expected: String

    // The first line of the text is empty.
    let lines: [?] u32 = [6, 10, 11, 11, 11, 13, 14, 15, 11, 17, 19, 20, 22, 23]
    for line in lines
    {
        expected.appendFormat("test.glsl:% ", line)
    }

    let words  = expect compileDebug(Text)
    let places = placesOf(words.toSlice())
    Swag.require(places == expected, places)
    let optimized = expect compileDebug(Text, .Performance)
    Swag.require(placesOf(optimized.toSlice()).isEmpty())
    let plain = expect compileGlsl(Text, .Fragment)
    Swag.require(placesOf(plain.toSlice()).isEmpty())
}

// `#line` names another file by its text, and the source itself by zero.
#test
{
    let words  = expect compileDebug("""
                                    #version 450
                                    #extension GL_GOOGLE_cpp_style_line_directive : enable
                                    layout(location = 0) out vec4 o;
                                    void main() {
                                    #line 50 "other.glsl"
                                    o = vec4(1);
                                    #line 7
                                    o += vec4(2);
                                    #line 9 0
                                    o += vec4(4);
                                    }
                                    """)
    let places = placesOf(words.toSlice())
    Swag.require(places == "other.glsl:50 other.glsl:7 test.glsl:9 ", places)
}
