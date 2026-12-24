#global private

using Core

// Exponential, common and geometric functions on inputs whose results are exact.
#test
{
    requireGlslFloats("""
                      void main()
                      {
                          vec3 a = vec3(f(0), f(1), f(2));
                          vec3 b = vec3(3.0, 0.0, 4.0);
                          put(0, abs(a.x)); put(1, sign(a.x)); put(2, floor(a.y)); put(3, ceil(a.y));
                          put(4, trunc(-a.y)); put(5, fract(a.y)); put(6, mod(a.x, 3.0)); put(7, roundEven(a.y));
                          put(8, min(a.x, a.y)); put(9, max(a, 1.0).y); put(10, clamp(a.x, -1.0, 1.0));
                          put(11, mix(2.0, 4.0, 0.25)); put(12, mix(b, a, bvec3(true, false, true)).z);
                          put(13, step(a.x, 0.0)); put(14, smoothstep(0.0, 1.0, 0.5));
                          put(15, sqrt(16.0 * a.z)); put(16, inversesqrt(a.z)); put(17, exp2(a.z)); put(18, log2(a.z));
                          put(19, pow(a.z, 2.0)); put(20, fma(a.x, a.y, a.z));
                          put(21, length(b)); put(22, distance(b, b + vec3(0.0, 2.0, 0.0))); put(23, dot(a, b));
                          put(24, cross(vec3(1, 0, 0), vec3(0, 1, 0)).z); put(25, normalize(b).x);
                          put(26, faceforward(b, vec3(0, 0, 1), vec3(0, 0, 1)).z); put(27, reflect(vec3(1, -1, 0), vec3(0, 1, 0)).y);
                          put(28, refract(vec3(0, -1, 0), vec3(0, 1, 0), 0.5).y); put(29, ldexp(a.y, 3));
                          float whole; put(30, modf(a.y, whole)); put(31, whole);
                          int power; put(32, frexp(12.0 * a.z / 4.0, power)); put(33, float(power));
                      }
                      """,
                      [-4, 2.5, 4],
                      [4, -1, 2, 3, -2, 0.5, 2, 2, -4, 2.5, -1, 2.5, 4, 1, 0.5, 8, 0.5, 16, 2, 16, -6,
                       5, 2, 4, 1, 0.6, -4, 1, -1, 20, 0.5, 2, 0.75, 4],
                      0.000001)
}

// Trigonometric and hyperbolic functions, with `atan` in both forms.
#test
{
    requireGlslFloats("""
                      void main()
                      {
                          float x = f(0);
                          put(0, radians(180.0)); put(1, degrees(x * 3.14159265)); put(2, sin(x)); put(3, cos(x)); put(4, tan(x));
                          put(5, asin(x)); put(6, acos(x)); put(7, atan(x)); put(8, atan(x, -1.0));
                          put(9, sinh(x)); put(10, cosh(x)); put(11, tanh(x));
                          put(12, asinh(x)); put(13, acosh(x + 1.0)); put(14, atanh(x)); put(15, exp(x)); put(16, log(x));
                      }
                      """,
                      [0.5],
                      [3.1415927, 90, 0.47942554, 0.87758256, 0.5463025, 0.5235988, 1.0471976, 0.46364760, 2.6779450,
                       0.52109531, 1.1276260, 0.46211716, 0.48121183, 0.96242365, 0.54930614, 1.6487213, -0.69314718],
                      0.00001)
}

// Integer functions count, find, extract and insert bits, and carry between two words.
#test
{
    requireGlsl("""
                void main()
                {
                    uint a = i[0];
                    o[0] = uint(bitCount(a)); o[1] = uint(findLSB(a)); o[2] = uint(findMSB(a)); o[3] = bitfieldReverse(a);
                    o[4] = bitfieldExtract(a, 4, 8); o[5] = uint(bitfieldExtract(int(a), 28, 4)); o[6] = bitfieldInsert(a, 0xFFu, 8, 4);
                    o[7] = uint(findMSB(-1)); o[8] = uint(findLSB(0u));
                    uint carry, borrow, high, low;
                    o[9] = uaddCarry(a, a, carry); o[10] = carry;
                    o[11] = usubBorrow(1u, a, borrow); o[12] = borrow;
                    umulExtended(a, 16u, high, low); o[13] = high; o[14] = low;
                    o[15] = uint(abs(int(a))); o[16] = uint(max(int(a), 5)); o[17] = max(a, 5u); o[18] = uint(sign(int(a)));
                    o[19] = uint(any(lessThan(uvec2(a, 1u), uvec2(2u)))) + uint(all(notEqual(uvec2(a, 1u), uvec2(2u)))) * 2u;
                }
                """, [0x8000_00F0], [5, 4, 31, 0x0F00_0001, 0xF, 0xFFFF_FFF8, 0x8000_0FF0, 0xFFFF_FFFF, 0xFFFF_FFFF, 0x1E0, 1, 0x7FFF_FF11, 1,
                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             8, 0xF00, 0x7FFF_FF10, 5, 0x8000_00F0, 0xFFFF_FFFF, 3])
}

// Packing functions, matrix functions and the conversions between the scalar types.
#test
{
    requireGlsl("""
                void main()
                {
                    o[0] = packUnorm4x8(vec4(1.0, 0.0, 0.5, 2.0)); o[1] = packSnorm2x16(vec2(-1.0, 1.0));
                    o[2] = packHalf2x16(vec2(1.0, -2.0)); o[3] = floatBitsToUint(unpackHalf2x16(i[0]).y);
                    o[4] = uint(unpackUnorm4x8(0xFF00FF00u).w); o[5] = uint(int(-2.75)); o[6] = uint(2.75);
                    o[7] = uint(bool(i[0])) + uint(!bool(0.0)); o[8] = floatBitsToUint(intBitsToFloat(int(i[0])));
                    mat2 m = mat2(1.0, 2.0, 3.0, 4.0);
                    o[9] = uint(-determinant(m)); o[10] = uint(transpose(m)[0][1]); o[11] = uint(inverse(m)[1][0] * 2.0);
                    o[12] = uint(matrixCompMult(m, m)[1][1]); o[13] = uint(outerProduct(vec2(2.0, 3.0), vec2(4.0, 5.0))[1][0]);
                    o[14] = uint(mat4x3(2.0)[2][2] + mat4x3(2.0)[3][2]); o[15] = uint((m * mat2(0.0, 1.0, 1.0, 0.0))[0][0]);
                }
                """,
                [0x3C00_4000],
                [0xFF80_00FF, 0x7FFF_8001, 0xC000_3C00, 0x3F80_0000, 1, 0xFFFF_FFFE, 2, 2, 0x3C00_4000, 2, 3, 3, 16, 10, 2, 3])
}

// The invocations of a workgroup share its variables, meet at barriers and change a counter one
// at a time.
#test
{
    const Text = """
                 #version 450
                 layout(local_size_x = 4, local_size_y = 2) in;
                 layout(std430, set = 0, binding = 0) readonly buffer Input { uint i[]; };
                 layout(std430, set = 0, binding = 1) coherent buffer Output { uint o[]; };
                 shared uint total;
                 shared uint marks[8];
                 void main()
                 {
                     uint self = gl_LocalInvocationIndex;
                     if (self == 0u) total = 0u;
                     memoryBarrierShared();
                     barrier();
                     marks[self] = gl_LocalInvocationID.x * 10u + gl_LocalInvocationID.y;
                     atomicAdd(total, i[self]);
                     atomicMax(o[0], i[self]);
                     barrier();
                     o[2u + self] = marks[7u - self];
                     if (self == 5u) o[1] = total * gl_WorkGroupSize.x + gl_NumWorkGroups.z;
                 }
                 """
    let words = expect compileGlsl(Text)
    SoftGpu.requireWords(runGlslWords(words.toSlice(), [1, 2, 3, 4, 50, 6, 7, 8], 10).toSlice(), [50, 325, 31, 21, 11, 1, 30, 20, 10, 0])
}

// A shader samples, fetches, gathers and measures a texture, and stores into an image.
#test
{
    const Text = """
                 #version 450
                 #extension GL_EXT_samplerless_texture_functions : require
                 layout(local_size_x = 1) in;
                 layout(std430, set = 0, binding = 1) buffer Output { uint o[]; };
                 layout(set = 0, binding = 2) uniform texture2D picture;
                 layout(set = 0, binding = 3) uniform sampler nearest;
                 layout(set = 0, binding = 4, rgba32f) uniform image2D target;
                 void main()
                 {
                     o[0] = floatBitsToUint(texelFetch(picture, ivec2(1, 0), 0).x);
                     o[1] = floatBitsToUint(textureLod(sampler2D(picture, nearest), vec2(0.25, 0.75), 0.0).x);
                     o[2] = uint(textureSize(picture, 0).x * 10 + textureSize(sampler2D(picture, nearest), 0).y);
                     vec4 four = textureGather(sampler2D(picture, nearest), vec2(0.5), 0);
                     o[3] = uint(four.x + four.y + four.z + four.w);
                     imageStore(target, ivec2(1), vec4(9.0, 8.0, 7.0, 6.0));
                     o[4] = uint(imageLoad(target, ivec2(1)).y) + uint(imageSize(target).x);
                 }
                 """
    let words   = expect compileGlsl(Text)
    var module  = expect SoftGpu.Spirv.Module.parse(words.toSlice())
    var picture = SoftGpu.makeRamp(2, 2, 1)
    var target  = SoftGpu.makeTexture2D(.Rgba32Float, 2, 2)
    var sampler: SoftGpu.Image.Sampler
    var binds:   SoftGpu.TestBindings
    let output  = binds.addZeroBuffer(0, 1, 0, 5)
    binds.addTexture(0, 2, 0, ref picture)
    binds.addSampler(0, 3, 0, ref sampler)
    binds.addTexture(0, 4, 0, ref target)
    let itf: SoftGpu.Spirv.IBindings = ref binds
    module.runCompute(unwrap module.entry("main"), itf, [1, 1, 1])
    Swag.require(cast #bit (f32, binds.word(output, 0)) == 1)
    Swag.require(cast #bit (f32, binds.word(output, 1)) == 10)
    Swag.require(binds.word(output, 2) == 22 and binds.word(output, 3) == 22 and binds.word(output, 4) == 10)
}
