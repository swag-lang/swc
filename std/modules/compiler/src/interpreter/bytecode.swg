#global #[Swag.StrictSafety]
#global internal

// Names the operations of the decoded form the interpreter runs.
//
// A register always holds its value zero-extended to 64 bits, which lets one 64-bit operation serve
// every width whenever its result stays in the width of its operands. The suffix gives the width
// when there is one, and `I` marks `b` as a signed 32-bit constant instead of a register.
enum ByteOp: u8
{
    Const     // d = a | b << 32
    Move      // d = a

    // Arithmetic: d = a op b
    Add64
    Add64I
    Add32
    Add32I
    Sub64
    Sub32
    Mul64
    MulHigh
    Mul64I
    Mul32
    Mul32I
    And
    AndI
    Or
    OrI
    Xor
    XorI
    Neg64
    Neg32
    CountOnes
    LeadingZeros64
    LeadingZeros32
    TrailingZeros64
    TrailingZeros32
    SwapBytes64
    SwapBytes32
    Shl64
    Shl64I
    Shl32
    Shl32I
    ShrU64
    ShrU64I
    ShrU32
    ShrU32I
    ShrS64
    ShrS64I
    ShrS32
    ShrS32I

    // Sums of what a loop computes, where `extra` is a register
    AddShifted     // d = a + (b << `size`), with 64 bits
    AddAdd         // d = a + b + extra
    AddLtU         // d = extra + (a < b)
    OrLtU          // d = extra | (a < b)

    // Divisions: `size` is the number of unused high bits
    DivS
    RemS
    DivU
    RemU

    // Extensions to 64 bits: d = a
    Zext8
    Zext16
    Zext32
    Sext8
    Sext16
    Sext32

    // Floats: d = a op b
    AddF32
    SubF32
    MulF32
    DivF32
    NegF32
    SqrtF32
    FloorF32
    CeilF32
    TruncF32
    RoundF32
    AddF64
    SubF64
    MulF64
    DivF64
    NegF64
    SqrtF64
    FloorF64
    CeilF64
    TruncF64
    RoundF64
    Device     // d = the function `extra` of a device on a and b

    // Comparisons: d = 1 or 0
    Eq
    EqI
    Ne
    NeI
    LtU
    LtUI
    LeU
    LeUI
    LtS64
    LtS64I
    LeS64
    LeS64I
    LtS32
    LtS32I
    LeS32
    LeS32I
    EqF32
    NeF32
    LtF32
    LeF32
    EqF64
    NeF64
    LtF64
    LeF64

    // Floats: d = a * b + the `a` of the next word, rounded once
    MulAddF32
    MulAddF64

    Select     // d = the `a` of the next word ? a : b

    // Conversions: d = a, integers having 64 bits
    SignedToF32
    SignedToF64
    UnsignedToF32
    UnsignedToF64
    F32ToF64
    F64ToF32

    // `size` is the bits of the result, `extra` is 1 when signed
    F32ToInt
    F64ToInt

    // d = memory at a + b, b being a signed offset
    Load8
    Load16
    Load32
    Load64

    // memory at a + d = b, d being a signed offset
    Store8
    Store16
    Store32
    Store64

    // d = memory at a + b + `extra`, an offset, or at a + b times the size of what it loads
    LoadAt8
    LoadAt16
    LoadAt32
    LoadAt64
    LoadScaled16
    LoadScaled32
    LoadScaled64

    // The same with the index in d: memory at a + d + `extra` = b
    StoreAt8
    StoreAt16
    StoreAt32
    StoreAt64
    StoreScaled16
    StoreScaled32
    StoreScaled64

    // d = the frame at offset b
    LoadSlot8
    LoadSlot16
    LoadSlot32
    LoadSlot64

    // the frame at offset d = b
    StoreSlot8
    StoreSlot16
    StoreSlot32
    StoreSlot64

    ZeroSlot       // Clears the frame at offset d; `a` and `b` hold the size, as `Const` does
    ZeroSlot64     // Clears 8 bytes of the frame at offset d

    SlotAddress     // d = address of the frame + b

    // Memory at a, copied from b; the next word holds the size, as `Const` does
    MemCopy
    MemZero
    MemEqual     // d = the same bytes at a and b; the next word holds the register of the size in a

    // The integer of 1 << `size` bytes at a, in one access; `extra` is the operation, on b and on the `a` of the next word
    Atomic

    // An operation of [[Compiler.IrVector]] on lanes of type `size` that writes at a from b and from the
    // `a` of the next word, whose `d` is the rest of what the instruction tells
    Vector

    // d = the low half of the product of two of the arguments at b plus two others, and the high half goes
    // to the address in the last one
    MulWide

    // Calls: `extra` is the number of arguments
    Call             // d = function a, arguments at b
    CallHost         // d = host function a, arguments at b
    CallIndirect     // d = the function at address a, signature then arguments at b
    Jump             // Every jump goes d words after the next one

    // Conditional jumps, on a
    JumpIf
    JumpIfNot

    // Conditional jumps, on a and b
    JumpEq
    JumpEqI
    JumpNe
    JumpNeI
    JumpLtU
    JumpLtUI
    JumpLeU
    JumpGeUI
    JumpLtS64
    JumpLtS64I
    JumpLeS64
    JumpGeS64I
    JumpLtS32
    JumpLtS32I
    JumpLeS32
    JumpGeS32I

    // a += `extra`, on 32 or on 64 bits, then jumps when a < b
    StepJumpLtUI32
    StepJumpLtUI64
    StepJumpLtU32
    StepJumpLtU64

    Return     // Returns a, or nothing when `size` is 0

    Trap       // a is the index of the trap
    Stop       // Ends a call that is refused something
    Decode     // Stands for the code of a function that was not called yet

    Next     // The additional word of the instruction before it, which never runs
    Nop      // Removed before the code runs
}

// Holds one decoded instruction, or the additional word of the one before it.
struct ByteInst
{
    op:    ByteOp
    size:  u8
    extra: u16
    d:     u32
    a:     u32
    b:     u32
}

#assert(#sizeof(ByteInst) == 16)

impl ByteInst
{
    // Reads the 64-bit constant of the instruction.
    #[Swag.Inline]
    mtd const wide()->u64 => .a | (cast(u64, .b) << 32)

    // Reads `b` as a signed constant.
    #[Swag.Inline]
    mtd const immediate()->u64 => cast #bit (u64, cast(s64, cast #bit (s32, .b)))

    // Reads `d` as a signed constant.
    #[Swag.Inline]
    mtd const offset()->s64 => cast(s64, cast #bit (s32, .d))
}

// Holds what a call needs to know about one function.
struct ByteFunction
{
    code:      u32     // First instruction
    count:     u32     // Number of instructions, charged to the budget by each call
    registers: u32     // Number of registers
    frame:     u32     // Bytes of its stack variables, a multiple of 16
    params:    u32     // Number of parameters
    signature: u32     // Index in the signatures, or `NoValue` when no call needs it
}
