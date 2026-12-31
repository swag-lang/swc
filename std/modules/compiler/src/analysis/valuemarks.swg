#global #[Swag.StrictSafety]
#global internal

using Core

// Names an operation whose operands the analysis judges before any check of the program.
enum ValueMarkKind: u8
{
    Quotient        // `a` over `b`, signed: the minimum value over -1 has no result
    NotNegative     // `a` is the argument of a function that accepts no negative number
    Unit            // `a` is the argument of a function that accepts a number from -1 to 1
}

// Holds an operation of the source, for what the instructions do not tell.
struct ValueMark
{
    at:       u32     // Index of the instruction that follows it
    kind:     ValueMarkKind
    type:     IrType     // Type of the operands
    a:        IrValue
    b:        IrValue
    position: u32        // Byte offset in the source, as in [[Compiler.IrInst]]
    name:     string     // Name of the function in the source
}

// Holds a value given away by its variable, which no longer has one.
struct MoveMark
{
    at:             u32         // Index of the instruction that follows the copy
    source, target: IrValue     // Addresses it is copied from and to
    sourceOffset:   u64
    targetOffset:   u64
    size:           u32     // Bytes that are abandoned
    position:       u32     // Byte offset in the source, as in [[Compiler.IrInst]]
    name:           u32     // Name of the variable in the table of the program
}

// Holds a lock or an atomic, or what has one, that the source moves away with `#move`: a task can still have it.
struct SyncMoveMark
{
    at:      u32     // Index of the instruction that follows
    address: IrValue
    offset:  u64
    size:    u32
}

// Holds a variable that can point to another one.
struct ViewMark
{
    value:    IrValue
    position: u32     // Where it takes its value first
    name:     u32     // In the table of the program
}

// Names how long a value stays in its place.
enum PlaceMarkKind: u8
{
    Named         // Until the end of the block of a variable
    Parameter     // Until the end of the function that received it
    Temporary     // Until the end of the statement that built it
    Frame         // The same as a variable, without a name
    Cast          // Until the end of the function: a cast to a type known at run time keeps there what its result can show
    Caught        // Until the end of the handler that names an error, with everything that the error leads to
    VariadicPack  // The array of variadic arguments made for a call, until the end of its statement
}

// Tells what an address, or a register, stands for in the source.
struct PlaceMark
{
    at:        u32         // Index of the instruction that follows its first value
    value:     IrValue     // Address of the place, or register of the variable
    kind:      PlaceMarkKind
    isDropped: bool     // Something runs at the end of its value
    extent:    u32      // Block or statement that ends it, from [[Compiler.FunctionMarks.scopes]]
    position:  u32      // Byte offset in the source of its name, or of what builds it
    name:      u32      // Name of the variable in the table of the program, or zero
}

// Names a field that the value around it owns: what it points to ends with this value.
struct OwnedMark
{
    address: IrValue     // Address of the field, less `offset`
    offset:  u64
}

// Holds a value that leaves the function in another way than its result.
struct LeaveMark
{
    at:       u32         // Index of the instruction that follows it
    address:  IrValue     // Where it is, less `offset`
    offset:   u64
    size:     u64
    position: u32      // Byte offset in the source, as in [[Compiler.IrInst]]
    isBoxed:  bool     // It is an `any`, and what it shows is copied
    type:     u32
}

// Tells that a call makes a context the one of the thread, until another one takes its place.
struct ContextMark
{
    at:    u32         // Index of the call
    value: IrValue     // Address of the context
}

// Tells that a value is the address of an element of an array whose length is known.
struct ElementMark
{
    value:   IrValue     // The address of the array, plus some elements
    room:    u32         // Bytes from the first element to the last one, plus one
    bounded: bool        // The program tests the index before computing the address
    deferredOffset: u64  // Constant offset of the array, when lowering adds it after the index
    elementBytes:   u32  // Size of one element, independent of how the index was computed
}

// Tells that a value has just taken the bytes of another one, and that its type has put them right.
struct TakeMark
{
    at:             u32     // Index of the instruction that follows
    source, target: IrValue
    sourceOffset, targetOffset: u64
    size:           u64
    isCopied:       bool     // The source keeps what it owns, and the target has its own
    isStale:        bool     // The source keeps the bytes of what the target now owns, so that nothing can release it
}

// Names what a call asks an allocator for.
enum RequestKind: u8
{
    None        // Nothing that gives or takes a block
    Make        // A block, whose address goes in the request
    Release     // The end of the block that the request has the address of
}

// Tells that a call is a request to an allocator.
struct RequestMark
{
    at:     u32     // Index of the call
    kind:   RequestKind
    offset: u64     // Place of the address in the request
}

// Tells that the code of a strict source names a field of a value in memory.
struct FieldMark
{
    at:       u32         // Index of the instruction that follows
    address:  IrValue     // Address of the field, less `offset`
    offset:   u64
    place:    u64     // Offset of the field in the value that has it
    owner:    u32     // Type of this value in the table of the program
    type:     u32     // Type of the field
    name:     u32     // Name of the field in the table of the program
    uses:     u32     // Its attributes, as in [[Compiler.Semantic.Attributes]]
    position: u32     // Byte offset in the source, as in [[Compiler.IrInst]]
}

// Tells which method of an interface a call of a strict source runs.
struct MethodMark
{
    at:       u32     // Index of the call
    function: u32     // Its declaration in the interface
}

// Tells that a trap of a strict source stops what a condition refuses.
struct ConditionMark
{
    at:       u32      // Index of the trap
    first:    u32      // First instruction of the condition
    function: u32      // Function that asks for it, or `NoValue` for `Swag.prove`
    node:     u32      // The condition, in the source of the function or in the one of the code
    unit:     u32      // This source
    isGiven:  bool     // The function starts with what its callers have shown
}

// Tells where an object that implements `Swag.IAllocator` is, for a strict source.
struct AllocatorMark
{
    at:     u32         // Index of the instruction that follows
    value:  IrValue     // Address, before the offset
    offset: u64
    size:   u64
}

// Tells from where on the code comes from another macro, or from none.
struct ExpansionMark
{
    at:     u32     // Index of the first instruction
    number: u32     // In the calls to the macros of the program, from 1, or zero
}

// Scope of what the caller sees.
private const CallerScope = 0_u32

// Scope of the body of a function, and of its parameters.
const FunctionScope = 1_u32

// Holds the static checks asked for from an instruction on.
struct CheckRange
{
    at:     u32     // Index of the first instruction
    checks: Semantic.SafetyChecks
    levels: Semantic.WarningLevels     // What the attributes do to each warning
}

// Names what a [[Compiler.StrictMark]] tells.
enum StrictMarkKind: u8
{
    Scope       // The code of a block or a statement, whose number is `what`
    Place       // The value `first` is the address of a place of type `what`, or a register of this type
    Trusted     // The code of a block with `Swag.Trusted`
    Level       // The variable at the address `first`, plus `position`, has the attributes `what`
    Thread      // The value `first` is the address of the variable `tls` whose symbol is `what`
    Use         // The value `first` is read before the instruction `last`, which nothing else tells
}

// Holds what only the checkers of strict safety read. Other functions have none.
struct StrictMark
{
    kind:     StrictMarkKind
    first:    u32     // First instruction, or value
    last:     u32     // Index after the last instruction
    what:     u32     // Number of the scope, type of the place, or offset read after a value plus one
    position: u32     // Where the statement is in the sources, or zero
}

// Names an operation that nothing proves, which only trusted code makes in a strict source.
enum RawKind: u8
{
    Index       // An element of a `[*] T`, which has no bound
    Number      // An address made from a number
    Type        // The address of something, taken for the one of something else
    Const       // `#unconst`
    Slice       // A slice or a text made from an address and a count
    Foreign     // The call of a foreign function
    Memory      // A copy, a clear or a comparison of bytes that no type or no count proves
    Counted     // The call of a function of `Core.Memory` that does the same; the value is this function
    Allocator   // The interface of an allocator, made from an object
    Bare        // The call of a function of a source that is not strict, with an address without a type
    Union       // A field of a union that has no tag, where another field can have been written
    Code        // An address taken for a function
    Address     // What the compiler does itself with an address of which it proves nothing
    Object      // The end or the start of the life of objects, out of the order that the compiler follows
    Danger      // The call of a function with `Swag.NeedsTrust`, or its address; the value is this function
    Overwrite   // An assignment over a lock or an atomic
    Forged      // A number read as an enum, which holds only the values that its type gives it
    CopyLock    // The copy of a lock, which stays held when a task holds it
    BlockExtent // The length a trusted function assumes for a block
}

// Tells where a strict source has such an operation.
struct RawMark
{
    at:     u32     // Index of the instruction that follows
    unit:   u32     // Source
    start:  u32     // Byte offset
    length: u32     // Byte length
    kind:   RawKind
    value:  IrValue     // Address that leads to the element, or `NoValue`
}

// Holds what the source states about the code of one function, and that the IR does not hold.
//
// The code generator writes it beside the instructions, then [[Compiler.KeptMarks]] keeps it for the analysis.
struct FunctionMarks
{
    ranges:         Array!{CheckRange}     // In the order of the instructions; everything is checked before the first one
    values:         Array!{ValueMark}      // In the order of the instructions
    moves:          Array!{MoveMark}       // In the order of the instructions
    views:          Array!{ViewMark}
    places:         Array!{PlaceMark}     // In the order of the declarations; the last one of an address is the good one
    owned:          Array!{OwnedMark}
    leaves:         Array!{LeaveMark}     // In the order of the instructions
    contexts:       Array!{ContextMark}
    elements:       Array!{ElementMark}     // In the order of the values
    takes:          Array!{TakeMark}
    renewals:       Array!{u32}               // Calls that put right a value just copied or moved, by index
    ends:           Array!{u32}               // Calls that run what a value does at its end, by index
    requests:       Array!{RequestMark}       // In the order of the instructions
    fields:         Array!{FieldMark}         // In the order of the instructions, for a strict source only
    methods:        Array!{MethodMark}        // The same
    conditions:     Array!{ConditionMark}     // The same
    unasked:        Array!{u32}               // Tests that only the proof asks for, by the index of their branch or trap
    syncMoves:      Array!{SyncMoveMark}      // In the order of the instructions, for a strict source only
    failures:       Array!{u32}               // Returns of a call that failed, whose result nobody reads, by index
    counts:         Array!{IrValue}           // Words that are numbers for the program, and never addresses
    numbers:        Array!{u32}               // Stores in the place of a number, by index: nobody reads an address there
    expansions:     Array!{ExpansionMark}     // In the order of the instructions
    scopes:         Array!{u32}               // Scope around each one, which comes before it
    strict:         Array!{StrictMark}
    digits:         Array!{u32}               // Instructions that follow an address read as a number, by index, for a strict source only
    raws:           Array!{RawMark}           // The same, in the order of the source
    allocators:     Array!{AllocatorMark}     // The same, for the objects whose state no promise covers
    errorValue:     IrValue                   // Parameter that shows where an error goes, or `NoValue`
    changes:        Semantic.ChangeMarks      // What the source changes while views can show it
    keepsViews:     bool                      // What the function returns is copied before its variables end
    encoded:        Array!{IrValue}           // Addresses that the code turns into numbers
    returnsAddress: bool                      // The result of the function is a pointer
    isAnalyzed:     bool                      // The function was judged, and nothing is left to report
}

impl FunctionMarks
{
    mtd clear()
        where ends .scopes
        where ends .encoded
        where ends .strict
        where ends .expansions
        where ends .numbers
        where ends .counts
        where ends .failures
        where ends .allocators
        where ends .raws
        where ends .digits
        where ends .syncMoves
        where ends .conditions
        where ends .methods
        where ends .fields
        where ends .requests
        where ends .ends
        where ends .renewals
        where ends .takes
        where ends .elements
        where ends .contexts
        where ends .leaves
        where ends .owned
        where ends .places
        where ends .unasked
        where ends .views
        where ends .moves
        where ends .values
        where ends .ranges
    {
        .ranges.clear()
        .values.clear()
        .moves.clear()
        .views.clear()
        .unasked.clear()
        .places.clear()
        .owned.clear()
        .leaves.clear()
        .contexts.clear()
        .elements.clear()
        .takes.clear()
        .renewals.clear()
        .ends.clear()
        .requests.clear()
        .fields.clear()
        .methods.clear()
        .conditions.clear()
        .syncMoves.clear()
        .digits.clear()
        .raws.clear()
        .allocators.clear()
        .failures.clear()
        .counts.clear()
        .numbers.clear()
        .expansions.clear()
        .scopes.clear()
        .scopes.add(CallerScope)
        .scopes.add(CallerScope)
        .strict.clear()
        .errorValue = NoValue
        .keepsViews = false
        .encoded.clear()
        .changes.clear()
        .isAnalyzed = false
    }

    // Forgets what follows `count` instructions, and the values from number `values` on.
    mtd rewind(count, values: u64)
        where ends .strict
        where ends .moves
        where ends .values
        where ends .ranges
        where ends .contexts
        where ends .expansions
        where ends .takes
        where ends .failures
        where ends .digits
        where ends .raws
        where ends .allocators
        where ends .conditions
        where ends .syncMoves
        where ends .methods
        where ends .fields
        where ends .requests
        where ends .ends
        where ends .renewals
        where ends .encoded
        where ends .numbers
        where ends .counts
        where ends .elements
        where ends .leaves
        where ends .owned
        where ends .places
    {
        while .places.count != 0 and .places.back().value >= values
        {
            .places.removeBack()
        }

        while .owned.count != 0 and .owned.back().address >= values
        {
            .owned.removeBack()
        }

        while .leaves.count != 0 and .leaves.back().at >= count
        {
            .leaves.removeBack()
        }

        while .elements.count != 0 and .elements.back().value >= values
        {
            .elements.removeBack()
        }

        while .counts.count != 0 and .counts.back() >= values
        {
            .counts.removeBack()
        }

        while .numbers.count != 0 and .numbers.back() >= count
        {
            .numbers.removeBack()
        }

        while .encoded.count != 0 and .encoded.back() >= values
        {
            .encoded.removeBack()
        }

        while .renewals.count != 0 and .renewals.back() >= count
        {
            .renewals.removeBack()
        }

        while .ends.count != 0 and .ends.back() >= count
        {
            .ends.removeBack()
        }

        while .requests.count != 0 and .requests.back().at >= count
        {
            .requests.removeBack()
        }

        while .fields.count != 0 and (.fields.back().at > count or .fields.back().address >= values)
        {
            .fields.removeBack()
        }

        while .methods.count != 0 and .methods.back().at >= count
        {
            .methods.removeBack()
        }

        while .syncMoves.count != 0 and .syncMoves.back().at >= count
        {
            .syncMoves.removeBack()
        }

        while .conditions.count != 0 and .conditions.back().at >= count
        {
            .conditions.removeBack()
        }

        while .allocators.count != 0 and .allocators.back().at > count
        {
            .allocators.removeBack()
        }

        while .raws.count != 0 and .raws.back().at > count
        {
            .raws.removeBack()
        }

        while .digits.count != 0 and .digits.back() > count
        {
            .digits.removeBack()
        }

        while .failures.count != 0 and .failures.back() >= count
        {
            .failures.removeBack()
        }

        while .takes.count != 0 and .takes.back().at >= count
        {
            .takes.removeBack()
        }

        while .expansions.count != 0 and .expansions.back().at > count
        {
            .expansions.removeBack()
        }

        while .contexts.count != 0 and .contexts.back().at >= count
        {
            .contexts.removeBack()
        }

        while .ranges.count != 0 and .ranges.back().at >= count
        {
            .ranges.removeBack()
        }

        while .values.count != 0 and .values.back().at >= count
        {
            .values.removeBack()
        }

        while .moves.count != 0 and .moves.back().at >= count
        {
            .moves.removeBack()
        }

        .changes.rewind(count)
        var kept = 0_u64
        for i in .strict.count
        {
            let mark    = .strict[i]
            let isValue = mark.kind == .Place or mark.kind == .Use
            if (not isValue or mark.first < values) and mark.last <= count
            {
                .strict[kept] = mark
                kept += 1
            }
        }

        .strict.resize(kept)
    }

    // Follows the instructions, once what was added before each one starts at the place that `places` tells.
    //
    // There is one place more than instructions. A mark that names an instruction follows it past what was added.
    mtd moveTo(places: [..] const u32)
    {
        for ref item in .ranges
        {
            item.at = places[item.at]
        }

        for ref item in .values
        {
            item.at = places[item.at]
        }

        for ref item in .moves
        {
            item.at = places[item.at]
        }

        .changes.moveTo(places)

        for ref item in .syncMoves
        {
            item.at = places[item.at]
        }

        for ref item in .places
        {
            item.at = places[item.at]
        }

        for ref item in .leaves
        {
            item.at = places[item.at]
        }

        for ref item in .takes
        {
            item.at = places[item.at]
        }

        for ref item in .expansions
        {
            item.at = places[item.at]
        }

        for ref item in .strict
        {
            switch #complete item.kind
            {
            case .Scope, .Trusted:
                item.first = places[item.first]
                item.last  = places[item.last]

            case .Use:
                item.last = places[item.last]

            case .Place, .Level, .Thread:
                break     // Only a value
            }
        }

        for ref item in .contexts
        {
            item.at = places[item.at + 1] - 1
        }

        for ref item in .requests
        {
            item.at = places[item.at + 1] - 1
        }

        for ref item in .fields
        {
            item.at = places[item.at]
        }

        for ref item in .methods
        {
            item.at = places[item.at + 1] - 1
        }

        for ref item in .conditions
        {
            item.at    = places[item.at + 1] - 1
            item.first = places[item.first]
        }

        for ref at in .digits
        {
            deref at = places[deref at]
        }

        for ref item in .allocators
        {
            item.at = places[item.at]
        }

        for list in [ref .renewals, ref .ends, ref .failures, ref .numbers]
        {
            for ref at in deref list
            {
                deref at = places[deref at + 1] - 1
            }
        }
    }
}
