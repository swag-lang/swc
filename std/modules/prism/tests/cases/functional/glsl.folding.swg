#global private

using Core

// Integer constant expressions size arrays and label cases, with the wrapping, the signed shifts
// and the truncating division of the language.
#test
{
    requireGlsl("""
                const int Count = (3 + 5) * 2 / 4;
                const uint Mask = ~0u >> 28;
                const int Last = Count - 1;
                int list[Count * 2 - Last];
                void main()
                {
                    o[0] = uint(list.length());
                    o[1] = Mask;
                    o[2] = uint(-7 / 2);
                    o[3] = uint(-16 >> 2);
                    o[4] = 0xFFFFFFFFu * 0xFFFFFFFFu + 3u;
                    o[5] = uint(2147483647 + 1);
                    o[6] = uint(Count > 3 ? 11 : 22);
                    o[7] = uint((5 ^ 3) | (8 & 12) << 1);
                    switch (Count) { case Last + 1: o[8] = 1u; break; default: o[8] = 2u; }
                    o[9] = uint(7 % 4 == 3 && !(1 >= 2));
                }
                """,
                [0],
                [5, 15, 0xFFFF_FFFD, 0xFFFF_FFFC, 4, 0x8000_0000, 11, 22, 1, 1])
}

// Constant vectors, matrices, arrays and structures fold through swizzles, indices, members and
// constructors to the words the same expression computes at run time.
#test
{
    requireGlslFloats("""
                      struct Light { vec3 color; float power; };
                      const vec4 Base = vec4(1.0, 2.0, 3.0, 4.0);
                      const mat2 Turn = mat2(0.0, 1.0, -1.0, 0.0);
                      const float Table[4] = float[](0.5, 0.25, 0.125, 1.0 / 16.0);
                      const Light Sun = Light(vec3(0.25), 8.0);
                      const vec2 Spun = Turn * Base.xy;
                      void main()
                      {
                          put(0, Base.wzyx[1]);
                          put(1, Spun.x); put(2, Spun.y);
                          put(3, Table[2] + Table[Table.length() - 1]);
                          put(4, dot(Sun.color, Sun.color) * Sun.power);
                          put(5, (Base * 0.5 - 1.0).z);
                          put(6, float(Base == vec4(1, 2, 3, 4)));
                          put(7, mat3(Turn)[2][2]);
                          vec4 live = Base * f(0);
                          mat2 turning = Turn * f(0);
                          put(8, (turning * live.xy).x);
                          put(9, 1e-3); put(10, .5e2); put(11, 3.f);
                      }
                      """,
                      [1],
                      [3, -2, 1, 0.1875, 1.5, 0.5, 1, 1, -2, 0.001, 50, 3])
}

// A specialization constant keeps its default value and its identifier, alone or in an operation.
#test
{
    const Text = """
                 #version 450
                 layout(local_size_x = 1) in;
                 layout(constant_id = 7) const uint Scale = 5u;
                 layout(constant_id = 8) const bool Flag = true;
                 layout(std430, set = 0, binding = 0) readonly buffer Input { uint i[]; };
                 layout(std430, set = 0, binding = 1) buffer Output { uint o[]; };
                 void main() { o[0] = Scale + i[0]; if (Flag) o[1] = 2u; }
                 """
    let words = expect compileGlsl(Text)
    SoftGpu.requireWords(runGlslWords(words.toSlice(), [100], 2).toSlice(), [105, 2])

    const OpDecorate       = 71_u32
    const DecorationSpecId = 1_u32
    var found  = 0_u32
    var offset = 5_u64
    while offset < words.count
    {
        let header = words[offset]
        if header & 0xFFFF == OpDecorate and words[offset + 2] == DecorationSpecId
        {
            found |= 1_u32 << words[offset + 3]
        }

        offset += header >> 16
    }

    Swag.require(found == (1_u32 << 7 | 1_u32 << 8))
}

// A shader cannot compare floats in a specialization constant operation: the conversion of a
// float specialization constant to a Boolean is an ordinary instruction.
#test
{
    const Text = """
                 #version 450
                 layout(local_size_x = 1) in;
                 layout(constant_id = 0) const float Scale = 1.0;
                 layout(std430, set = 0, binding = 0) readonly buffer Input { uint i[]; };
                 layout(std430, set = 0, binding = 1) buffer Output { uint o[]; };
                 void main()
                 {
                     bvec2 both = bvec2(vec2(Scale));
                     o[0] = bool(Scale) ? i[0] : 1u;
                     o[1] = both.y ? 2u : 3u;
                 }
                 """
    let words = expect compileGlsl(Text)
    SoftGpu.requireWords(runGlslWords(words.toSlice(), [100], 2).toSlice(), [100, 2])

    const OpSpecConstantOp = 52_u32
    const OpFUnordNotEqual = 183_u32
    var offset = 5_u64
    while offset < words.count
    {
        let header = words[offset]
        Swag.require(header & 0xFFFF != OpSpecConstantOp or words[offset + 3] != OpFUnordNotEqual)
        offset += header >> 16
    }
}
