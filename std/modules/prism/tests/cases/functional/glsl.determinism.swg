#global private

using Core

// The optimizer keeps every rounding of the source: it never fuses a product into a sum, turns a
// division into a product or reorders a sum. A thousand inputs give the same bits with and
// without it.
#test
{
    const Program = """
                    const float Third = 1.0 / 3.0;
                    vec3 fresnel(vec3 f0, float cosine) { return f0 + (1.0 - f0) * pow(clamp(1.0 - cosine, 0.0, 1.0), 5.0); }
                    float smith(float n, float roughness)
                    {
                        float a = roughness * roughness;
                        return 2.0 * n / (n + sqrt(a * a + (1.0 - a * a) * n * n));
                    }
                    void main()
                    {
                        for (int k = 0; k < 1000; k++)
                        {
                            float a = f(k), b = f(k + 1), c = f(k + 2);
                            vec3 v = vec3(a, b, c);
                            mat3 m = mat3(v, v.zxy * 0.1, v.yzx / 7.0);
                            float sum = a * b + c;
                            sum += (a - a * 0.3) + 0.1 * c - 0.0;
                            sum = sum * 3.0 / 9.0 + (a + 0.1) + 0.2 - b / 10.0;
                            sum += dot(m * v, v * m) * Third + smith(fract(abs(a)), 0.4);
                            vec3 color = fresnel(vec3(0.04, 0.5, 0.91), abs(b)) * sum + v / max(c, 1.0e-3);
                            for (int octave = 0; octave < 3; octave++) color = color * 1.7 + sin(color.yzx) * 0.0 + a;
                            put(k * 4, sum); put(k * 4 + 1, color.x); put(k * 4 + 2, color.y); put(k * 4 + 3, -(-color.z) * 1.0);
                        }
                    }
                    """

    // Magnitudes from 2^-15 to 2^16, of both signs.
    var random = 0x9E37_79B9_u32
    var input: Array!{u32}
    for 1002
    {
        random ^= random << 13
        random ^= random >> 17
        random ^= random << 5
        input.add((random & 0x807F_FFFF) | (112 + (random >> 23 & 31)) << 23)
    }

    var text: String = GlslComputeHeader
    text += Program
    let plain     = expect compileGlsl(text)
    let optimized = expect compileGlsl(text, optimization: .Performance)
    Swag.require(optimized.count < plain.count)
    let expected = runGlslWords(plain.toSlice(), input.toSlice(), 4000)
    let actual   = runGlslWords(optimized.toSlice(), input.toSlice(), 4000)
    SoftGpu.requireWords(actual.toSlice(), expected.toSlice())
}

// Returns a program of `count` functions that call one another, large enough to be compiled by
// several threads.
func largeProgram(count: u32)->String
{
    const Function = """
                     uint function%(uint x)
                     {
                         Step s = Step(vec4(x) * %.5, x + %u);
                         for (int k = 0; k < 3; k++) { s.value += vec4(k, 1.0, x, 0.5); if (s.count > 7u) s.count ^= uint(s.value.x); }
                         return s.count + (x > 3u ? function%(x - 1u) : floatBitsToUint(s.value.y));
                     }

                     """
    var result: #returntype = GlslComputeHeader
    result += "struct Step { vec4 value; uint count; };\nuint function0(uint x) { return x; }\n"
    for index in 1 until count
    {
        result.appendFormat(Function, index, index, index, index - 1)
    }

    result.appendFormat("void main() { o[0] = function%(i[0]); }\n", count - 1)
    return result
}

// Compiling a source again, alone or beside other compilations, writes the same words: the
// threads that share the functions of a large shader never show in its module.
#test
{
    const Compilations = 16
    let large             = largeProgram(400)
    let small             = largeProgram(3)
    var largeWords, smallWords: [Compilations] Array!{u32}
    let largeText: string = large
    let smallText: string = small
    parallel for |ref largeWords, ref smallWords, largeText, smallText| index in Compilations
    {
        largeWords[index] = expect compileGlsl(largeText)
        smallWords[index] = expect compileGlsl(smallText, optimization: .Performance)
    }

    let expectedLarge = expect compileGlsl(large)
    let expectedSmall = expect compileGlsl(small, optimization: .Performance)
    for index in Compilations
    {
        Swag.require(largeWords[index].toSlice() == expectedLarge.toSlice())
        Swag.require(smallWords[index].toSlice() == expectedSmall.toSlice())
    }
}

// A work that is asked to stop still gets every function of a large shader: others can wait for the same words.
#test
{
    var text     = largeProgram(400)
    let expected = expect compileGlsl(text)
    var words: Array!{u32}
    var task:  Task!{void}
    task.submit(func|ref task, ref words, ref text|()
    {
        task.cancel()
        words = expect compileGlsl(text)
    })
    task.wait()
    Swag.require(words.toSlice() == expected.toSlice())
}
