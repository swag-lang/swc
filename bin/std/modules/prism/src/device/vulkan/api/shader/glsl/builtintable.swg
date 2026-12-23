#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// How the calls of a built-in function are checked and emitted.
enum BuiltinFamily: u8
{
    None
    ExtInst          // One GLSL.std.450 instruction whose operands are the arguments.
    ExtInstSplat     // The same, once scalar arguments are repeated to the size of the vector ones.
    Core             // One core instruction whose operands are the arguments.
    CoreSplat
    Arctangent     // `atan` of one or two arguments.
    Dot
    Mix
    ModfFrexp
    Carry              // `uaddCarry` and `usubBorrow`.
    WideMultiply       // `umulExtended` and `imulExtended`.
    Matrix             // `transpose`, `determinant`, `inverse`.
    MatrixMultiply     // `matrixCompMult`.
    OuterProduct
    Interpolate
    Atomic
    Texture
    TextureQuery
    Image
    ImageAtomic
    SubpassLoad
    Barrier
    Geometry     // `EmitVertex` and its peers.
    MeshOutputs
    MeshTasks
    Subgroup
    RayQuery
}

// What a texture function takes besides the sampler and the coordinates.
#[Swag.EnumFlags]
enum TextureTraits: u16
{
    None = 0
    Projective
    Lod
    Gradient
    Offset
    Offsets
    Fetch
    Gather
}

// The signatures of a function that differ only by the type and the size of their arguments.
//
// Each type is a byte: a [[Scalar]], [[GenericScalar]] or [[SignedScalar]] in the low bits, and
// above them the number of components, zero for the size the call chooses.
struct BuiltinPattern
{
    scalars:    u16     // Types the generic scalar can be, one bit per [[Scalar]].
    outputs:    u8      // Parameters written by the function, one bit each.
    inouts:     u8      // Parameters read and written.
    minimum:    u8      // The smallest generic size: 2 when only vectors match.
    count:      u8
    result:     u8
    parameters: [8] u8
}

const GenericScalar = 13_u8     // The scalar the call chooses.
const SignedScalar  = 14_u8     // The signed type as wide as it.

#[Swag.Inline]
{
    func codeScalar(code: u8)->u8 => code & 15
    func codeRows(code: u8)->u8   => code >> 4
}

// A built-in function. The meaning of the codes depends on the family: opcodes by type of number,
// or for textures the sampler dimensions accepted without and with a depth comparison.
struct BuiltinFunction
{
    family:       BuiltinFamily
    stages:       u8     // [[StageFlags]] where it exists.
    extension:    u8     // Place of the bit of [[Extensions]] it needs plus one, or zero.
    places:       u8     // Arguments that stay places, one bit each.
    first:        u8     // Its patterns.
    count:        u8
    code:         u16
    signedCode:   u16
    unsignedCode: u16
}

const FirstBuiltin = Word.F_radians
const BuiltinCount = cast(u32, Word.V_gl_VertexIndex) - cast(u32, FirstBuiltin)

struct BuiltinTable
{
    functions: [BuiltinCount] BuiltinFunction
    patterns:  [144] BuiltinPattern
}

const Builtins = #run buildBuiltins()

// Returns the arguments of the built-in function `word` that the function writes or addresses, one
// bit each. The others are values, loaded as soon as they are evaluated.
#[Swag.Inline]
func builtinPlaceArguments(word: u32)->u32 => Builtins.functions[word - cast(u32, FirstBuiltin)].places

private
{
    const AllStages     = 0xFF_u8
    const FragmentStage = 0x10_u8
    const GeometryStage = 0x08_u8
    const ComputeStages = 0xE0_u8     // Compute, task and mesh.
    const BarrierStages = 0xE2_u8     // The same and tessellation control.
    const TaskStage     = 0x40_u8
    const MeshStage     = 0x80_u8
}

// Signatures as text. A type is a letter for the scalar and its size, `N` for a size the call
// chooses: `T` is the generic scalar, `a` the signed integer as wide as it, `f` `d` `h` float,
// double and half, `i` `l` `s` `c` the integers of 32, 64, 16 and 8 bits, upper case when unsigned
// but `u` for `uint`, `b` bool and `v` void. `>` marks an output and `&` an argument read and
// written. Before the colon stand the scalars `T` can be, after `2` when it has to be a vector.
private
{
    const FloatUnary    = "dfh: TN(TN)"
    const ShortUnary    = "fh: TN(TN)"
    const FloatBinary   = "dfh: TN(TN,TN)"
    const FloatTernary  = "dfh: TN(TN,TN,TN)"
    const FloatToScalar = "dfh: T1(TN)"
    const NumberMinMax  = "dfhislcuSLC: TN(TN,TN) TN(TN,T1)"
    const NumberCompare = "2dfhislcuSLC: bN(TN,TN)"
    const NumberUnary   = "dfhislcuSLC: TN(TN)"
    const NumberIndexed = "dfhislcuSLC: TN(TN,u1)"
    const BitUnary      = "bislcuSLC: TN(TN)"
    const BitIndexed    = "bislcuSLC: TN(TN,u1)"
    const AnyUnary      = "bdfhislcuSLC: TN(TN)"
    const AnyIndexed    = "bdfhislcuSLC: TN(TN,u1)"
    const BallotCount   = "v: u1(u4)"
    const SignedCount   = "islcuSLC: aN(TN)"
    const NoArgument    = "v: v1()"
    const IntegerAtomic = "iluL: T1(&T1,T1) T1(&T1,T1,i1,i1,i1)"
}

private struct KnownSignature
{
    text:  string
    first: u8
    count: u8
}

private struct BuiltinBuilder
{
    table:        BuiltinTable
    known:        Array!{KnownSignature}     // Signatures whose patterns are in the table.
    extension:    u8     // The extension of the next functions, as [[BuiltinFunction.extension]].
    patternCount: u32
}

impl BuiltinBuilder
{
    // Returns the patterns `signature` describes, shared between the functions of same signatures.
    mtd patterns(function: *BuiltinFunction, signature: string)
    {
        for known in .known where known.text == signature
        {
            function.first = known.first
            function.count = known.count
            return
        }

        function.first = cast(u8, .patternCount)

        var scalars: u16
        var minimum = 1_u8
        var at:      u32
        while at < signature.count
        {
            // The scalars of a group of signatures.
            if groupHead(signature, at)
            {
                scalars = 0
                minimum = 1
                while signature[at] != ':'
                {
                    if signature[at] == '2'
                    {
                        minimum = 2
                    }
                    else
                    {
                        scalars |= 1_u16 << scalarLetter(signature[at])
                    }

                    at += 1
                }

                at += 2
            }

            let pattern = ref .table.patterns[.patternCount]
            .patternCount += 1

            pattern.scalars = scalars
            pattern.minimum = minimum
            pattern.result  = typeCode(signature, at)
            at += 3
            while signature[at] != ')'
            {
                if signature[at] == ','
                {
                    at += 1
                }

                if signature[at] == '>'
                {
                    pattern.outputs |= cast(u8, 1_u32 << pattern.count)
                    at += 1
                }
                else if signature[at] == '&'
                {
                    pattern.inouts |= cast(u8, 1_u32 << pattern.count)
                    at += 1
                }

                pattern.parameters[pattern.count] = typeCode(signature, at)
                pattern.count += 1
                at += 2
            }

            at += 2
        }

        function.count = cast(u8, .patternCount - function.first)
        .known.add({text: signature, first: function.first, count: function.count})
    }

    mtd function(word: Word)->*BuiltinFunction
    {
        return ref .table.functions[cast(u32, word) - cast(u32, FirstBuiltin)]
    }

    // Declares the function `word`. An empty signature leaves the check to the family.
    mtd add(word: Word, family: BuiltinFamily, signature: string, code: u32 = 0, signed: u32 = 0, unsigned: u32 = 0, stages = AllStages)
    {
        let result = .function(word)
        Swag.require(result.family == .None)

        result.family       = family
        result.stages       = stages
        result.extension    = .extension
        result.code         = cast(u16, code)
        result.signedCode   = cast(u16, signed)
        result.unsignedCode = cast(u16, unsigned)
        .patterns(result, signature)

        for i in result.count
        {
            let pattern = ref .table.patterns[result.first + i]
            result.places |= pattern.outputs | pattern.inouts
        }
    }
}

// Returns the place of an extension bit plus one.
private func extensionPlace(extension: Extensions)->u8 => cast(u8, Math.trailingZeros(cast(u64, extension)) + 1)

// Returns whether the signatures of a group start at `at`, with the scalars before a colon.
private func groupHead(signature: string, at: u32)->bool
{
    for i in at until signature.count where signature[i] == ':' or signature[i] == '('
    {
        return signature[i] == ':'
    }

    return false
}

private func scalarLetter(letter: u8)->u8
{
    const Letters = "vbiufdcCsShlLTa"
    #assert(Letters.count == SignedScalar + 1)

    for known, index in Letters where known == letter
    {
        return cast(u8, index)
    }

    Swag.panic("unknown type letter", #curlocation)
}

private func typeCode(signature: string, at: u32)->u8
{
    let size = signature[at + 1]
    return scalarLetter(signature[at]) | (size == 'N' ? 0 : (size - '0') << 4)
}

// The shapes of samplers and images, one bit each; see [[shapeBit]].
private
{
    const D1     = 0x0001_u32
    const D2     = 0x0002_u32
    const D3     = 0x0004_u32
    const Cube   = 0x0008_u32
    const Rect   = 0x0010_u32
    const Texels = 0x0020_u32
    const Ms     = 0x0040_u32
    const D1s    = 0x0100_u32
    const D2s    = 0x0200_u32
    const Cubes  = 0x0800_u32
    const Mss    = 0x4000_u32

    const Offsettable = D1 | D2 | D3 | D1s | D2s
    const Mipped      = Offsettable | Cube | Cubes
    const Shadows     = D1 | D2 | D1s
    const AnyShadow   = Shadows | Rect | Cube | D2s | Cubes
}

// Returns the bit of the shape of `image` in the shape sets of the texture functions.
#[Swag.Inline]
func shapeBit(image: ImageShape)->u32
{
    let dimension = image.multisampled ? 6_u32 : cast(u32, image.dim)
    return 1_u32 << (dimension + (image.arrayed ? 8 : 0))
}

impl BuiltinBuilder
{
    mtd extInst(word: Word, signature: string, code: GlslOp, signed: GlslOp = .None, unsigned: GlslOp = .None, family = BuiltinFamily.ExtInst, stages = AllStages)
    {
        .add(word, family, signature, cast(u32, code), cast(u32, signed), cast(u32, unsigned), stages)
    }

    mtd core(word: Word, signature: string, code: SpvOp, signed: SpvOp = .Nop, unsigned: SpvOp = .Nop, family = BuiltinFamily.Core, stages = AllStages)
    {
        .add(word, family, signature, cast(u32, code), cast(u32, signed), cast(u32, unsigned), stages)
    }

    // Declares a function that takes a sampler of the shapes of a set.
    mtd texture(word: Word, shapes, shadows: u32, traits: TextureTraits = .None, stages = AllStages)
    {
        .add(word, .Texture, "", shapes, shadows, cast(u32, traits), stages)
    }

    mtd math()
    {
        .extInst(.F_radians, ShortUnary, .Radians)
        .extInst(.F_degrees, ShortUnary, .Degrees)
        .extInst(.F_sin, ShortUnary, .Sin)
        .extInst(.F_cos, ShortUnary, .Cos)
        .extInst(.F_tan, ShortUnary, .Tan)
        .extInst(.F_asin, ShortUnary, .Asin)
        .extInst(.F_acos, ShortUnary, .Acos)
        .extInst(.F_atan, "fh: TN(TN) TN(TN,TN)", .Atan, family: .Arctangent)
        .extInst(.F_sinh, ShortUnary, .Sinh)
        .extInst(.F_cosh, ShortUnary, .Cosh)
        .extInst(.F_tanh, ShortUnary, .Tanh)
        .extInst(.F_asinh, ShortUnary, .Asinh)
        .extInst(.F_acosh, ShortUnary, .Acosh)
        .extInst(.F_atanh, ShortUnary, .Atanh)
        .extInst(.F_pow, "fh: TN(TN,TN)", .Pow)
        .extInst(.F_exp, ShortUnary, .Exp)
        .extInst(.F_log, ShortUnary, .Log)
        .extInst(.F_exp2, ShortUnary, .Exp2)
        .extInst(.F_log2, ShortUnary, .Log2)
        .extInst(.F_sqrt, FloatUnary, .Sqrt)
        .extInst(.F_inversesqrt, FloatUnary, .InverseSqrt)

        .extInst(.F_abs, "dfhislc: TN(TN)", .FAbs, .SAbs)
        .extInst(.F_sign, "dfhislc: TN(TN)", .FSign, .SSign)
        .extInst(.F_floor, FloatUnary, .Floor)
        .extInst(.F_trunc, FloatUnary, .Trunc)
        .extInst(.F_round, FloatUnary, .Round)
        .extInst(.F_roundEven, FloatUnary, .RoundEven)
        .extInst(.F_ceil, FloatUnary, .Ceil)
        .extInst(.F_fract, FloatUnary, .Fract)
        .core(.F_mod, "dfh: TN(TN,TN) TN(TN,T1)", .FMod, family: .CoreSplat)
        .extInst(.F_modf, "dfh: TN(TN,>TN)", .Modf, family: .ModfFrexp)
        .extInst(.F_min, NumberMinMax, .FMin, .SMin, .UMin, .ExtInstSplat)
        .extInst(.F_max, NumberMinMax, .FMax, .SMax, .UMax, .ExtInstSplat)
        .extInst(.F_clamp, "dfhislcuSLC: TN(TN,TN,TN) TN(TN,T1,T1)", .FClamp, .SClamp, .UClamp, .ExtInstSplat)
        .extInst(.F_mix, "dfh: TN(TN,TN,TN) TN(TN,TN,T1) dfhislcuSLCb: TN(TN,TN,bN)", .FMix, family: .Mix)
        .extInst(.F_step, "dfh: TN(TN,TN) TN(T1,TN)", .Step, family: .ExtInstSplat)
        .extInst(.F_smoothstep, "dfh: TN(TN,TN,TN) TN(T1,T1,TN)", .SmoothStep, family: .ExtInstSplat)
        .extInst(.F_fma, FloatTernary, .Fma)
        .extInst(.F_frexp, "dfh: TN(TN,>iN) h: TN(TN,>sN)", .FrexpStruct, family: .ModfFrexp)
        .extInst(.F_ldexp, "dfh: TN(TN,iN) h: TN(TN,sN)", .Ldexp)

        .core(.F_isnan, "dfh: bN(TN)", .IsNan)
        .core(.F_isinf, "dfh: bN(TN)", .IsInf)
    }

    mtd bits()
    {
        .core(.F_floatBitsToInt, "f: iN(TN)", .Bitcast)
        .core(.F_floatBitsToUint, "f: uN(TN)", .Bitcast)
        .core(.F_intBitsToFloat, "i: fN(TN)", .Bitcast)
        .core(.F_uintBitsToFloat, "u: fN(TN)", .Bitcast)
        .core(.F_int64BitsToDouble, "l: dN(TN)", .Bitcast)
        .core(.F_uint64BitsToDouble, "L: dN(TN)", .Bitcast)
        .core(.F_doubleBitsToInt64, "d: lN(TN)", .Bitcast)
        .core(.F_doubleBitsToUint64, "d: LN(TN)", .Bitcast)
        .core(.F_float16BitsToInt16, "h: sN(TN)", .Bitcast)
        .core(.F_float16BitsToUint16, "h: SN(TN)", .Bitcast)
        .core(.F_int16BitsToFloat16, "s: hN(TN)", .Bitcast)
        .core(.F_uint16BitsToFloat16, "S: hN(TN)", .Bitcast)

        .extInst(.F_packUnorm2x16, "v: u1(f2)", .PackUnorm2x16)
        .extInst(.F_packSnorm2x16, "v: u1(f2)", .PackSnorm2x16)
        .extInst(.F_packUnorm4x8, "v: u1(f4)", .PackUnorm4x8)
        .extInst(.F_packSnorm4x8, "v: u1(f4)", .PackSnorm4x8)
        .extInst(.F_packHalf2x16, "v: u1(f2)", .PackHalf2x16)
        .extInst(.F_packDouble2x32, "v: d1(u2)", .PackDouble2x32)
        .extInst(.F_unpackUnorm2x16, "v: f2(u1)", .UnpackUnorm2x16)
        .extInst(.F_unpackSnorm2x16, "v: f2(u1)", .UnpackSnorm2x16)
        .extInst(.F_unpackUnorm4x8, "v: f4(u1)", .UnpackUnorm4x8)
        .extInst(.F_unpackSnorm4x8, "v: f4(u1)", .UnpackSnorm4x8)
        .extInst(.F_unpackHalf2x16, "v: f2(u1)", .UnpackHalf2x16)
        .extInst(.F_unpackDouble2x32, "v: u2(d1)", .UnpackDouble2x32)

        .core(.F_packInt2x32, "v: l1(i2)", .Bitcast)
        .core(.F_packUint2x32, "v: L1(u2)", .Bitcast)
        .core(.F_unpackInt2x32, "v: i2(l1)", .Bitcast)
        .core(.F_unpackUint2x32, "v: u2(L1)", .Bitcast)
        .core(.F_packFloat2x16, "v: u1(h2)", .Bitcast)
        .core(.F_unpackFloat2x16, "v: h2(u1)", .Bitcast)
        .core(.F_packInt2x16, "v: i1(s2)", .Bitcast)
        .core(.F_packUint2x16, "v: u1(S2)", .Bitcast)
        .core(.F_packInt4x16, "v: l1(s4)", .Bitcast)
        .core(.F_packUint4x16, "v: L1(S4)", .Bitcast)
        .core(.F_unpackInt2x16, "v: s2(i1)", .Bitcast)
        .core(.F_unpackUint2x16, "v: S2(u1)", .Bitcast)
        .core(.F_unpackInt4x16, "v: s4(l1)", .Bitcast)
        .core(.F_unpackUint4x16, "v: S4(L1)", .Bitcast)
        .core(.F_pack16, "v: s1(c2) S1(C2)", .Bitcast)
        .core(.F_pack32, "v: i1(s2) i1(c4) u1(S2) u1(C4)", .Bitcast)
        .core(.F_pack64, "v: l1(i2) l1(s4) L1(u2) L1(S4)", .Bitcast)
        .core(.F_unpack8, "v: c2(s1) C2(S1) c4(i1) C4(u1)", .Bitcast)
        .core(.F_unpack16, "v: s2(i1) S2(u1) s4(l1) S4(L1)", .Bitcast)
        .core(.F_unpack32, "v: i2(l1) u2(L1)", .Bitcast)

        .core(.F_uaddCarry, "u: TN(TN,TN,>TN)", .IAddCarry, family: .Carry)
        .core(.F_usubBorrow, "u: TN(TN,TN,>TN)", .ISubBorrow, family: .Carry)
        .core(.F_umulExtended, "u: v1(TN,TN,>TN,>TN)", .UMulExtended, family: .WideMultiply)
        .core(.F_imulExtended, "i: v1(TN,TN,>TN,>TN)", .SMulExtended, family: .WideMultiply)
        .core(.F_bitfieldExtract, "iscuSC: TN(TN,a1,a1)", .Nop, .BitFieldSExtract, .BitFieldUExtract)
        .core(.F_bitfieldInsert, "iscuSC: TN(TN,TN,a1,a1)", .Nop, .BitFieldInsert, .BitFieldInsert)
        .core(.F_bitfieldReverse, "iu: TN(TN)", .Nop, .BitReverse, .BitReverse)
        .core(.F_bitCount, SignedCount, .Nop, .BitCount, .BitCount)
        .extInst(.F_findLSB, SignedCount, .None, .FindILsb, .FindILsb)
        .extInst(.F_findMSB, SignedCount, .None, .FindSMsb, .FindUMsb)
    }

    mtd geometry()
    {
        .extInst(.F_length, FloatToScalar, .Length)
        .extInst(.F_distance, "dfh: T1(TN,TN)", .Distance)
        .core(.F_dot, "dfh: T1(TN,TN)", .Dot, family: .Dot)
        .extInst(.F_cross, "dfh: T3(T3,T3)", .Cross)
        .extInst(.F_normalize, FloatUnary, .Normalize)
        .extInst(.F_faceforward, FloatTernary, .FaceForward)
        .extInst(.F_reflect, FloatBinary, .Reflect)
        .extInst(.F_refract, "dfh: TN(TN,TN,T1)", .Refract)

        .core(.F_matrixCompMult, "", .FMul, family: .MatrixMultiply)
        .core(.F_outerProduct, "", .OuterProduct, family: .OuterProduct)
        .core(.F_transpose, "", .Transpose, family: .Matrix)
        .extInst(.F_determinant, "", .Determinant, family: .Matrix)
        .extInst(.F_inverse, "", .MatrixInverse, family: .Matrix)

        .core(.F_lessThan, NumberCompare, .FOrdLessThan, .SLessThan, .ULessThan)
        .core(.F_lessThanEqual, NumberCompare, .FOrdLessThanEqual, .SLessThanEqual, .ULessThanEqual)
        .core(.F_greaterThan, NumberCompare, .FOrdGreaterThan, .SGreaterThan, .UGreaterThan)
        .core(.F_greaterThanEqual, NumberCompare, .FOrdGreaterThanEqual, .SGreaterThanEqual, .UGreaterThanEqual)
        .core(.F_equal, "2bdfhislcuSLC: bN(TN,TN)", .FOrdEqual, .IEqual, .IEqual)
        .core(.F_notEqual, "2bdfhislcuSLC: bN(TN,TN)", .FUnordNotEqual, .INotEqual, .INotEqual)
        .core(.F_any, "2b: T1(TN)", .Any)
        .core(.F_all, "2b: T1(TN)", .All)
        .core(.F_not, "2b: TN(TN)", .LogicalNot)

        .core(.F_dFdx, FloatUnary, .DPdx, stages: FragmentStage)
        .core(.F_dFdy, FloatUnary, .DPdy, stages: FragmentStage)
        .core(.F_fwidth, FloatUnary, .Fwidth, stages: FragmentStage)
        .core(.F_dFdxFine, FloatUnary, .DPdxFine, stages: FragmentStage)
        .core(.F_dFdyFine, FloatUnary, .DPdyFine, stages: FragmentStage)
        .core(.F_fwidthFine, FloatUnary, .FwidthFine, stages: FragmentStage)
        .core(.F_dFdxCoarse, FloatUnary, .DPdxCoarse, stages: FragmentStage)
        .core(.F_dFdyCoarse, FloatUnary, .DPdyCoarse, stages: FragmentStage)
        .core(.F_fwidthCoarse, FloatUnary, .FwidthCoarse, stages: FragmentStage)

        for word, i in [Word.F_interpolateAtCentroid, .F_interpolateAtSample, .F_interpolateAtOffset]
        {
            const Signatures = [FloatUnary, "dfh: TN(TN,i1)", "dfh: TN(TN,T2)"]
            const Codes      = [GlslOp.InterpolateAtCentroid, .InterpolateAtSample, .InterpolateAtOffset]
            .extInst(word, Signatures[i], Codes[i], family: .Interpolate, stages: FragmentStage)
            .function(word).places = 1
        }
    }

    mtd textures()
    {
        .texture(.F_texture, Mipped | Rect, AnyShadow)
        .texture(.F_textureProj, D1 | D2 | D3 | Rect, D1 | D2 | Rect, .Projective)
        .texture(.F_textureLod, Mipped, Shadows | D2s | Cube | Cubes, .Lod)
        .texture(.F_textureOffset, Offsettable | Rect, Shadows | Rect | D2s, .Offset)
        .texture(.F_texelFetch, Offsettable | Rect | Texels | Ms | Mss, 0, .Fetch)
        .texture(.F_texelFetchOffset, Offsettable | Rect, 0, .Fetch | .Offset)
        .texture(.F_textureProjOffset, D1 | D2 | D3 | Rect, D1 | D2 | Rect, .Projective | .Offset)
        .texture(.F_textureLodOffset, Offsettable, Shadows | D2s, .Lod | .Offset)
        .texture(.F_textureProjLod, D1 | D2 | D3, D1 | D2, .Projective | .Lod)
        .texture(.F_textureProjLodOffset, D1 | D2 | D3, D1 | D2, .Projective | .Lod | .Offset)
        .texture(.F_textureGrad, Mipped | Rect, AnyShadow, .Gradient)
        .texture(.F_textureGradOffset, Offsettable | Rect, Shadows | Rect | D2s, .Gradient | .Offset)
        .texture(.F_textureProjGrad, D1 | D2 | D3 | Rect, D1 | D2 | Rect, .Projective | .Gradient)
        .texture(.F_textureProjGradOffset, D1 | D2 | D3 | Rect, D1 | D2 | Rect, .Projective | .Gradient | .Offset)
        .texture(.F_textureGather, D2 | Rect | Cube | D2s | Cubes, D2 | Rect | Cube | D2s | Cubes, .Gather)
        .texture(.F_textureGatherOffset, D2 | Rect | D2s, D2 | Rect | D2s, .Gather | .Offset)
        .texture(.F_textureGatherOffsets, D2 | Rect | D2s, D2 | Rect | D2s, .Gather | .Offsets)

        const Sized = Mipped | Rect | Texels | Ms | Mss
        .core(.F_textureSize, "", .ImageQuerySize, family: .TextureQuery)
        .core(.F_textureQueryLod, "", .ImageQueryLod, family: .TextureQuery, stages: FragmentStage)
        .core(.F_textureQueryLevels, "", .ImageQueryLevels, family: .TextureQuery)
        .core(.F_textureSamples, "", .ImageQuerySamples, family: .TextureQuery)
        .function(.F_textureSize).signedCode        = cast(u16, Sized)
        .function(.F_textureQueryLod).signedCode    = cast(u16, Mipped)
        .function(.F_textureQueryLevels).signedCode = cast(u16, Mipped)
        .function(.F_textureSamples).signedCode     = cast(u16, Ms | Mss)
    }

    mtd memory()
    {
        .core(.F_atomicAdd, IntegerAtomic, .Nop, .AtomicIAdd, .AtomicIAdd, .Atomic)
        .core(.F_atomicMin, IntegerAtomic, .Nop, .AtomicSMin, .AtomicUMin, .Atomic)
        .core(.F_atomicMax, IntegerAtomic, .Nop, .AtomicSMax, .AtomicUMax, .Atomic)
        .core(.F_atomicAnd, IntegerAtomic, .Nop, .AtomicAnd, .AtomicAnd, .Atomic)
        .core(.F_atomicOr, IntegerAtomic, .Nop, .AtomicOr, .AtomicOr, .Atomic)
        .core(.F_atomicXor, IntegerAtomic, .Nop, .AtomicXor, .AtomicXor, .Atomic)
        .core(.F_atomicExchange, IntegerAtomic, .Nop, .AtomicExchange, .AtomicExchange, .Atomic)
        .core(.F_atomicCompSwap, "iluL: T1(&T1,T1,T1) T1(&T1,T1,T1,i1,i1,i1,i1,i1)", .Nop, .AtomicCompareExchange, .AtomicCompareExchange, .Atomic)
        .core(.F_atomicLoad, "iluL: T1(&T1,i1,i1,i1)", .Nop, .AtomicLoad, .AtomicLoad, .Atomic)
        .core(.F_atomicStore, "iluL: v1(&T1,T1,i1,i1,i1)", .Nop, .AtomicStore, .AtomicStore, .Atomic)

        .core(.F_imageSize, "", .ImageQuerySize, family: .Image)
        .core(.F_imageSamples, "", .ImageQuerySamples, family: .Image)
        .core(.F_imageLoad, "", .ImageRead, family: .Image)
        .core(.F_imageStore, "", .ImageWrite, family: .Image)
        .core(.F_subpassLoad, "", .ImageRead, family: .SubpassLoad, stages: FragmentStage)

        .imageAtomic(.F_imageAtomicAdd, .AtomicIAdd, .AtomicIAdd)
        .imageAtomic(.F_imageAtomicMin, .AtomicSMin, .AtomicUMin)
        .imageAtomic(.F_imageAtomicMax, .AtomicSMax, .AtomicUMax)
        .imageAtomic(.F_imageAtomicAnd, .AtomicAnd, .AtomicAnd)
        .imageAtomic(.F_imageAtomicOr, .AtomicOr, .AtomicOr)
        .imageAtomic(.F_imageAtomicXor, .AtomicXor, .AtomicXor)
        .imageAtomic(.F_imageAtomicExchange, .AtomicExchange, .AtomicExchange)
        .imageAtomic(.F_imageAtomicCompSwap, .AtomicCompareExchange, .AtomicCompareExchange)
        .imageAtomic(.F_imageAtomicLoad, .AtomicLoad, .AtomicLoad)
        .imageAtomic(.F_imageAtomicStore, .AtomicStore, .AtomicStore)
    }

    mtd imageAtomic(word: Word, signed, unsigned: SpvOp)
    {
        .core(word, "", .Nop, signed, unsigned, .ImageAtomic)
        .function(word).places = 1
    }

    mtd control()
    {
        .add(.F_EmitVertex, .Geometry, NoArgument, cast(u32, SpvOp.EmitVertex), stages: GeometryStage)
        .add(.F_EndPrimitive, .Geometry, NoArgument, cast(u32, SpvOp.EndPrimitive), stages: GeometryStage)
        .add(.F_EmitStreamVertex, .Geometry, "v: v1(i1)", cast(u32, SpvOp.EmitStreamVertex), stages: GeometryStage)
        .add(.F_EndStreamPrimitive, .Geometry, "v: v1(i1)", cast(u32, SpvOp.EndStreamPrimitive), stages: GeometryStage)

        .add(.F_barrier, .Barrier, NoArgument, stages: BarrierStages)
        .add(.F_memoryBarrier, .Barrier, "v: v1() v1(i1,i1,i1)")
        .add(.F_memoryBarrierAtomicCounter, .Barrier, NoArgument)
        .add(.F_memoryBarrierBuffer, .Barrier, NoArgument)
        .add(.F_memoryBarrierShared, .Barrier, NoArgument, stages: ComputeStages)
        .add(.F_memoryBarrierImage, .Barrier, NoArgument)
        .add(.F_groupMemoryBarrier, .Barrier, NoArgument, stages: ComputeStages)
        .extension = extensionPlace(.MemoryScopeSemantics)
        .add(.F_controlBarrier, .Barrier, "v: v1(i1,i1,i1,i1)")

        .extension = extensionPlace(.DemoteToHelper)
        .core(.F_helperInvocationEXT, "v: b1()", .IsHelperInvocationEXT, stages: FragmentStage)
        .extension = extensionPlace(.MeshShader)
        .add(.F_SetMeshOutputsEXT, .MeshOutputs, "v: v1(u1,u1)", stages: MeshStage)
        .add(.F_EmitMeshTasksEXT, .MeshTasks, "v: v1(u1,u1,u1)", stages: TaskStage)
        .extension = 0

        .core(.F_anyInvocation, "v: b1(b1)", .SubgroupAnyKHR)
        .core(.F_allInvocations, "v: b1(b1)", .SubgroupAllKHR)
        .core(.F_allInvocationsEqual, "v: b1(b1)", .SubgroupAllEqualKHR)
    }

    mtd subgroup(word: Word, signature: string, code: SpvOp, signed: SpvOp = .Nop, unsigned: SpvOp = .Nop, stages = AllStages)
    {
        .core(word, signature, code, signed, unsigned, .Subgroup, stages)
    }

    // Declares the plain, inclusive, exclusive and clustered forms of an operation.
    mtd reduction(words: [4] Word, float, signed, unsigned: SpvOp)
    {
        let isBitwise = signed == .GroupNonUniformBitwiseAnd or
                        signed == .GroupNonUniformBitwiseOr or
                        signed == .GroupNonUniformBitwiseXor
        for word, i in words
        {
            let isClustered = i == 3
            .extension = extensionPlace(isClustered ? Extensions.SubgroupClustered : .SubgroupArithmetic)
            if isBitwise
            {
                .subgroup(word, isClustered ? BitIndexed : BitUnary, float, signed, unsigned)
            }
            else
            {
                .subgroup(word, isClustered ? NumberIndexed : NumberUnary, float, signed, unsigned)
            }
        }
    }

    mtd subgroups()
    {
        .extension = extensionPlace(.SubgroupBasic)
        .add(.F_subgroupBarrier, .Barrier, NoArgument)
        .add(.F_subgroupMemoryBarrier, .Barrier, NoArgument)
        .add(.F_subgroupMemoryBarrierBuffer, .Barrier, NoArgument)
        .add(.F_subgroupMemoryBarrierShared, .Barrier, NoArgument, stages: ComputeStages)
        .add(.F_subgroupMemoryBarrierImage, .Barrier, NoArgument)
        .subgroup(.F_subgroupElect, "v: b1()", .GroupNonUniformElect)

        .extension = extensionPlace(.SubgroupVote)
        .subgroup(.F_subgroupAll, "v: b1(b1)", .GroupNonUniformAll)
        .subgroup(.F_subgroupAny, "v: b1(b1)", .GroupNonUniformAny)
        .subgroup(.F_subgroupAllEqual, "bdfhislcuSLC: b1(TN)", .GroupNonUniformAllEqual)

        .extension = extensionPlace(.SubgroupBallot)
        .subgroup(.F_subgroupBroadcast, AnyIndexed, .GroupNonUniformBroadcast)
        .subgroup(.F_subgroupBroadcastFirst, AnyUnary, .GroupNonUniformBroadcastFirst)
        .subgroup(.F_subgroupBallot, "v: u4(b1)", .GroupNonUniformBallot)
        .subgroup(.F_subgroupInverseBallot, "v: b1(u4)", .GroupNonUniformInverseBallot)
        .subgroup(.F_subgroupBallotBitExtract, "v: b1(u4,u1)", .GroupNonUniformBallotBitExtract)
        .subgroup(.F_subgroupBallotBitCount, BallotCount, .GroupNonUniformBallotBitCount)
        .subgroup(.F_subgroupBallotInclusiveBitCount, BallotCount, .GroupNonUniformBallotBitCount)
        .subgroup(.F_subgroupBallotExclusiveBitCount, BallotCount, .GroupNonUniformBallotBitCount)
        .subgroup(.F_subgroupBallotFindLSB, BallotCount, .GroupNonUniformBallotFindLSB)
        .subgroup(.F_subgroupBallotFindMSB, BallotCount, .GroupNonUniformBallotFindMSB)

        .extension = extensionPlace(.SubgroupShuffle)
        .subgroup(.F_subgroupShuffle, AnyIndexed, .GroupNonUniformShuffle)
        .subgroup(.F_subgroupShuffleXor, AnyIndexed, .GroupNonUniformShuffleXor)
        .extension = extensionPlace(.SubgroupShuffleRelative)
        .subgroup(.F_subgroupShuffleUp, AnyIndexed, .GroupNonUniformShuffleUp)
        .subgroup(.F_subgroupShuffleDown, AnyIndexed, .GroupNonUniformShuffleDown)

        .extension = extensionPlace(.SubgroupQuad)
        .subgroup(.F_subgroupQuadBroadcast, AnyIndexed, .GroupNonUniformQuadBroadcast)
        .subgroup(.F_subgroupQuadSwapHorizontal, AnyUnary, .GroupNonUniformQuadSwap)
        .subgroup(.F_subgroupQuadSwapVertical, AnyUnary, .GroupNonUniformQuadSwap)
        .subgroup(.F_subgroupQuadSwapDiagonal, AnyUnary, .GroupNonUniformQuadSwap)

        .reduction([Word.F_subgroupAdd, .F_subgroupInclusiveAdd, .F_subgroupExclusiveAdd, .F_subgroupClusteredAdd], .GroupNonUniformFAdd, .GroupNonUniformIAdd, .GroupNonUniformIAdd)
        .reduction([Word.F_subgroupMul, .F_subgroupInclusiveMul, .F_subgroupExclusiveMul, .F_subgroupClusteredMul], .GroupNonUniformFMul, .GroupNonUniformIMul, .GroupNonUniformIMul)
        .reduction([Word.F_subgroupMin, .F_subgroupInclusiveMin, .F_subgroupExclusiveMin, .F_subgroupClusteredMin], .GroupNonUniformFMin, .GroupNonUniformSMin, .GroupNonUniformUMin)
        .reduction([Word.F_subgroupMax, .F_subgroupInclusiveMax, .F_subgroupExclusiveMax, .F_subgroupClusteredMax], .GroupNonUniformFMax, .GroupNonUniformSMax, .GroupNonUniformUMax)
        .reduction([Word.F_subgroupAnd, .F_subgroupInclusiveAnd, .F_subgroupExclusiveAnd, .F_subgroupClusteredAnd], .GroupNonUniformLogicalAnd, .GroupNonUniformBitwiseAnd, .GroupNonUniformBitwiseAnd)
        .reduction([Word.F_subgroupOr, .F_subgroupInclusiveOr, .F_subgroupExclusiveOr, .F_subgroupClusteredOr], .GroupNonUniformLogicalOr, .GroupNonUniformBitwiseOr, .GroupNonUniformBitwiseOr)
        .reduction([Word.F_subgroupXor, .F_subgroupInclusiveXor, .F_subgroupExclusiveXor, .F_subgroupClusteredXor], .GroupNonUniformLogicalXor, .GroupNonUniformBitwiseXor, .GroupNonUniformBitwiseXor)
        .extension = 0
    }

    // Declares a function of a ray query. The query is not part of the signature.
    mtd rayQuery(word: Word, signature: string, code: SpvOp, ofIntersection = false)
    {
        .add(word, .RayQuery, signature, cast(u32, code), ofIntersection ? 1 : 0)
        .function(word).places = 1
    }

    mtd rayQueries()
    {
        .extension = extensionPlace(.RayQuery)
        .rayQuery(.F_rayQueryInitializeEXT, "v: v1(u1,u1,f3,f1,f3,f1)", .RayQueryInitializeKHR)
        .rayQuery(.F_rayQueryTerminateEXT, NoArgument, .RayQueryTerminateKHR)
        .rayQuery(.F_rayQueryGenerateIntersectionEXT, "v: v1(f1)", .RayQueryGenerateIntersectionKHR)
        .rayQuery(.F_rayQueryConfirmIntersectionEXT, NoArgument, .RayQueryConfirmIntersectionKHR)
        .rayQuery(.F_rayQueryProceedEXT, "v: b1()", .RayQueryProceedKHR)
        .rayQuery(.F_rayQueryGetRayTMinEXT, "v: f1()", .RayQueryGetRayTMinKHR)
        .rayQuery(.F_rayQueryGetRayFlagsEXT, "v: u1()", .RayQueryGetRayFlagsKHR)
        .rayQuery(.F_rayQueryGetWorldRayOriginEXT, "v: f3()", .RayQueryGetWorldRayOriginKHR)
        .rayQuery(.F_rayQueryGetWorldRayDirectionEXT, "v: f3()", .RayQueryGetWorldRayDirectionKHR)
        .rayQuery(.F_rayQueryGetIntersectionCandidateAABBOpaqueEXT, "v: b1()", .RayQueryGetIntersectionCandidateAABBOpaqueKHR)

        const OfUInt   = "v: u1(b1)"
        const OfInt    = "v: i1(b1)"
        const OfFloat  = "v: f1(b1)"
        const OfVector = "v: f3(b1)"
        .rayQuery(.F_rayQueryGetIntersectionTypeEXT, OfUInt, .RayQueryGetIntersectionTypeKHR, true)
        .rayQuery(.F_rayQueryGetIntersectionTEXT, OfFloat, .RayQueryGetIntersectionTKHR, true)
        .rayQuery(.F_rayQueryGetIntersectionInstanceCustomIndexEXT, OfInt, .RayQueryGetIntersectionInstanceCustomIndexKHR, true)
        .rayQuery(.F_rayQueryGetIntersectionInstanceIdEXT, OfInt, .RayQueryGetIntersectionInstanceIdKHR, true)
        .rayQuery(.F_rayQueryGetIntersectionInstanceShaderBindingTableRecordOffsetEXT, OfUInt, .RayQueryGetIntersectionInstanceShaderBindingTableRecordOffsetKHR, true)
        .rayQuery(.F_rayQueryGetIntersectionGeometryIndexEXT, OfInt, .RayQueryGetIntersectionGeometryIndexKHR, true)
        .rayQuery(.F_rayQueryGetIntersectionPrimitiveIndexEXT, OfInt, .RayQueryGetIntersectionPrimitiveIndexKHR, true)
        .rayQuery(.F_rayQueryGetIntersectionBarycentricsEXT, "v: f2(b1)", .RayQueryGetIntersectionBarycentricsKHR, true)
        .rayQuery(.F_rayQueryGetIntersectionFrontFaceEXT, "v: b1(b1)", .RayQueryGetIntersectionFrontFaceKHR, true)
        .rayQuery(.F_rayQueryGetIntersectionObjectRayDirectionEXT, OfVector, .RayQueryGetIntersectionObjectRayDirectionKHR, true)
        .rayQuery(.F_rayQueryGetIntersectionObjectRayOriginEXT, OfVector, .RayQueryGetIntersectionObjectRayOriginKHR, true)

        // The result is a matrix, which a signature cannot spell.
        .rayQuery(.F_rayQueryGetIntersectionObjectToWorldEXT, "v: v1(b1)", .RayQueryGetIntersectionObjectToWorldKHR, true)
        .rayQuery(.F_rayQueryGetIntersectionWorldToObjectEXT, "v: v1(b1)", .RayQueryGetIntersectionWorldToObjectKHR, true)
        .extension = 0
    }
}

private func buildBuiltins()->BuiltinTable
{
    var builder: BuiltinBuilder = {}
    builder.math()
    builder.bits()
    builder.geometry()
    builder.textures()
    builder.memory()
    builder.control()
    builder.subgroups()
    builder.rayQueries()

    // Every word of the section has its row.
    for function in builder.table.functions
    {
        Swag.require(function.family != .None)
    }

    return builder.table
}
