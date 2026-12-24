#global internal
#global namespace Semantic

using Core

// States where the value of an expression is.
enum OperandKind: u8
{
    Error         // Nowhere: an error was already reported
    Nothing       // The expression has no value
    Constant      // Known scalar: `bits`
    Data          // Known string, slice or aggregate, at offset `bits` of the module data
    Function      // Known address of function `first` of the module
    Value         // In IR value `first`, and `second` for the count of a string or of a slice
    Place         // In memory, at the address held by IR value `first` plus `bits`
    Type          // Not a value: the type itself
    Scope         // Not a value: the namespace `first`
    Functions     // Not a value yet: the functions named by symbol `first`
    Generic       // Not a value: the generic struct `first`, without its arguments
    Code          // Not a value: the code `first` given to a macro
}

// States what an expression accepts, for the checks and the messages that depend on it.
#[Swag.EnumFlags]
enum OperandFlags: u16
{
    Zero      = 0x00
    Mutable   = 0x01       // Can be assigned
    Variable  = 0x02       // `first` belongs to a variable, which can change later
    Suffixed  = 0x04       // Integer constant typed by a suffix, which never adapts
    Let       = 0x08       // Read-only because it was declared with `let`
    Constant  = 0x10       // Read-only because it was declared with `const`
    Parameter = 0x20       // Read-only because it is a parameter
    Temporary = 0x40       // Lives in storage that nothing else refers to
    Checked   = 0x80       // `maybe` value proven not to be null here
    Owned     = 0x100      // Built by the current statement, which ends it unless something takes it
    Moved     = 0x200      // Named by `#move`: what uses it takes its content
    Relocated = 0x400      // Named by `#relocate`, whose place is then forgotten
    Loose     = 0x800      // Destination that a call which fails can leave unfinished
    Late      = 0x1000     // Place of a `late` value, typed as `maybe` until something reads it
    Guarded   = 0x2000     // Field that only the code of its type can write
    Lending   = 0x4000     // Field whose own fields are also reached from what holds it
    Kept      = 0x8000     // Place whose value is replaced: the whole it belongs to stays the same

    // Address that its type does not tell to be null, although it can be. It shares the bit of `Kept`, which
    // only marks the place of a struct: another bit would make every operand larger.
    Unproven = Kept

    // Part of a value that a dot without a name before it gives, which is only read here. It shares the bit of
    // `Loose`, which only marks what a call writes.
    Dotted = Loose

    // Address of a part that is reached by its name alone, which can become one that writes there. It shares the bit
    // of `Suffixed`, which only marks integers.
    Unlocked = Suffixed
}

// Holds the result of an expression.
struct Operand
{
    kind:   OperandKind      // Where the value is
    flags:  OperandFlags     // What it accepts
    type:   TypeId           // Its type
    first:  u32              // First register, base address, scope or function
    second: u32              // Second register
    local:  u32              // Local variable it reads plus one, or zero
    path:   u32              // Path it was read from, or zero when nothing is known about it
    bits:   u64              // Constant bits, or byte offset
    count:  u64              // Byte or element count of a constant string or slice
}

impl Operand
{
    // Makes the result of an expression that was reported as wrong.
    func error()->Operand => {kind: .Error}

    // Makes the result of an expression without value.
    func nothing()->Operand => {kind: .Nothing, type: Native.Void}

    // Makes a scalar constant.
    func constant(type: TypeId, bits: u64)->Operand => {kind: .Constant, type: type, bits: bits}

    // Makes a boolean constant.
    func boolean(value: bool)->Operand => {kind: .Constant, type: Native.Bool, bits: value ? 1 : 0}

    // Makes a float constant.
    func float(type: TypeId, value: f64)->Operand => {kind: .Constant, type: type, bits: cast #bit (u64, value)}

    // Makes a value held by one register.
    func value(type: TypeId, first: IrValue, second: IrValue = NoValue)->Operand
    {
        return {kind: .Value, type: type, first: first, second: second}
    }

    // Makes a value held in memory.
    func place(type: TypeId, base: IrValue, offset = 0_u64, flags: OperandFlags = .Zero)->Operand
    {
        return {kind: .Place, flags: flags, type: type, first: base, bits: offset}
    }

    // Makes a value held by the constants of the module.
    func data(type: TypeId, offset: u64, count = 0_u64)->Operand
    {
        return {kind: .Data, type: type, bits: offset, count: count}
    }

    // Makes the operand of an expression that names a type.
    func typeName(type: TypeId)->Operand => {kind: .Type, type: type}

    #[Swag.Inline]
    {
        // Returns whether an error was already reported for the expression.
        mtd const isError()->bool => .kind == .Error

        // Returns whether the value is known at compile time.
        mtd const isKnown()->bool => .kind >= .Constant and .kind <= .Function

        // Returns whether the expression has a value, rather than being a name of something else.
        mtd const isValue()->bool => .kind >= .Constant and .kind <= .Place

        // Returns whether the elements of an array can be written.
        //
        // A parameter that is an array gives access to the one of the caller.
        mtd const hasWritableElements()->bool
        {
            return cast(bool, .flags & .Mutable) or cast(bool, .flags & .Parameter) and .local != 0
        }

        // Returns whether an array gives access to its elements to what can write them.
        //
        // A `let` protects the name alone: the slice made from it can be written.
        mtd const lendsElements()->bool
        {
            return .hasWritableElements() or cast(bool, .flags & .Let)
        }

        // Returns the value of a float constant.
        mtd const toFloat()->f64 => cast #bit (f64, .bits)
    }
}
