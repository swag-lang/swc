#global public

// Names the operations of [[Compiler.IrOp.Vector]].
//
// `t`, `a` and `b` are the vectors in memory at the operands of the instruction. They have 16 or 32
// bytes, and can start at any address. A lane is one element. An operation that moves lanes works on
// each half of 16 bytes on its own, unless it says otherwise.
enum IrVector: u8
{
    Add                // t = a + b, wrapping; integers or floats
    Sub                // t = a - b, wrapping; integers or floats
    Mul                // t = a * b, wrapping; 16 or 32 bits, or floats
    Div                // t = a / b, floats
    MulWideU           // Each 64-bit lane is the product of the 32-bit lanes in the low half of its place, unsigned
    MulWideS           // The same, signed
    MulHighU           // t = high half of a * b, 16 bits, unsigned
    MulHighS           // The same, signed
    MulHighRound       // t = (a * b + 0x4000) >> 15, 16 bits, signed
    MulAddPairs        // Each 32-bit lane is the sum of two products of signed 16-bit lanes
    MulAddPairsSat     // Each 16-bit lane is the clamped sum of two products of an unsigned byte of a and a signed one of b
    SumAbsDiff         // Each 64-bit lane is the sum of eight absolute differences of unsigned bytes
    AddSatU            // t = a + b, clamped; 8 or 16 bits, unsigned
    AddSatS            // The same, signed
    SubSatU            // t = a - b, clamped; 8 or 16 bits, unsigned
    SubSatS            // The same, signed
    AverageU           // t = (a + b + 1) / 2; 8 or 16 bits, unsigned
    MinU               // t = a < b ? a : b; up to 32 bits, unsigned
    MinS               // The same, signed or floats
    MaxU               // t = a > b ? a : b; up to 32 bits, unsigned
    MaxS               // The same, signed or floats
    And                // t = a & b
    Or                 // t = a | b
    Xor                // t = a ^ b
    AndNot             // t = ~a & b
    Eq                 // Every bit of a lane is a == b; integers or floats
    Gt                 // Every bit of a lane is a > b; signed integers, or floats
    Ge                 // Every bit of a lane is a >= b; floats
    Ne                 // Every bit of a lane is a != b; floats, and true with a NaN
    Shl                // t = a << the 64-bit number at b, or 0 when it is too large; 16 bits or more
    ShrU               // t = a >> the 64-bit number at b, filling with zeros, or 0 when it is too large
    ShrS               // t = a >> the 64-bit number at b, keeping the sign, or the sign alone; 16 or 32 bits
    PackU              // The lanes of a then those of b, signed, clamped to unsigned lanes of half their width
    PackS              // The same, clamped to signed lanes
    UnpackLow          // The lanes of the low half of a and of b in turn
    UnpackHigh         // The lanes of the high half of a and of b in turn
    Permute            // Each byte is the one of a that the low bits of the byte of b tell, or 0 when its high bit is set
    ByteAlign          // The 16 bytes from byte `selector` of a followed by b, which is at most 16
    PermuteWide        // Each 32-bit lane of the 32 bytes is the one of a that the lane of b tells
    PermuteLanes       // Each 32-bit lane is the one of the same half of a that the lane of b tells
    PickHalves         // Each half of the 32 bytes is one of the four of a and of b, that two bits of `selector` tell: 0 and 1, 4 and 5
    Blend              // Each 32-bit lane is the one of b where a bit of `selector` is set, and the one of a elsewhere
    ShiftEachU         // t = a >> b, filling with zeros, or zero when b is too large; 32 or 64 bits
    ApplySign          // t = a, -a or 0 when b is positive, negative or zero, wrapping; up to 32 bits
    Splat              // Every lane is the one at a
    Sqrt               // t = square root of a
    Floor              // t = a rounded toward minus infinity
    Ceil               // t = a rounded toward plus infinity
    Trunc              // t = a rounded toward zero
    Abs                // t = absolute value of a, wrapping; up to 32 bits
    TruncToInt         // Signed 32-bit integers from 32-bit floats, toward zero; the least one when they do not fit
    IntToFloat         // 32-bit floats from signed 32-bit integers
    WidenS             // The first lanes of a, whose width is the one of t divided by 2 or by 4, which `selector` tells, keeping the sign
    WidenU             // The same, filling with zeros
    RotateRight        // t = a with each lane turned right by `selector` bits, which are fewer than it has; 32 or 64 bits
    SignMask           // The 32-bit integer at t has the sign of each lane of a; 8, 32 or 64 bits
    Select             // Each byte of t is the one of a when its high bit was set, and the one of b otherwise; for floats, each lane
    MulAdd             // t = t * a + b, floats, rounded once; `b - t * a` with [[Compiler.NegatedProduct]], `t * a - b` with [[Compiler.NegatedAddend]]
    MulAdd52Low        // t = t + the low 52 bits of the product of the low 52 bits of a and of b, on 64 bits
    MulAdd52High       // The same with the high 52 bits of the product
    MulCarryless       // The product without carry of the 64 bits of a and of b that bits 0 and 4 of `selector` tell
    AesEncrypt         // One round on state a with key b
    AesEncryptLast     // The last one
    AesDecrypt         // One round on state a with key b
    AesDecryptLast     // The last one
    AesInverseMix      // Key a for the rounds that decrypt
    Sha1Schedule1      // The `sha1msg1` instruction of x64 on a and b, and so on
    Sha1Schedule2
    Sha1NextE
    Sha1Rounds     // With the function that `selector` tells
    Sha256Schedule1
    Sha256Schedule2
    Sha256Rounds      // t = two rounds on state t and a, with words b
    CpuId             // The four 32-bit registers of `cpuid`, for the leaf and the subleaf in the first two lanes of t
    ReadXcr0          // The 32-bit integer at t is the state that the system saves
    Extract           // Only on values: lane `selector` of a
    Insert            // Only on values: a with b as lane `selector`
    Constant          // Only on values: the vector at address a, in data that never changes
    ShiftEachLeft     // Shifts each 32-bit or 64-bit lane of a left by its count in b. A count at least the lane width gives zero.
}

// The selector of an `Add`, a `Sub` or a `Mul` of floats that [[Compiler.contractFloats]] leaves alone.
//
// It does for the lanes of a vector what [[Compiler.RoundedFloat]] does for a float.
const RoundedLanes = 1_u8

// The selector of a `MulAdd` that computes `b - t * a`.
const NegatedProduct = 1_u8

// The selector of a `MulAdd` that computes `t * a - b`.
const NegatedAddend = 2_u8

// Returns what [[Compiler.IrInst.detail]] holds for an operation of [[Compiler.IrOp.Vector]].
//
// `isWide` asks for 32 bytes.
func vectorDetail(op: IrVector, isWide: bool, selector: u8 = 0)->u32
{
    return cast(u32, cast(u8, op)) | cast(u32, selector) << 8 | (isWide ? 0x1_0000_u32 : 0)
}

// Returns what [[Compiler.IrInst.detail]] holds for an operation of [[Compiler.IrOp.Packed]] on lanes of type
// `lane`, or on halves of 32 bytes for `Extract` and `Insert`.
//
// The operands are the vectors themselves, and `imm` is the one that the operation also changes. Some
// differ: `Splat` takes the lane, a shift the 64-bit number, `Insert` the lane it writes and `Constant`
// an address. An operand that the operation does not read is the same as `a`.
func packedDetail(op: IrVector, lane: IrType, isWide: bool, selector: u8 = 0)->u32
{
    return vectorDetail(op, isWide, selector) | cast(u32, cast(u8, lane)) << 20
}

// Returns the `detail` of a `Packed` that does in each lane one of the operations on floats that have a vector form.
func floatDetail(op: IrOp, lane: IrType)->u32
{
    switch op
    {
    case .AddF:  return packedDetail(.Add, lane, false)
    case .SubF:  return packedDetail(.Sub, lane, false)
    case .MulF:  return packedDetail(.Mul, lane, false)
    case .DivF:  return packedDetail(.Div, lane, false)
    case .SqrtF: return packedDetail(.Sqrt, lane, false)
    default:     return packedDetail(.MulAdd, lane, false)
    }
}

// Returns the type of the lanes that `detail` tells for a `Packed`.
#[Swag.Inline]
func packedLane(detail: u32)->IrType
    where never writes
{
    let code = cast(u8, detail >> 20 & 0xF)
    return deref cast(*const IrType, ref code)
}

// Returns the type of the vectors that `detail` tells.
#[Swag.Inline]
func packedType(detail: u32)->IrType => isWideVector(detail) ? .V256 : .V128

// Returns the type of what the `Packed` operation of `detail` gives.
func packedResult(detail: u32)->IrType
{
    let op = vectorOpOf(detail)
    return op == .SignMask ? .I32 : op == .Extract ? packedLane(detail) : packedType(detail)
}

// Returns the instruction that computes a new value as `detail` says. The second operand is `a` again when there is one only.
internal func packedInst(detail, a, b, position: u32)->IrInst
{
    return {op: .Packed, type: packedResult(detail), dst: NoValue, a: a, b: b, imm: a, detail: detail, position: position}
}

// Returns the type of the first operand of the `Packed` operation of `detail`.
func packedFirst(detail: u32)->IrType
{
    let op = vectorOpOf(detail)
    return op == .Splat ? packedLane(detail) : op == .Constant ? .I64 : packedType(detail)
}

// Returns the type of the second operand of the `Packed` operation of `detail`, when it reads one.
func packedSecond(detail: u32)->IrType
{
    let op = vectorOpOf(detail)
    return op >= .Shl and op <= .ShrS ? .I64 : op == .Insert ? packedLane(detail) : packedType(detail)
}

#[Swag.Inline]
{
    func selectorOf(detail: u32)->u8     => cast(u8, detail >> 8 & 0xFF)
    func isWideVector(detail: u32)->bool => (detail & 0x1_0000) != 0
}

// Returns the operation that `detail` tells, which must be one.
#[Swag.Inline]
func vectorOpOf(detail: u32)->IrVector
{
    let code = cast(u8, detail & 0xFF)
    return deref cast(*const IrVector, ref code)
}

// Tells whether an operation works on lanes of type `type`.
func acceptsLanes(op: IrVector, type: IrType)->bool
{
    let isFloat = type == .F32 or type == .F64
    let isInt   = type >= .I8 and type <= .I64
    switch op
    {
    case .Add, .Sub, .Eq, .Gt, .Splat, .Select:                        return isInt or isFloat
    case .Mul:                                                         return type == .I16 or type == .I32 or isFloat
    case .Div, .Ge, .Ne, .Sqrt, .Floor, .Ceil, .Trunc, .MulAdd:        return isFloat
    case .MulHighU, .MulHighS, .MulHighRound:                          return type == .I16
    case .AddSatU, .AddSatS, .SubSatU, .SubSatS, .AverageU:            return type == .I8 or type == .I16
    case .ShiftEachU, .ShiftEachLeft:                                  return type == .I32 or type == .I64
    case .MinU, .MaxU, .Abs, .ApplySign:                               return isInt and type != .I64
    case .MinS, .MaxS:                                                 return isInt and type != .I64 or isFloat
    case .Shl, .ShrU:                                                  return isInt and type != .I8
    case .ShrS, .PackU, .PackS:                                        return type == .I16 or type == .I32
    case .SignMask:                                                    return type == .I8 or type == .I32 or type == .I64
    case .WidenS, .WidenU:                                             return type == .I16 or type == .I32
    case .TruncToInt, .IntToFloat, .PermuteLanes, .PickHalves, .Blend: return type == .I32
    case .RotateRight:                                                 return type == .I32 or type == .I64
    case .MulAdd52Low, .MulAdd52High:                                  return type == .I64
    case .Extract, .Insert, .Constant:                                 return false
    default:                                                           return isInt
    }
}

// Tells whether an operation also reads `t`.
func readsTarget(op: IrVector)->bool
{
    return op == .Select or op >= .MulAdd and op <= .MulAdd52High or op == .Sha256Rounds or op == .CpuId
}

// Tells whether `inst` is an operation that some processors do not have.
//
// The program tests the processor before: the operation can never run earlier than where it is.
func isOptional(inst: *const IrInst)->bool
{
    if inst.op != .Packed
    {
        return false
    }

    let op = vectorOpOf(inst.detail)
    return op == .RotateRight or op >= .MulAdd52Low and op <= .Sha256Rounds
}

// Tells whether the operand `b` of an operation is not read.
func isUnary(op: IrVector)->bool => op >= .Splat and op <= .SignMask or op == .AesInverseMix or op >= .CpuId and op <= .Extract or op == .Constant
