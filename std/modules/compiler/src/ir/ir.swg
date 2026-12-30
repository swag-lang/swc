#global public

using Core

// Names the machine types an IR value can have. A pointer is an `I64` and a `bool` an `I8`.
//
// A vector is only what the optimizer makes of the operations on vectors in memory: no parameter, result
// nor argument of a call is one.
enum IrType: u8
{
    Void      // No value
    I8        // 8-bit integer
    I16       // 16-bit integer
    I32       // 32-bit integer
    I64       // 64-bit integer or address
    F32       // 32-bit float
    F64       // 64-bit float
    V128      // 16 bytes, whose lanes each operation chooses; a `Const` repeats its 64 bits
    V256      // 32 bytes, in the same way
    F32x2     // Two 32-bit floats; it and the next ones are for a device, and a `Const` gives every lane the same bits
    F32x3     // Three of them, in 12 bytes
    F32x4     // Four of them
    I32x2     // Two 32-bit integers
    I32x3     // Three of them, in 12 bytes
    I32x4     // Four of them
}

// Names every IR operation.
//
// `d`, `a`, `b` and `imm` are the fields of [[Compiler.IrInst]], and `T` its type. An integer has no
// sign of its own: the operation states how it reads its operands. A float operation that gives a NaN
// does not state its sign nor its payload.
enum IrOp: u8
{
    Nop                 // Does nothing
    Const               // d = imm, the bits of the value; an `F32` uses the low 32 bits
    Copy                // d = a
    Add                 // d = a + b, wrapping
    Sub                 // d = a - b, wrapping
    Mul                 // d = a * b, wrapping
    DivS                // d = a / b, signed; the most negative value over -1 wraps
    DivU                // d = a / b, unsigned; `detail` is how many low bits of `a` can be set where the source divides, or zero
    RemS                // d = a % b, signed; the most negative value over -1 gives 0
    RemU                // d = a % b, unsigned; the same
    And                 // d = a & b
    Or                  // d = a | b
    Xor                 // d = a ^ b
    Shl                 // d = a << b; `b` has type `T` and is below the width
    ShrS                // d = a >> b, keeping the sign
    ShrU                // d = a >> b, filling with zeros
    Neg                 // d = -a, wrapping
    Not                 // d = ~a
    AddF                // d = a + b, float
    SubF                // d = a - b, float
    MulF                // d = a * b, float
    DivF                // d = a / b, float; [[Compiler.contractFloats]] leaves alone those of the four with [[Compiler.RoundedFloat]] in `imm`
    NegF                // d = -a, float
    SqrtF               // d = square root of a
    FloorF              // d = greatest whole number that is not above a
    CeilF               // d = smallest whole number that is not below a
    TruncF              // d = whole part of a
    RoundF              // d = nearest whole number, away from zero when there are two
    MulAddF             // d = a * b + value `imm`, float, rounded once
    Eq                  // d: I8 = a == b; `T` is the type of the operands, as for every comparison
    Ne                  // d: I8 = a != b
    LtS                 // d: I8 = a < b, signed
    LeS                 // d: I8 = a <= b, signed
    LtU                 // d: I8 = a < b, unsigned
    LeU                 // d: I8 = a <= b, unsigned
    EqF                 // d: I8 = a == b, float; false with a NaN
    NeF                 // d: I8 = a != b, float; true with a NaN
    LtF                 // d: I8 = a < b, float; false with a NaN
    LeF                 // d: I8 = a <= b, float; false with a NaN
    Select              // d = value `imm` ? a : b; the condition is an `I8`, 0 or 1
    ExtendS             // d: T = a sign-extended from its own type; `detail` is one for an index, whose use is an error when it is negative: any other number can then be there
    ExtendU             // d: T = a zero-extended from its own type
    Truncate            // d: T = low bits of a
    IntToFloatS         // d: T = signed integer a
    IntToFloatU         // d: T = unsigned integer a; from I64 to F32, it is first rounded to F64
    FloatToIntS         // d: T = float a toward zero, signed
    FloatToIntU         // d: T = float a toward zero, unsigned
    FloatToFloat        // d: T = float a of the other width
    BitCast             // d: T = the bits of a, of the same width
    CountOnes           // d = number of bits of a that are one; `T` is `I32` or `I64` here and in the next ones
    LeadingZeros        // d = number of bits above the highest one of a, or the width when a is zero
    TrailingZeros       // d = number of bits below the lowest one of a, or the width when a is zero
    SwapBytes           // d = the bytes of a in the other order
    MulHigh             // d = the high half of the 128 bits of a * b, unsigned; `T` is `I64`
    Prefetch            // brings the memory at a closer, whatever the address; changes nothing
    Breakpoint          // stops in the debugger, or ends the program when there is none
    Load                // d: T = memory at a + imm (signed offset)
    LoadThread          // d: I64 = memory of the running thread, at a from the address the system keeps for it; zero in an interpreter
    Store               // memory at a + imm = b, of type T
    SlotAddress         // d = address of stack slot a, plus imm
    GlobalAddress       // d = address of byte imm of the module data; `detail` is one when what is there never changes and holds no address, which can be left out
    FuncAddress         // d = address of function a of the module
    HostAddress         // d = address of host function a of the module
    MemCopy             // copies imm bytes from b to a; the ranges do not overlap, and `detail` is one when they hold a vector
    MemZero             // clears imm bytes at a
    MemEqual            // d: I8 = the value `imm`: I64 bytes at a and b are the same; it can read all of them
    AtomicLoad          // d: T = integer at a, in one access, as for the next ones; no other access moves across it
    AtomicStore         // integer at a = b
    AtomicAdd           // d: T = integer at a, which becomes d + b, wrapping
    AtomicAnd           // d: T = integer at a, which becomes d & b
    AtomicOr            // d: T = integer at a, which becomes d | b
    AtomicXor           // d: T = integer at a, which becomes d ^ b
    AtomicExchange      // d: T = integer at a, which becomes b
    AtomicCompare       // d: T = integer at a, which becomes b when it was value `imm`
    Vector              // the operation of `detail` on vectors of `T` in memory: writes a from b and value `imm`; see [[Compiler.IrVector]]
    Packed              // d: T = the operation of `detail` on vector values a, b and value `imm`; see [[Compiler.packedDetail]]
    Each                // d: T = the operation `detail` on numbers, done on each lane of a, b and value `imm`; a comparison sets every bit of the lanes where it holds, and `Select` reads such a mask. An operand that the operation does not read is the same as `a`
    Extract             // d: T = lane `detail` of a
    Insert              // d: T = a with b as lane `detail`
    Spread              // d: T = a in every lane
    Shuffle             // d: T = the lanes of a and b that `detail` tells; see [[Compiler.shuffledLane]]
    Compute             // d: T = the function `detail` of the device (args at b, imm of them), which only depends on them; see [[Compiler.IrDeviceCall]]
    Device              // d: T = the function `detail` of the device (args at b, imm of them), which other invocations can see
    ResourceAddress     // d = address of the first byte behind descriptor a of table `detail` of [[Compiler.IrDevice.resources]]
    Call                // d = function a of the module (args at b, imm of them)
    CallHost            // d = host function a of the module (args at b, imm of them), C convention
    CallIndirect        // d = the function whose address is value a (args at b, imm of them), C convention
    Jump                // goes to block a
    Branch              // goes to block a when value `d` is 1, to block b when it is 0
    Return              // returns value a, or nothing when T is `Void`
    Trap                // stops the program with trap code imm; never returns
}

// Names what [[Compiler.IrOp.Trap]] reports.
enum IrTrap: u8
{
    Unreachable      // Reached code marked `unreachable`
    Assert           // A `Swag.assert` failed
    Bounds           // An index is out of its range
    DivideByZero     // An integer was divided by zero
    Overflow         // Integer arithmetic overflowed
    NullAddress      // A null address was used
    InvalidCast      // A cast lost information
    Domain           // A mathematical function does not accept its argument
    WrongCase        // A tagged union does not hold the case that was read
    Breakpoint       // A `Swag.breakpoint` was reached, where no debugger looks
    Uncaught         // Nothing handled an error
    BadAddress       // An address that the process does not have was used
    BadShift         // An amount of bits is negative or not below the number of those of the value
    BadCount         // A loop would run a negative number of times
}

// Refers to a value of a function, a register that can be written several times.
alias IrValue = u32

// Tells, in the `imm` of a sum, a difference, a product or a quotient of floats, that its result is rounded, and
// that its operands are, even where [[Compiler.contractFloats]] rounds a product and a sum once.
const RoundedFloat = 1_u64

// Tells, in the `detail` of a `CallIndirect`, that it runs a closure: its last argument is the address of what the closure
// captured, 8 bytes into it.
const ClosureCall = 1_u32

// Marks a direct call of the compiler's byte comparison. The arguments are two addresses
// and the byte count. It returns zero exactly when the ranges compare equal.
internal const ByteOrderCall = 2_u32

// Stands for a value that is absent, such as the result of a call to a function without one.
const NoValue = Swag.U32.Max

// Number of registers that can hold a parameter during a whole recursion: see [[Compiler.IrFunction.carried]].
const MaxCarried = 5

// Holds one instruction. The last one of each block, and only that one, is `Jump`, `Branch`,
// `Return` or `Trap`.
struct IrInst
{
    public op:       IrOp       // What it does
    public type:     IrType     // Type it works on
    public dst:      u32        // Value it writes, or [[Compiler.NoValue]]
    public a:        u32        // First operand
    public b:        u32        // Second operand
    public position: u32        // Byte offset in the source it comes from
    public detail:   u32        // What a `Vector` or a `Packed` does, from [[Compiler.vectorDetail]] or [[Compiler.packedDetail]]
    public imm:      u64        // Constant operand
}

// Position of the first source that the compiler adds, after all those of a program.
internal const LibraryBase = 0xC000_0000_u32

// Adds `inst` to `code`, for what the source has at `position`.
#[Swag.Inline]
internal func addAt(code: *Array!{IrInst}, inst: IrInst, position: u32)
    where ends code
{
    let added = append(code)
    deref added    = inst
    added.position = position
}

// Holds a run of instructions entered at its first one and left by its last one.
struct IrBlock
{
    public first: u32     // Index of the first instruction in [[Compiler.IrFunction.code]]
    public count: u32     // Number of instructions
}

// Describes a stack variable whose address is taken.
struct IrSlot
{
    public size:    u32      // Size in bytes
    public align:   u32      // Alignment in bytes, a power of two up to 16
    public isShown: bool     // A debugger reads it: the optimizer keeps it and what is written there
    public isCopy:  bool     // Only a debugger reads it: it has a copy of a variable, or its address
    public layout:  u32 = NoValue     // For a device, what it holds, in [[Compiler.IrDevice.layouts]], or [[Compiler.NoValue]]
}

// Holds one function.
//
// The parameters are the first values. Blocks are filled one at a time and in order: start each
// one with [[Compiler.IrFunction.beginBlock]]. Block zero is the entry.
struct IrFunction
{
    public name:          String              // Full name, such as `Module.Type.method`
    public returnType:    IrType              // Type of the result
    public paramCount:    u32                 // Number of parameters
    public values:        Array!{IrType}      // Type of every value, parameters first
    public slots:         Array!{IrSlot}      // Stack variables
    public blocks:        Array!{IrBlock}     // Blocks
    public code:          Array!{IrInst}      // Instructions of every block
    public arguments:     Array!{IrValue}     // Arguments of the calls
    public isKept:        bool                // The optimizer does not copy the code in its callers
    public isReplaced:    bool                // Another code takes its place while the program runs: what this one does tells its callers nothing
    public isInlined:     bool                // The optimizer copies the code in its callers, unless it is really large
    public isOpening:     bool                // It only writes memory that the program could not address before
    public findsContext:  bool                // It gives the context of the thread, the same one until another call, and does nothing else that the program sees
    public isLocal:       bool                // Only the direct calls of the module run it; [[Compiler.removeUnusedFunctions]] finds it out
    public hasNewResult:  bool                // The first parameter is the address of a result that no other parameter is an address in
    public words:         [2] IrType          // Registers of the structure that it returns to C, as `I64` or `F64`, or `Void`. It then returns the address of these words
    public isWindows:     bool                // Its parameters are where the x64 convention of Windows puts them, and it keeps the registers that this one does
    public readsDigits:   bool                // It can take an address for a number
    public refused:       u32                 // First thing of the code that a device does not have, plus one, in [[Compiler.Semantic.Program.refusals]], or zero
    public carried:       [MaxCarried] u8     // For each register that calls keep, the parameter that arrives there instead of its usual place, plus one, or zero: see [[Compiler.keepArguments]]
    public isStrictFloat: bool                // Floats round after each operation: [[Compiler.contractFloats]] leaves the function as it is

    public shown:       Array!{IrShownVariable}     // Its variables and its parameters, for a debugger, or none
    public shownResult: u32 = NoValue     // Type of its result in [[Compiler.IrShown.types]], or [[Compiler.NoValue]]
    public shownFirst:  u32     // First position of its own code in the sources, when a debugger shows its variables
    public shownLast:   u32     // Last one
}

impl IrFunction
{
    // Adds a value of type `type`.
    mtd addValue(type: IrType)->IrValue
        where ends .values
    {
        deref append(ref .values) = type
        return cast(u32, .values.count - 1)
    }

    // Returns the arguments of an instruction that has a list of them.
    mtd const argumentsOf(inst: *const IrInst)->[..] const IrValue => rangeOf(ref .arguments, inst.b, inst.imm)

    // Adds a stack variable.
    mtd addSlot(size, align: u32)->u32
        where ends .slots
    {
        return addIndexed(ref .slots, IrSlot{size, align})
    }

    // Reserves a block, to be referred to before it is filled.
    mtd addBlock()->u32
        where ends .blocks
    {
        deref append(ref .blocks) = IrBlock{0, 0}
        return cast(u32, .blocks.count - 1)
    }

    // Makes the next instructions belong to `block`, which must not have been filled.
    mtd beginBlock(block: u32)
    {
        .blocks[block].first = cast(u32, .code.count)
    }

    // Gives the function the code and the blocks that a pass wrote, which takes those that it had.
    internal mtd exchangeBlocks(code: *Array!{IrInst}, blocks: *Array!{IrBlock})
    {
        swap(ref .code, code)
        swap(ref .blocks, blocks)
    }

    // Adds to `code` an instruction that computes a new value, and returns this value.
    internal mtd compute(code: *Array!{IrInst}, inst: IrInst)->IrValue
        where ends .values
        where ends code
    {
        let value = .addValue(traitsOf(inst.op) & .Compares ? .I8 : inst.type)
        let added = append(code)
        deref added = inst
        added.dst   = value
        return value
    }

    // Adds to `code` a constant, and returns its value.
    internal mtd constant(code: *Array!{IrInst}, type: IrType, bits: u64, position: u32)->IrValue
        where ends .values
        where ends code => .compute(code, IrInst{.Const, type, NoValue, NoValue, NoValue, position, imm: bits})

    // Gives back the storage that its lists do not use, once nothing is to be added for long.
    //
    // A list grows to twice its size, and an optimized function is often a small part of what was copied in it.
    internal mtd fit()
    {
        fit(ref .values)
        fit(ref .slots)
        fit(ref .blocks)
        fit(ref .code)
        fit(ref .arguments)
    }

    // Adds an instruction to `block`, the one last begun.
    mtd emit(block: u32, inst: IrInst)
        where ends .code
    {
        deref append(ref .code) = inst
        .blocks[block].count    += 1
    }
}

// Describes a function of the host program that the module calls.
//
// An integer narrower than 64 bits reaches it zero-extended: the types here hold no sign.
struct IrHostFunction
{
    public name:       String                // Name the source refers to it by
    public address:    maybe *const void     // Entry point, with the C calling convention
    public returnType: IrType                // Type of the result
    public params:     Array!{IrType}        // Type of each parameter
    public library:    String                // Shared library that holds it, such as `libc.so.6`, or nothing when the caller of the compiler provides it
    public archive:    String                // Archive or object that a file takes it from, or nothing; only [[Compiler.compileProgram]] uses it
    public isShared:   bool                  // `library` is one that this compiler made, whose functions only a program can call

    // Types of the two registers of a structure that it returns, `I64` or `F64`, or `Void` for none.
    //
    // `returnType` is then `Void`, and the last parameter, which goes on the stack, is not one of the
    // function: it is the address where the caller writes both registers.
    public words: [2] IrType

    // The parameter before the address of `words` is that of the function to call, which only the program
    // knows. `address`, `library` and `name` then mean nothing.
    public isIndirect: bool

    // The function follows the x64 convention of Windows, whatever the system. Its address is the last
    // parameter, and `address`, `library` and `name` mean nothing.
    public isWindows: bool
}

// Asks for the address of a function or of module data to be written in the module data.
struct IrRelocation
{
    public offset:     u64           // Where to write the 64-bit address in [[Compiler.IrModule.data]]
    public isFunction: bool          // `target` is a function index rather than a data offset
    public target:     u64           // Function index or byte offset
    public parts:      u8 = 0xFF     // Bytes of the address that are written, the first one in the low bit; the data gives the others

    internal
    {
        isKnown:    bool     // The optimizer can read the address: [[markConstants]] tells
        leadsToFix: bool     // The target is a constant without addresses
    }
}

impl IrRelocation
{
    // Returns the word to write for `address`, where the data has `before`.
    mtd const wordOf(address, before: u64)->u64 => wordOfParts(.parts, address, before)
}

// Returns the bytes `parts` of `address`, and those of `before` for the others.
internal func wordOfParts(parts: u8, address, before: u64)->u64
{
    if parts == 0xFF
    {
        return address
    }

    var mask = 0_u64
    for i in 8_u32 where parts >> i & 1 != 0
    {
        mask |= 0xFF_u64 << (i * 8)
    }

    return (address & mask) | (before & ~mask)
}

// Tells where a value is in the module data: a variable, a constant or a part of one.
//
// An address that the module names belongs to the value when it is one of these bytes, which
// [[Compiler.placeData]] relies on. The byte after the value is one of them, for the address of its end.
struct IrVariable
{
    public offset:     u64          // Index of its first byte in [[Compiler.IrModule.data]]
    public size:       u64          // Number of bytes, with the one after it
    public align:      u32 = 64     // Power of two that its place is a multiple of
    public isConstant: bool         // The program never writes it, and does not tell it from an equal one without addresses
}

// Holds the code and the data of one program.
struct IrModule
{
    public arch:        CodeArch                   // Machine that its code is for, which tells the operations that it can have
    public functions:   Array!{IrFunction}         // Functions
    public hosts:       Array!{IrHostFunction}     // Functions provided by the host
    public data:        Array!{u8}                 // Constants and global variables, 16-byte aligned
    public relocations: Array!{IrRelocation}       // Addresses to write in `data`
    public distances:   Array!{u64}                // Offsets in `data` of the 4-byte distances from their own end to other data
    public variables:   Array!{IrVariable}         // The values of `data`, in the order of their offsets, or none when they cannot move
    public starts:      Array!{u64}                // Where the values of `data` are, in order, once [[Compiler.placeData]] has emptied `variables`
    public dataAlign:   u32 = 64                   // Power of two that every alignment of `data` divides
    public interpreted: u64                        // Offset plus one in `data` of the word that is one when an interpreter runs the module, or zero

    // Function that a trap calls with its number and its position, or `NoValue`. The trap stops the program when
    // this function returns. An interpreter does not call it.
    public trapped: u32 = NoValue
    public sources: u64     // Offset plus one in `data` of the lines of the sources, for the reports, or zero

    public shown:  IrShown      // Types and variables, for a debugger, or none
    public device: IrDevice     // What a device needs to know, or nothing for a processor
}
