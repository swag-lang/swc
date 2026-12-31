#global #[Swag.StrictSafety]
#global internal
#global namespace X64

// Tells how to write a vector operation.
struct VectorCode
{
    prefix: VexPrefix
    map:    VexMap
    opcode: u16
}

// A 64-bit lane receives the product of the low 32 bits of each operand.
func wideProductCode(isSigned: bool)->VectorCode => isSigned ? VectorCode{.P66, .Op0F38, 0x28} : VectorCode{.P66, .Op0F, 0xF4}

func isWideProduct(code: VectorCode)->bool
{
    return (code.map == .Op0F38 and code.opcode == wideProductCode(true).opcode) or
           (code.map == .Op0F and code.opcode == wideProductCode(false).opcode)
}

// Tells how to round every lane to a whole number. A byte with the mode comes last.
func roundCodeOf(type: IrType)->VectorCode => VectorCode{.P66, .Op0F3A, type == .F64 ? 0x09 : 0x08}

// Returns the mode of the machine that rounds as `op`. That of `RoundF` drops the fraction, after an addition.
func roundModeOf(op: IrOp)->u8 => op == .FloorF ? 9 : op == .CeilF ? 10 : 11

// Returns the bits of the greatest number below one half.
func belowHalfOf(type: IrType)->u64 => type == .F64 ? 0x3FDF_FFFF_FFFF_FFFF_u64 : 0x3EFF_FFFF

func signBitOf(type: IrType)->u64 => type == .F64 ? 0x8000_0000_0000_0000_u64 : 0x8000_0000

// Names the shapes of vector operations.
enum VectorShape: u8
{
    Constant        // The bits `imm` in every eight bytes, through the loop
    ByteTable       // Two copies of a byte table: `imm`, then those bytes increased by `offset`
    Broadcast       // The scalar `scalar` in every lane, through the loop
    Index           // Iteration number with optional scale `imm` and base `a`. Constant `b` advances it
    Accumulator     // Partial results that `Accumulate` and `Keep` change; starts with `scalar`
    Load            // Reads `from` lanes at address `address`, extended to `type`
    Spread          // Reads one lane at address `address`, which stays the same, into every lane
    Twice           // Does as `Load` for half as many elements, each of which fills two lanes, extended without a sign
    Fetch           // Reads at address `address` the bytes that several `Pick` share, up to `offset` bytes further
    Pick            // Reads one of `imm` elements of type `from`, extended to `type` without a sign, or takes it from `Fetch` `a`, `offset` bytes further
    Store           // Writes `a` at address `address`, the low `from` of each lane; `b` is the mask of these bits; with `imm`, only the three low bytes
    Unary           // `code` on `a`
    Binary          // `code` on `a` and `b`
    Compare         // `code` on `a` and `b` with predicate `imm`
    Shift           // `code` on `a` by `imm`, with opcode extension `b`
    MulHigh         // High half of the 64-bit products of `a` and `b`, which is the same in every lane
    MulAdd          // `code` on the product of `a` and `b`, and on `c`
    Blend           // The lanes of `a` where mask `c` is set, those of `b` elsewhere
    Widen           // The lanes of `a`, extended to twice their size, with high halves from `b` when present
    Narrow          // The low half of the lanes of `a`, or the high half of lanes of 64 bits when `offset` is not zero
    ToDouble        // The singles or signed dwords of `a` as doubles
    FromDouble      // The doubles of `a` as singles or signed dwords
    Accumulate      // `code` on accumulator `a` and `b`
    Keep            // Accumulator `a` takes the lanes of `b` where mask `c` is set
}

impl VectorShape
{
    // Returns whether input and output registers have different indices.
    #[Swag.Inline]
    mtd const changesWidth()->bool => me == .Widen or me == .ToDouble or me == .Narrow or me == .FromDouble

    // Returns whether one register serves all the copies.
    #[Swag.Inline]
    mtd const isShared()->bool => me == .Constant or me == .ByteTable or me == .Broadcast
}

// Copies of each operation in one step of a vector loop, at most.
const MaxCopies = 4_u32

const VectorBytes = 32_u32

// Registers that one operation fills, at most.
const MaxVectors = 8_u32

const NoLevel = 0xFF_u8

// Opcodes that add up neighbor lanes: the distances between bytes, and the products of words.
const PairSumBytes = 0xF6_u16
const PairSumWords = 0xF5_u16

// Holds one operation on vectors of 32 bytes. The operands are indices of operations.
struct VectorOp
{
    shape:     VectorShape
    type:      IrType     // Type of a lane
    from:      IrType     // Type of a lane in memory
    isSigned:  bool       // `Load`: the extension keeps the sign; `MulHigh`: the lanes are signed; `Keep`: it changes the lanes whose mask is not set
    isRead:    bool       // Another operation has it as an operand
    isSplit:   bool       // `Accumulator`: the start counts once, not in every lane; without `scalar`, it is zero; `Load`: from two halves
    isMax:     bool       // `Accumulator` of a search: the greatest element wins
    isLast:    bool       // `Accumulator` of a search: the last of equal elements wins
    isMask:    bool       // Each lane is all ones or all zeros
    isByteSum: bool       // A pair sum of two sums of byte counts, each with a multiplier of one
    isDirect:  bool       // A single step broadcasts this scalar straight into the result register
    isPooled:  bool       // `Constant` and `Broadcast`: the operations read it from memory
    isFolded:  bool       // `Load`: its only reader takes it from memory

    // `Widen` and `Narrow`: a wide value keeps the halves of each register apart. `Widen` then takes the
    // high half of its lanes from `b`.
    isInterleaved: bool

    offset:  u8     // In bytes
    level:   u8     // Each copy takes `1 << level` registers
    code:    VectorCode
    a:       u32 = NoValue
    b:       u32 = NoValue
    c:       u32 = NoValue
    address: u32 = NoValue
    scalar:  u32 = NoValue
    imm:     u64     // For a pooled `Broadcast`, its place in the frame
    max:     u64     // The greatest value of a lane, read without a sign
    fields:  u32     // Bit set of the fields it computes
    last:    u32     // Last operation that reads it
    regs:    [MaxVectors] Reg
    temp:    Reg     // Scratch for wide products, conversions and paired masked stores
}

impl VectorOp
{
    // Returns the number of registers that hold its result.
    #[Swag.Inline]
    mtd const registers(copies: u32)->u32 => .shape.isShared() ? (.isPooled ? 0_u32 : 1) : copies << .level

    // Returns the register that holds part `k` of its result.
    #[Swag.Inline]
    mtd const register(k: u32)->Reg => .regs[.shape.isShared() ? 0_u32 : k]
}

// Returns the operations that `op` reads.
func operandsOf(op: *const VectorOp)->[3] u32
{
    return [op.a, op.shape == .Shift ? NoValue : op.b, op.c]
}

// Returns the integer type whose size has logarithm `size`.
func integerOf(size: u8)->IrType
{
    switch size
    {
    case 0:  return .I8
    case 1:  return .I16
    case 2:  return .I32
    default: return .I64
    }
}

// Holds one vector loop.
struct VectorLoop
{
    first:    u32     // Its operations in [[Body.vectorOps]]
    end:      u32
    copies:   u32         // Vectors that each operation works on
    clobbers: u32         // Registers it uses
    spares:   [4] Reg     // Registers that are free after the loop, when a search needs them
    homes:    u32         // `Broadcast` operations that live in the frame, 32 bytes each
}

// Returns the code of `op` on two vectors of `type`, with opcode zero when there is none.
func vectorCodeOf(op: IrOp, type: IrType)->VectorCode
{
    let size   = cast(u16, sizeLog2(type))
    let isWide = type == .F64
    switch op
    {
    case .Add:
        return VectorCode{.P66, .Op0F, size == 3 ? 0xD4 : 0xFC + size}

    case .Sub:
        return VectorCode{.P66, .Op0F, 0xF8 + size}

    case .And:
        return VectorCode{.P66, .Op0F, 0xDB}

    case .Or:
        return VectorCode{.P66, .Op0F, 0xEB}

    case .Xor:
        return VectorCode{.P66, .Op0F, 0xEF}

    case .AddF:
        return VectorCode{isWide ? .P66 : .None, .Op0F, 0x58}

    case .MulF:
        return VectorCode{isWide ? .P66 : .None, .Op0F, 0x59}

    case .SubF:
        return VectorCode{isWide ? .P66 : .None, .Op0F, 0x5C}

    case .DivF:
        return VectorCode{isWide ? .P66 : .None, .Op0F, 0x5E}

    case .Eq:
        return size == 3 ? VectorCode{.P66, .Op0F38, 0x29} : VectorCode{.P66, .Op0F, 0x74 + size}

    case .LtS:
        return size == 3 ? VectorCode{.P66, .Op0F38, 0x37} : VectorCode{.P66, .Op0F, 0x64 + size}

    case .Mul:
        switch type
        {
        case .I16: return VectorCode{.P66, .Op0F, 0xD5}
        case .I32: return VectorCode{.P66, .Op0F38, 0x40}
        default:   return VectorCode{}
        }

    default:
        return VectorCode{}
    }
}

// Returns the code of the minimum or the maximum of two vectors of `type`, with opcode zero when
// there is none.
func extremumCodeOf(type: IrType, isSigned, isMax: bool)->VectorCode
{
    switch type
    {
    case .F32:
        return VectorCode{.None, .Op0F, isMax ? 0x5F : 0x5D}

    case .F64:
        return VectorCode{.P66, .Op0F, isMax ? 0x5F : 0x5D}

    case .I8:
        if isSigned
        {
            return VectorCode{.P66, .Op0F38, isMax ? 0x3C : 0x38}
        }

        return VectorCode{.P66, .Op0F, isMax ? 0xDE : 0xDA}

    case .I16:
        if isSigned
        {
            return VectorCode{.P66, .Op0F, isMax ? 0xEE : 0xEA}
        }

        return VectorCode{.P66, .Op0F38, isMax ? 0x3E : 0x3A}

    case .I32:
        return VectorCode{.P66, .Op0F38, (isMax ? 0x3D_u16 : 0x39) + (isSigned ? 0_u16 : 2)}

    default:
        return VectorCode{}
    }
}

// Returns whether operation `code` on integers of `type` gives the same result when its operands trade places.
func isCommutative(code: VectorCode, type: IrType)->bool
{
    func isSame(a, b: VectorCode)->bool => a.opcode == b.opcode and a.map == b.map

    if isFloat(type) or not code.opcode
    {
        return false
    }

    for op in [IrOp.Add, .And, .Or, .Xor, .Eq, .Mul]
    {
        if isSame(code, vectorCodeOf(op, type))
        {
            return true
        }
    }

    for isMax in [false, true]
    {
        if isSame(code, extremumCodeOf(type, false, isMax)) or isSame(code, extremumCodeOf(type, true, isMax))
        {
            return true
        }
    }

    return (code.opcode == PairSumWords and code.map == .Op0F) or (type == .I64 and isWideProduct(code))
}

// Opcode of a fused operation on vectors, `dst = a * dst + b`. The scalar one is next.
const MulAddCode = 0xA8_u16

func greatestSigned(type: IrType)->u64 => zeroExtend(type, Swag.U64.Max) >> 1

// Returns `bits`, a lane of type `type`, repeated over eight bytes.
func repeatLane(type: IrType, bits: u64)->u64
{
    switch sizeLog2(type)
    {
    case 0:  return (bits & 0xFF) * 0x0101_0101_0101_0101
    case 1:  return (bits & 0xFFFF) * 0x0001_0001_0001_0001
    case 2:  return (bits & 0xFFFF_FFFF) * 0x0000_0001_0000_0001
    default: return bits
    }
}
