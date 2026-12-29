#global internal
#global namespace Semantic

using Core, Core.Math

// Names the place a value is converted for, which decides what is allowed and how it is reported.
enum CastRole: u8
{
    Other        // An assignment or an operand
    Initial      // The initial value of `name`
    Argument     // Argument `index` of a call to `callee`, for the parameter `name`
    Return       // The result of the function `callee`
    Field        // The field `name` of the struct `callee`
    Explicit     // `cast`
}

// Describes a requested conversion.
struct CastContext
{
    isGiven:    bool         // An element of an array literal, which a struct takes as a field does
    role:       CastRole     // What the value is for
    wraps:      bool         // `#wrap`: values out of range are cut
    bits:       bool         // `#bit`: the bits are kept as they are
    isOpen:     bool         // One of the arguments that a `...` takes, read-only or not
    unconst:    bool         // `#unconst`: a read-only target can become writable
    name:       NameId       // Declaration the value is for
    callee:     NameId       // Function or struct that holds this declaration
    index:      u32          // Argument number, from one
    isNative:   bool         // Given to a function of another language, whose declaration tells less about the pointers behind a pointer
    isTrial:    bool         // Tells whether a function that is not chosen yet takes the argument
    isAlone:    bool         // The functions of the structs take no part
    isMoved:    bool         // The parameter is declared with `#move`
    isComputed: bool         // The result of an operator that also assigns, where nothing can be written around it
    isPassed:   bool         // In a literal without a type that is an argument, which takes what the argument would
}

// Names how a value is converted.
enum CastStep: u8
{
    Fail               // It cannot be
    Retype             // The representation does not change
    Integer            // Integer to another integer
    IntegerToFloat     // Integer to float
    FloatToInteger     // Float to integer, toward zero
    Float              // Float to another float
    ToBool             // Comparison with zero
    ToBits             // Same bits in another scalar type
    Null               // `null` in a `maybe` type
    ArrayToSlice       // Array to a view of its elements
    ArrayToPointer     // Array to the address of its first element
    SliceToSlice       // Slice to a view of the same bytes, whose elements are smaller
    PairToPointer      // String or slice to the address of its data
    CStringToPair      // Address of bytes that a zero ends to a string or a slice
    ToAddress          // Struct to its address
    FromAddress        // Address of a struct or of an array to what it holds
    ToBase             // Address of a struct to the address of what it lends with `using`
    Elements           // Array to an array whose elements have another type
    Fill               // Value of an element to an array or to a vector that repeats it
    Fields             // Record or struct to another one with the same field names
    Box                // Value to an `any`
    Single             // Value to a struct that holds it in its only field
    ToInterface        // Struct or its address to an interface it implements
    ToClosure          // Function to a closure that captures nothing
    FromInterface      // Interface to the address of what starts its object
    Set                // Value to a struct whose `opSet` takes it
    Cast               // Struct to what its `opCast` gives
}

// Holds the decision taken for a conversion.
struct CastPlan
{
    step:     CastStep         // What to do
    problem:  DiagnosticId     // Why it fails, when it does
    function: u32              // Function that does it, for `Set` and `Cast`
}

func plan(step: CastStep)->CastPlan => {step: step, problem: .SemaErrCannotCast}
func refuse(problem: DiagnosticId = .SemaErrCannotCast)->CastPlan => {step: .Fail, problem: problem}

// Decides how a value becomes one of a strict alias, or stops being one.
//
// Only a value that already has the type behind the alias takes it without a cast.
private func planStrict(program: *Program, value: Operand, target: TypeId, context: CastContext)->CastPlan
{
    let types  = ref program.types
    let plain  = types.plainOf(target)
    var opened = value
    opened.type = types.plainOf(value.type)
    let isProven   = value.flags & .Checked and types.withoutFlags(value.type, .Maybe) == plain
    let isKept     = value.type == opened.type and (value.type == plain or isProven)
    let isNullable = types.get(value.type).strict == types.get(target).strict

    // `maybe P` is `maybe *X` when `P` is a strict name of `*X`, so it takes a `P`.
    let isPresent = TypeTable.acceptsMaybe(types.kindOf(target)) and
                    target == plain and
                    not types.allowsNull(opened.type) and
                    types.withFlags(opened.type, .Maybe) == target

    // A strict name of `string` is still a `string` for who takes one.
    let isText    = target == Native.String and opened.type == Native.String
    let isAllowed = context.role == .Explicit or
                    isKept or
                    isNullable or
                    isPresent or
                    isText or
                    value.type == Native.Null
    return isAllowed ? planCast(program, opened, plain, context) : refuse()
}

// Decides how `value` can become a `target`, without writing anything.
//
// The functions of a struct decide first how it takes a value, and last what it becomes.
func planCast(program: *Program, value: Operand, target: TypeId, context: CastContext)->CastPlan
{
    if value.type == target or context.isAlone or context.bits
    {
        return planBasic(program, value, target, context)
    }

    let from = program.types.storageKind(value.type)
    if program.types.storageKind(target) == .Struct and
       from != .Struct and
       from != .Record and
       from != .Invalid
    {
        // The address of a value of this type stands for the value.
        let isOwn    = TypeTable.isAddress(from) and program.types.get(value.type).element == target
        let function = isOwn ? NoValue : findSet(program, value, program.types.plainOf(target), context)
        if function != NoValue
        {
            return {step: .Set, function: function}
        }
    }

    let decided = planBasic(program, value, target, context)
    if decided.step == .Fail and from == .Struct
    {
        let function = findCast(program, value, target, context)
        if function != NoValue
        {
            return {step: .Cast, function: function}
        }

        // A variable starts with what another struct converts to, when its own function takes that.
        let isStart = context.role == .Initial and program.types.storageKind(target) == .Struct
        let taken   = isStart ? findSet(program, value, program.types.plainOf(target), context) : NoValue
        if taken != NoValue
        {
            return {step: .Set, function: taken}
        }
    }

    return decided
}

// Decides how an address or a function value of an erased parameter stands for one of its bound. Returns
// whether the value or the target names such a parameter in a way that this conversion can read.
//
// Only an explicit cast states that an object is one of the caller, or that a function receives those of it.
private func planErased(program: *Program, value: Operand, target: TypeId, context: CastContext, found: *CastPlan)->bool
{
    let explicit = context.role == .Explicit
    let kind     = program.types.kindOf(value.type)
    var opened   = value
    opened.type = explicit or kind == .Pointer or kind == .BlockPointer ? openErased(program, value.type) : value.type
    let goal = explicit ? openErased(program, target) : target
    if opened.type == value.type and goal == target
    {
        return false
    }

    deref found = planBasic(program, opened, goal, context)
    return true
}

// Returns a type of addresses or of functions where the erased parameters are read as their bounds.
func openErased(program: *Program, type: TypeId)->TypeId
    where ends program.types
{
    let types  = ref program.types
    let record = deref types.get(type)
    if record.kind == .Pointer or record.kind == .BlockPointer
    {
        let strict = types.get(record.element).strict
        return strict != 0 and program.erased.contains(strict) ? types.pointingAt(type, types.plainOf(record.element)) : type
    }

    if record.kind != .Function and record.kind != .Closure
    {
        return type
    }

    var params: Array!{TypeId}
    let result    = openErased(program, record.element)
    var isChanged = result != record.element
    for i in record.count
    {
        let given = types.paramOf(type, i)
        params.add(openErased(program, given) | (types.movesParam(type, i) ? MovedParam : 0))
        isChanged = isChanged or params.back() & ~MovedParam != given
    }

    if not isChanged
    {
        return type
    }

    let plain = types.functionOf(params.toSlice(), result, record.flags & ~(TypeFlags.Named | .Default))
    return record.kind == .Closure ? types.closureOf(plain) : plain
}

// Gives a function that receives the bound of an erased parameter the type of one that receives the argument.
func fitErased(program: *Program, value: Operand, target: TypeId)->Operand
    where ends program.types
{
    let types  = ref program.types
    let from   = deref types.get(value.type)
    let result = deref types.get(target)
    let isCode = from.kind == .Function or from.kind == .Closure and result.kind == .Closure
    if not isCode or
       result.kind != .Function and
       result.kind != .Closure or
       from.count != result.count or
       from.strict != 0 or
       result.strict != 0 or
       hasSameSignature(types, value.type, target)
    {
        return value
    }

    var params: Array!{TypeId}
    for i in from.count
    {
        let given  = types.paramOf(value.type, i)
        let wanted = types.paramOf(target, i)
        let left   = deref types.get(given)
        let right  = deref types.get(wanted)
        var offset = 0_u64
        let isBase = left.kind == .Pointer and
                     right.kind == .Pointer and
                     left.flags == right.flags and
                     findBase(program, right.element, left.element, ref offset) and
                     offset == 0
        params.add((isBase ? wanted : given) | (types.movesParam(value.type, i) ? MovedParam : 0))
    }

    let plain  = types.functionOf(params.toSlice(), from.element, from.flags & ~(TypeFlags.Named | .Default))
    var fitted = value
    fitted.type = from.kind == .Closure ? types.closureOf(plain) : plain
    return fitted
}

// Decides how `value` can become a `target` without the functions of the structs.
private func planBasic(program: *Program, value: Operand, target: TypeId, context: CastContext)->CastPlan
{
    if value.type == target
    {
        return plan(.Retype)
    }

    let types    = ref program.types
    let source   = types.get(value.type)
    let result   = types.get(target)
    let explicit = context.role == .Explicit
    var found: CastPlan
    if program.hasErased and planErased(program, value, target, context, ref found)
    {
        return found
    }

    // An `any` with a type of its own is a value like any other, except in a list of arguments, which keeps it.
    let isOpenAny = context.isOpen and source.kind == .Any and source.strict != 0 and target == Native.Any
    if isOpenAny
    {
        return plan(.Retype)
    }

    let isNamedAny = source.kind == .Any and
                     source.strict != 0 and
                     target == Native.Any and
                     context.role != .Explicit
    if isNamedAny
    {
        return plan(.Box)
    }

    if result.kind == .Any and source.kind != .Any and (source.kind != .Null or context.isOpen)
    {
        return planToAny(program, value, target, context)
    }

    if source.strict != 0 or result.strict != 0
    {
        return planStrict(program, value, target, context)
    }

    if source.kind == .Invalid or result.kind == .Invalid
    {
        return plan(.Retype)
    }

    if source.kind == .Null
    {
        return types.allowsNull(target) ? plan(.Null) : refuse()
    }

    let isAddress = source.kind == .Pointer or source.kind == .BlockPointer
    if isVector(program, target) and not isAddress or isVector(program, value.type)
    {
        return planVector(program, value, target, context)
    }

    if context.bits
    {
        return planBitCast(program, value.type, target)
    }

    // A pointer to a struct or to an array gives what it points at.
    let isOpened = result.kind == .Struct or result.kind == .Record or result.kind == .Array
    if isOpened and
       (source.kind == .Pointer or source.kind == .BlockPointer) and
       source.element == target and
       (not (source.flags & .Maybe) or value.flags & .Checked or value.kind == .Data)
    {
        return plan(.FromAddress)
    }

    // A value that can be null only fits where null is accepted, or where its address is a number.
    let isBoolTest = result.kind == .Bool
    let isNumber   = explicit and TypeTable.isInteger(result.kind) and TypeTable.isAddress(source.kind)
    let isFilled   = result.kind == .Array and
                     source.kind != .Array and
                     result.count != OpenCount and
                     (context.role == .Initial or context.role == .Field)
    let isPassed = context.isOpen and source.kind == .Any and result.kind == .Any
    if types.allowsNull(value.type) and
       not types.allowsNull(target) and
       not (value.flags & .Checked) and
       not isPassed and
       value.kind != .Data and
       value.kind != .Function and
       result.kind != .Array and
       result.kind != .Struct and
       not isBoolTest and
       not isNumber
    {
        return refuse()
    }

    if source.kind == .Enum
    {
        return planFromEnum(program, value, target, context)
    }

    if result.kind == .Enum
    {
        if not explicit
        {
            return refuse()
        }

        let decided = planCast(program, value, result.element, context)
        let isKnown = value.isKnown()
        let layout  = types.enumOf(target)
        return layout.isFlags or layout.isOpen or isKnown or decided.step == .Fail ? decided : refuse()
    }

    switch result.kind
    {
    case .Bool:
        let isNumber = TypeTable.isNumeric(source.kind)
        let canTest  = explicit and types.allowsNull(value.type)
        return isNumber and context.role != .Return or canTest ? plan(.ToBool) : refuse()

    case .Rune, .S8, .S16, .S32, .S64, .U8, .U16, .U32, .U64:
        return planToInteger(program, value, target, explicit)

    case .F32, .F64:
        return planToFloat(program, value, target, context)

    case .String:
        return planToString(program, value.type, explicit)

    case .Slice:
        return planToSlice(program, value, target, context)

    case .Pointer, .BlockPointer:
        return planToPointer(program, value, target, context)

    case .CString:
        return planToCString(program, value, target, context)

    case .Function:
        let isOpaque = (source.kind == .Pointer or source.kind == .BlockPointer) and source.element == Native.Void
        return isOpaque and explicit ? plan(.Retype) : planToFunction(program, value.type, target)

    case .Closure:
        let isAlike = hasSameSignature(types, value.type, target) and (not (source.flags & .Fail) or result.flags & .Fail)
        return not isAlike ? refuse() : plan(source.kind == .Closure ? .Retype : .ToClosure)

    case .Struct, .Record:
        return planToFields(program, value, target, context)

    case .Array:
        if isFilled
        {
            let decided = planCast(program, value, result.element, context)
            return decided.step == .Fail ? refuse() : plan(.Fill)
        }

        // Two arrays that other values index are not the same thing.
        if source.kind != .Array or source.count != result.count or source.index != result.index and not explicit
        {
            return refuse()
        }

        // The arms of `?:` agree on a type that holds every element of both.
        let isWider = explicit and
                      TypeTable.isNumeric(types.kindOf(source.element)) and
                      TypeTable.isNumeric(types.kindOf(result.element))
        return source.element == result.element ? plan(.Retype) : isWider ? plan(.Elements) : refuse()

    case .Interface:
        return planToInterface(program, value, target, context)

    case .Any:
        let isKept = source.kind == .Any and (result.flags & .Const or context.isOpen or not (source.flags & .Const))
        return isKept ? plan(.Retype) : refuse(source.kind == .Any ? .SemaErrCannotCastConst : .SemaErrCannotCast)

    default:
        return refuse()
    }
}

// Any value becomes dynamic. One that gives access to read-only elements only fits a `const any`.
private func planToAny(program: *Program, value: Operand, target: TypeId, context: CastContext)->CastPlan
{
    let source = program.types.get(value.type)
    let result = program.types.get(target)
    if result.strict != 0 and context.role != .Explicit or source.kind == .Invalid or source.kind == .Void
    {
        return refuse()
    }

    let isInfo  = isInfoPointer(program, value.type)
    let isConst = source.flags & .Const != .Zero and not context.isOpen and not isInfo
    return isConst and not (result.flags & .Const) ? refuse(.SemaErrCannotCastConst) : plan(.Box)
}

// Returns whether two structs have the same types at the same places, whatever the names of their fields.
//
// Each one can do its own things with a value that has a lifetime.
private func hasSameFields(program: *Program, first, second: TypeId)->bool
{
    let types = ref program.types
    let left  = types.structOf(first)
    let right = types.structOf(second)
    if left.fieldCount != right.fieldCount or
       left.fieldCount == 0 or
       types.sizeOf(first) != types.sizeOf(second) or
       lifetimeOf(program, first) != .Zero or
       lifetimeOf(program, second) != .Zero
    {
        return false
    }

    for i in left.fieldCount
    {
        let from = ref types.fields[left.firstField + i]
        let into = ref types.fields[right.firstField + i]
        if from.type != into.type or from.offset != into.offset
        {
            return false
        }
    }

    return true
}

// A record becomes any struct or record with the same names, and a struct becomes a record. A struct becomes another
// struct when it is asked.
private func planToFields(program: *Program, value: Operand, target: TypeId, context: CastContext)->CastPlan
{
    let types  = ref program.types
    let source = types.get(value.type)
    let result = types.get(target)
    if (source.flags | result.flags) & .Union
    {
        return refuse()
    }

    // Two names are two meanings: the same numbers in another struct have to be asked for.
    if source.kind == .Struct and result.kind == .Struct and hasSameFields(program, value.type, target)
    {
        return context.role == .Explicit or types.plainOf(value.type) == types.plainOf(target) ? plan(.Retype) : refuse()
    }

    let isCast = source.kind == .Struct and result.kind == .Struct and context.role == .Explicit
    let isOpen = source.kind == .Record or result.kind == .Record or isCast
    if result.kind == .Struct and source.kind != .Struct and source.kind != .Record
    {
        // A pointer is never taken for a value here: it would hide a missing `deref`.
        let layout = types.structOf(target)
        if layout.fieldCount != 1 or
           context.role == .Argument or
           TypeTable.isAddress(source.kind) and
           source.element == target
        {
            return refuse()
        }

        let field = types.fields[layout.firstField].type
        return planCast(program, value, field, {role: .Field}).step == .Fail ? refuse() : plan(.Single)
    }

    if not isOpen or cast(bool, (source.flags | result.flags) & .Tuple)
    {
        return refuse()
    }

    let first  = types.structOf(value.type)
    let second = types.structOf(target)
    if first.fieldCount != second.fieldCount
    {
        return refuse()
    }

    for i in second.fieldCount
    {
        let field = ref types.fields[second.firstField + i]
        let from  = findField(types, first, field.name)
        if from == NoValue or isCast and from != first.firstField + i
        {
            return refuse()
        }

        // What a variable holds is copied as it is.
        let piece  = Operand.value(types.fields[from].type, 0)
        let isKept = value.kind == .Place and
                     not (value.flags & .Temporary) and
                     source.kind == .Record and
                     result.kind == .Struct
        if isKept and piece.type != field.type
        {
            return refuse()
        }

        if planCast(program, piece, field.type, {role: .Field}).step == .Fail
        {
            return refuse()
        }
    }

    return plan(.Fields)
}

private func isIntegerLike(kind: TypeKind)->bool
{
    return TypeTable.isInteger(kind) or
           kind == .Rune or
           kind == .CharacterLiteral or
           kind == .IntegerLiteral
}

private func planBitCast(program: *Program, source, target: TypeId)->CastPlan
{
    let from   = program.types.storageKind(source)
    let result = program.types.storageKind(target)
    if not TypeTable.isNumeric(from) or not TypeTable.isNumeric(result)
    {
        return refuse(.SemaErrBitCastInvalidType)
    }

    if isIntegerLike(from) and isIntegerLike(result)
    {
        return plan(.ToBits)
    }

    let isSameWidth = TypeTable.isLiteral(from) or bitWidth(from) == bitWidth(result)
    return isSameWidth ? plan(.ToBits) : refuse(.SemaErrBitCastSize)
}

private func planFromEnum(program: *Program, value: Operand, target: TypeId, context: CastContext)->CastPlan
{
    let layout = program.types.enumOf(value.type)
    let result = program.types.kindOf(target)
    if result == .Bool and
       context.role != .Return and
       (layout.isFlags or context.role == .Explicit and layout.underlying == Native.Bool)
    {
        return plan(layout.isFlags ? .ToBool : .Retype)
    }

    if context.role != .Explicit or result == .Bool
    {
        return refuse()
    }

    var stored = value
    stored.type = layout.underlying
    return planCast(program, stored, target, context)
}

private func planToInteger(program: *Program, value: Operand, target: TypeId, explicit: bool)->CastPlan
{
    let source = program.types.kindOf(value.type)
    if source == .Bool
    {
        return explicit ? plan(.Integer) : refuse()
    }

    if isLoose(value)
    {
        return plan(.Integer)
    }

    if isIntegerLike(source)
    {
        // The value of a constant decides, not the width of its type.
        let narrows = program.types.bitsOf(target) < program.types.bitsOf(value.type)
        return explicit or value.isKnown() or not narrows ? plan(.Integer) : refuse()
    }

    if not explicit
    {
        return refuse()
    }

    if TypeTable.isFloat(source) or source == .FloatLiteral
    {
        return plan(.FloatToInteger)
    }

    if TypeTable.isAddress(source)
    {
        return program.types.sizeOf(target) < 8 ? refuse(.SemaErrCannotCastPointerNarrowing) : plan(.Retype)
    }

    return refuse()
}

private func planToFloat(program: *Program, value: Operand, target: TypeId, context: CastContext)->CastPlan
{
    let source   = program.types.kindOf(value.type)
    let explicit = context.role == .Explicit
    if source == .Bool
    {
        return explicit ? plan(.IntegerToFloat) : refuse()
    }

    if isIntegerLike(source)
    {
        let isInteger = TypeTable.isInteger(source) or source == .IntegerLiteral
        let isExact   = target == Native.F64 or
                        source == .IntegerLiteral or
                        program.types.bitsOf(value.type) <= 32
        return explicit or isInteger and isExact ? plan(.IntegerToFloat) : refuse()
    }

    if TypeTable.isFloat(source) or source == .FloatLiteral
    {
        let narrows = source == .F64 and target == Native.F32
        return explicit or not narrows or context.role == .Argument or context.isPassed ? plan(.Float) : refuse()
    }

    return refuse()
}

private func planToString(program: *Program, source: TypeId, explicit: bool)->CastPlan
{
    let record = program.types.get(source)
    if record.kind == .String
    {
        return plan(.Retype)
    }

    if record.kind == .CString
    {
        return explicit ? plan(.CStringToPair) : refuse()
    }

    if record.element == Native.U8
    {
        if record.kind == .Slice and explicit
        {
            return plan(.Retype)
        }

        if record.kind == .Array
        {
            return plan(.ArrayToSlice)
        }
    }

    return refuse()
}

// Returns whether `target` is `source` with null as one more value.
private func addsNull(program: *Program, source, target: TypeId)->bool
{
    return target != Native.Invalid and
           program.types.get(target).flags & .Maybe and
           program.types.withoutFlags(target, .Maybe) == source
}

// Returns the bytes of a value of `element`, whose fields nothing can have asked for yet.
private func elementSize(program: *Program, element: TypeId)->u64
{
    if program.types.kindOf(element) == .Struct and program.types.structOf(element).state != .Running
    {
        completeType(program, element)
    }

    return program.types.sizeOf(element)
}

// A slice that is only read can show values that are never null as values that can be.
private func planToSlice(program: *Program, value: Operand, target: TypeId, context: CastContext)->CastPlan
{
    let isWidened    = addsNull(program, program.types.get(value.type).element, program.types.get(target).element)
    let source       = program.types.get(value.type)
    let result       = program.types.get(target)
    let explicit     = context.role == .Explicit
    let isWritable   = not (result.flags & .Const) and not context.unconst
    let isSameLayout = program.types.leafOf(value.type) == result.element or
                       source.element == result.element or
                       explicit or
                       not isWritable and
                       isWidened
    switch source.kind
    {
    case .String:
        return result.element == Native.U8 and not isWritable ? plan(.Retype) : refuse()

    case .Pointer, .BlockPointer:

        // The address of something unknown is said to be the one of a slice.
        if source.element != Native.Void or
           not explicit or
           source.flags & .Maybe and
           not (value.flags & .Checked) and
           not (result.flags & .Maybe)
        {
            return refuse()
        }

        return source.flags & .Const and isWritable ? refuse(.SemaErrCannotCastConst) : plan(.FromAddress)

    case .Slice:
        if source.flags & .Const and isWritable
        {
            return refuse(.SemaErrCannotCastConst)
        }

        if not isSameLayout or source.element == result.element or not explicit
        {
            return isSameLayout ? plan(.Retype) : refuse()
        }

        // The view shows the same bytes, as the one of an array does. Larger elements could leave some of them out, or read more.
        let from = elementSize(program, source.element)
        let into = elementSize(program, result.element)
        if from == into
        {
            return plan(.Retype)
        }

        return into != 0 and from != 0 and from % into == 0 ? plan(.SliceToSlice) : refuse()

    case .Array:
        if not isSameLayout
        {
            return refuse()
        }

        if isWritable and (source.flags & .Const or not value.hasWritableElements())
        {
            return refuse(.SemaErrCannotCastConst)
        }

        let size = program.types.sizeOf(result.element)
        if size == 0
        {
            // Values without bytes are counted as they are.
            return source.element == result.element ? plan(.ArrayToSlice) : refuse()
        }

        return source.size % size == 0 ? plan(.ArrayToSlice) : refuse()

    case .CString:
        if not explicit or result.element != Native.U8
        {
            return refuse()
        }

        return source.flags & .Const and isWritable ? refuse(.SemaErrCannotCastConst) : plan(.CStringToPair)

    default:
        return refuse()
    }
}

// A pointer to bytes and an array of bytes become a `cstring`, which their content is trusted to be.
private func planToCString(program: *const Program, value: Operand, target: TypeId, context: CastContext)->CastPlan
{
    let source     = program.types.get(value.type)
    let result     = program.types.get(target)
    let isWritable = not (result.flags & .Const) and not context.unconst
    if source.element != Native.U8
    {
        return refuse()
    }

    switch source.kind
    {
    case .Pointer, .BlockPointer, .CString:
        return source.flags & .Const and isWritable ? refuse(.SemaErrCannotCastConst) : plan(.Retype)

    case .Array:
        let isReadOnly = source.flags & .Const or not value.hasWritableElements()
        return isReadOnly and isWritable ? refuse(.SemaErrCannotCastConst) : plan(.ArrayToPointer)

    default:
        return refuse()
    }
}

private func planToPointer(program: *Program, value: Operand, target: TypeId, context: CastContext)->CastPlan
{
    // The bases of a struct are known once its fields are. Nothing else can have asked for them yet.
    let pointee = program.types.get(value.type).element
    if program.types.kindOf(pointee) == .Struct and program.types.structOf(pointee).state != .Running
    {
        completeType(program, pointee)
    }

    let source     = program.types.get(value.type)
    let result     = program.types.get(target)
    let explicit   = context.role == .Explicit
    let isWritable = not (result.flags & .Const) and not context.unconst
    if source.kind == .Pointer or source.kind == .BlockPointer
    {
        let isView   = result.element == Native.Void or source.element == Native.Void
        let isLocked = source.flags & .Const and not (value.flags & .Unlocked)
        let pointed  = program.types.get(source.element)
        let isFirst  = pointed.kind == .Array and
                       (pointed.element == result.element or program.types.leafOf(source.element) == result.element)
        let isAsWide = source.kind == .BlockPointer or result.kind == .Pointer or explicit
        let isAlike  = source.element == result.element or
                       isAsWide and
                       pointsAlike(program, source.element, result.element) or
                       context.isNative and
                       pointsAsNative(program, source.element, result.element)
        if not isView and not isFirst and not isAlike and result.kind == .Pointer
        {
            var offset = 0_u64
            if findBase(program, source.element, result.element, ref offset)
            {
                return isLocked and isWritable ? refuse(.SemaErrCannotCastConst) : plan(.ToBase)
            }
        }

        if not isView and not isFirst and not isAlike and not explicit
        {
            return refuse()
        }

        if explicit and not isView and source.element != result.element
        {
            let isBothStructs = pointed.kind == .Struct and program.types.kindOf(result.element) == .Struct
            if isBothStructs
            {
                // A pointer to one struct is asked where the whole starts.
                let isSearch = source.kind == .Pointer and
                               result.kind == .Pointer and
                               not isDynamicPointer(program, value.type)
                return refuse(isSearch ? .SemaErrDowncastDynamic : .SemaErrCastUnrelatedStructs)
            }
        }

        // The elements of an array tell by themselves that they are read-only.
        let isArray = program.types.get(result.element).flags & .Const
        return isLocked and isWritable and not isArray ? refuse(.SemaErrCannotCastConst) : plan(.Retype)
    }

    if source.kind == .Interface
    {
        let base   = program.types.interfaceOf(value.type).base
        var offset = 0_u64
        if base == Native.Invalid or base != result.element and not findBase(program, base, result.element, ref offset)
        {
            return refuse()
        }

        return source.flags & .Const and isWritable ? refuse(.SemaErrCannotCastConst) : plan(.FromInterface)
    }

    if source.kind == .Array
    {
        let isAlike = source.element == result.element or program.types.leafOf(value.type) == result.element
        if not explicit and not isAlike and result.element != Native.Void
        {
            return refuse()
        }

        let isReadOnly = source.flags & .Const or not value.hasWritableElements()
        return isReadOnly and isWritable ? refuse(.SemaErrCannotCastConst) : plan(.ArrayToPointer)
    }

    if source.kind == .Struct and (result.element == value.type or result.element == Native.Void)
    {
        return isWritable and not (value.flags & .Mutable) ? refuse(.SemaErrCannotCastConst) : plan(.ToAddress)
    }

    if not explicit
    {
        return refuse()
    }

    if source.kind == .String
    {
        let isBytes = result.element == Native.U8 or result.element == Native.Void
        return isBytes and not isWritable ? plan(.PairToPointer) : refuse()
    }

    if source.kind == .Function
    {
        return result.element == Native.Void ? plan(.Retype) : refuse()
    }

    // Zero is the address of nothing.
    let isNull = value.kind == .Constant and value.bits == 0 and not program.types.allowsNull(target)
    return isIntegerLike(source.kind) and not isNull ? plan(.Integer) : refuse()
}

// Returns whether two pointed types are the same, but for the kind of the pointers they hold.
//
// Tells whether a pointer can point to what holds another pointer, of type `source`, as if it held a `target`.
//
// Whether the inner one accepts null does not count. It can become read-only, and never writable.
func pointsAlike(program: *Program, source, target: TypeId)->bool
{
    let left      = program.types.get(source)
    let right     = program.types.get(target)
    let isPointer = left.kind == .Pointer or left.kind == .BlockPointer
    if not isPointer or
       right.kind != .Pointer and
       right.kind != .BlockPointer or
       left.flags & .Const and
       not (right.flags & .Const)
    {
        return false
    }

    if left.element == right.element or left.element == Native.Void or right.element == Native.Void
    {
        return true
    }

    return (left.kind == right.kind or left.kind == .BlockPointer) and pointsAlike(program, left.element, right.element)
}

// Returns whether another language sees the same thing behind two pointers: it does not tell which ones can be null,
// nor which ones start a block, and can only be promised more.
private func pointsAsNative(program: *Program, source, target: TypeId)->bool
{
    let left  = program.types.get(source)
    let right = program.types.get(target)
    if left.kind != .Pointer and left.kind != .BlockPointer or right.kind != .Pointer and right.kind != .BlockPointer
    {
        return false
    }

    return not (left.flags & .Const and not (right.flags & .Const)) and
           (left.element == right.element or pointsAsNative(program, left.element, right.element))
}

// The structs that lend each other with `using` that are looked at, one in the other.
const MaxBaseDepth = 16

// Finds where a struct holds a `base` lent with `using`, directly or through another one.
func findBase(program: *const Program, type, base: TypeId, offset: *u64, depth = 0)->bool
{
    if program.types.kindOf(type) != .Struct or
       program.types.kindOf(base) != .Struct or
       depth > MaxBaseDepth
    {
        return false
    }

    let layout = program.types.structOf(type)
    if not layout.isLending
    {
        return false
    }

    for i in layout.firstField until layout.firstField + layout.fieldCount
    {
        let field = ref program.types.fields[i]
        if not field.isUsing
        {
            continue
        }

        if field.type == base
        {
            deref offset = field.offset
            return true
        }

        var inner = 0_u64
        if findBase(program, field.type, base, ref inner, depth + 1)
        {
            deref offset = field.offset + inner
            return true
        }
    }

    return false
}

private func planToFunction(program: *Program, source, target: TypeId)->CastPlan
{
    let types  = ref program.types
    let from   = types.get(source)
    let result = types.get(target)
    return from.kind != .Function or
           from.flags & .Fail and
           not (result.flags & .Fail) or
           not hasSameSignature(types, source, target)
           ? refuse()
           : plan(.Retype)
}

// Returns whether two function types have the same parameters and result, whatever the names of the
// parameters are and whether a call can fail.
func hasSameSignature(types: *const TypeTable, left, right: TypeId)->bool
{
    // A name inside the type of a parameter changes nothing either.
    func isAlike(types: *const TypeTable, left, right: TypeId)->bool
    {
        let a = types.get(left)
        let b = types.get(right)
        return left == right or
               a.kind == b.kind and
               (a.kind == .Function or a.kind == .Closure) and
               (a.flags ^ b.flags) & (TypeFlags.Maybe | .Fail) == .Zero and
               hasSameSignature(types, left, right)
    }

    let from     = types.get(left)
    let result   = types.get(right)
    let isFirst  = from.kind == .Function or from.kind == .Closure
    let isSecond = result.kind == .Function or result.kind == .Closure
    if not isFirst or
       not isSecond or
       from.strict != result.strict or
       (from.flags ^ result.flags) & (TypeFlags.Native | .Windows) != .Zero or
       from.count != result.count or
       not isAlike(types, from.element, result.element)
    {
        return false
    }

    for i in from.count
    {
        if types.movesParam(left, i) != types.movesParam(right, i) or not isAlike(types, types.paramOf(left, i), types.paramOf(right, i))
        {
            return false
        }
    }

    return true
}

// Returns whether `value` is accepted for a `target`, its constant value included.
func accepts(program: *Program, value: Operand, target: TypeId, context: CastContext)->bool
{
    // Only pointers to a struct can have been seen so far. What it lends then decides, as in [[convert]].
    let source = deref program.types.get(value.type)
    if TypeTable.isAddress(source.kind) and
       program.types.kindOf(source.element) == .Struct and
       program.types.structOf(source.element).state == .Waiting
    {
        completeType(program, source.element)
    }

    let decided = planCast(program, value, target, context)
    if decided.step == .Integer and value.kind == .Constant and not context.wraps
    {
        return program.wideOf(value).fits(integerTarget(program, target))
    }

    return decided.step != .Fail
}

// Returns the integer kind that stores a scalar type.
private func integerTarget(program: *Program, target: TypeId)->TypeKind
{
    let kind = program.types.storageKind(target)
    return kind == .Rune ? .U32 : TypeTable.isInteger(kind) ? kind : .U64
}

// Converts `value` to `target`, and reports it at `node` when that is not possible.
func convert(body: *Body, value: Operand, target: TypeId, node: NodeId, context: CastContext = {})->Operand
{
    if value.isError() or target == Native.Invalid
    {
        return Operand.error()
    }

    if (value.kind == .Type or value.kind == .Generic) and acceptsInfo(body.program, target)
    {
        let info = valueOfType(body, value)
        return info.isValue() ? convert(body, info, target, node, context) : rejectNonValue(body, value, node)
    }

    if not value.isValue()
    {
        return rejectNonValue(body, value, node)
    }

    if value.type == target
    {
        return value
    }

    let source = body.typeOf(value.type)
    if TypeTable.isAddress(source.kind)
    {
        // A pointer to a struct can be used as a pointer to what the struct lends.
        completeType(body.program, body.typeOf(value.type).element)
    }

    if value.flags & .Moved and value.kind == .Place
    {
        // Only the conversion takes it.
        return TypeTable.isAddress(body.kindOf(target))
               ? body.reject(.SemaErrMoveArgParamNotMove, node)
               : convert(body, settleMove(body, value, node), target, node, context)
    }

    var decided = planCast(body.program, value, target, context)
    if decided.step == .Box and
       body.tree().kindOf(node) == .ArrayLiteral and
       not context.isOpen and
       not (body.typeOf(target).flags & .Const)
    {
        // The literal itself cannot be written.
        decided = refuse(.SemaErrCannotCastConst)
    }

    if decided.step == .Fail
    {
        return reportCast(body, decided.problem, value, target, node, context)
    }

    let goal = body.typeOf(target)
    if source.kind == .BlockPointer and
       goal.kind == .Pointer and
       goal.element != Native.Void and
       pointsAlike(body.program, value.type, target)
    {
        // The address of one object is trusted by all that receives it. The one of a place that is there, as in `ref state`, is a good one.
        let isPlace = body.tree().kindOf(node) == .UnaryExpr and body.operatorOf(node) == .KwdRef
        if not isPlace
        {
            markRaw(body, .Index, node, value.kind == .Value ? value.first : NoValue)
        }
    }

    if context.bits and body.builder.isStrict and forgesValue(body.program, value, target)
    {
        markRaw(body, .Forged, node)
    }

    if decided.step == .Set or decided.step == .Cast
    {
        return convertSpecial(body, value, target, decided, node)
    }

    if decided.step == .Box
    {
        return boxValue(body, value, target, node, context.isOpen)
    }

    // An enum is converted through the type that stores it.
    var stored = value
    let from   = body.typeOf(value.type)
    if from.kind == .Enum and decided.step != .Retype
    {
        stored.type = from.element
    }

    if decided.step == .Retype and not acceptsFields(body, value.type, target, node)
    {
        return Operand.error()
    }

    if decided.step == .Retype and
       TypeTable.isAddress(from.kind) and
       TypeTable.isInteger(body.program.types.storageKind(target))
    {
        body.builder.target.readsDigits = true
    }

    if decided.step == .Retype and
       value.kind == .Value and
       TypeTable.isAddress(from.kind) and
       isNumber(body.program, target)
    {
        body.builder.marks.encoded.add(value.first)
        if body.builder.isStrict
        {
            body.builder.marks.digits.add(cast(u32, body.builder.target.code.count))
        }
    }

    if decided.step == .FromAddress
    {
        var place = value
        if body.typeOf(value.type).element == Native.Void
        {
            place      = requireValue(body, value, node)
            place.type = body.program.types.pointerTo(target, body.typeOf(value.type).flags)
        }

        return pointedBy(body, place, node)
    }

    if decided.step == .ToInterface
    {
        // An object that owns something ends with the statement, and the analysis of the views tells when it is kept.
        return makeInterfaceOf(body, value, target, node)
    }

    if decided.step == .FromInterface
    {
        let base   = baseOfInterface(body, value)
        let result = body.program.types.withFlags(base.type, body.typeOf(target).flags)
        return result == target ? Operand.value(target, base.first) : convert(body, base, target, node, context)
    }

    if decided.step == .ToClosure
    {
        return closureFrom(body, value, target)
    }

    if decided.step == .Fill and isVector(body.program, target)
    {
        return fillVector(body, value, target, node, context)
    }

    if decided.step == .Fill
    {
        return fillArray(body, value, target, node, context)
    }

    if decided.step == .Elements
    {
        return convertElements(body, value, target, node, context.wraps)
    }

    if decided.step == .Fields
    {
        return convertFields(body, value, target, node)
    }

    if decided.step == .Single
    {
        return wrapValue(body, value, target, node)
    }

    if stored.kind == .Constant
    {
        return convertConstant(body, stored, target, decided.step, node, context)
    }

    return convertValue(body, stored, target, decided.step, context)
}

// Reports that an expression names something that is not a value.
func rejectNonValue(body: *Body, value: Operand, node: NodeId)->Operand
{
    if value.isError()
    {
        return value
    }

    switch value.kind
    {
    case .Type:
        return body.reject(.SemaErrNotValueExpr, node, {"sym", body.program.typeName(value.type)}, {"a-sym-fam", describeType(body.program, value.type)})

    case .Generic:
        let name = body.program.names.get(body.program.symbols[value.first].name)
        return body.reject(.SemaErrGenericStructNeedsArgs, node, {"sym", name})

    case .Scope:
        let name = body.program.names.get(body.program.symbols[value.first].name)
        return body.reject(.SemaErrNotValueExpr, node, {"sym", name}, {"a-sym-fam", "a namespace"})

    case .Functions:
        let name = body.program.names.get(body.program.symbols[value.first].name)
        return body.reject(.SemaErrNotValueExpr, node, {"sym", name}, {"a-sym-fam", "a function"}, {"value", name})

    default:
        return body.reject(.SemaErrNotValueExpr, node)
    }
}

// Tells which field keeps a struct from becoming another one. Returns false when none does.
private func reportFields(body: *Body, source, target: TypeId, node: NodeId, context: CastContext)->bool
{
    let program = body.program
    let types   = ref program.types
    let from    = types.structOf(source)
    let into    = types.structOf(target)
    let first   = program.typeName(source)
    let second  = program.typeName(target)
    let index   = Format.toString("%", context.index)
    let callee  = program.names.get(context.callee)
    if from.fieldCount != into.fieldCount
    {
        let count = Format.toString("%", from.fieldCount)
        let value = Format.toString("%", into.fieldCount)
        if context.role == .Argument
        {
            body.report(.SemaErrStructCastFieldCount, node, {"type", first}, {"requested-type", second}, {"count", count}, {"value", value}, {"index", index}, {"sym", callee})
        }
        else
        {
            body.report(.SemaErrStructCastFieldCount, node, {"type", first}, {"requested-type", second}, {"count", count}, {"value", value})
        }

        return true
    }

    for i in from.fieldCount
    {
        let field = ref types.fields[into.firstField + i]
        let named = types.kindOf(source) == .Record or types.kindOf(target) == .Record ? findField(types, from, field.name) : from.firstField + i
        if named == NoValue
        {
            return false
        }

        let given = types.fields[named].type
        if given == field.type
        {
            continue
        }

        let name   = program.names.get(field.name)
        let wanted = program.typeName(field.type)
        let type   = program.typeName(given)
        if context.role == .Argument
        {
            body.report(.SemaErrStructCastFieldType, node, {"type", first}, {"requested-type", second}, {"value", name}, {"opt-type", type}, {"field-type", wanted}, {"index", index}, {"sym", callee})
        }
        else
        {
            body.report(.SemaErrStructCastFieldType, node, {"type", first}, {"requested-type", second}, {"value", name}, {"opt-type", type}, {"field-type", wanted})
        }

        return true
    }

    return false
}

// Returns whether a value is an address, or holds one, that cannot be null.
private func isNeverNull(program: *const Program, type: TypeId)->bool
{
    let kind = program.types.kindOf(type)
    return not program.types.allowsNull(type) and
           kind != .Variadic and
           (TypeTable.isAddress(kind) or kind == .Closure or TypeTable.isPair(kind))
}

// Lists the dimensions of an array that are written together.
private func dimensionsOf(types: *const TypeTable, type: TypeId, sizes: *Array!{u64})
{
    var record = types.get(type)
    sizes.add(record.count)
    while record.flags & .Joined
    {
        record = types.get(record.element)
        sizes.add(record.count)
    }
}

// Tells what keeps an array from becoming another one. Returns false when it is something else than their shape or
// the type of their elements.
private func reportArrays(body: *Body, value: Operand, target: TypeId, node: NodeId, context: CastContext)->bool
{
    let program = body.program
    let types   = ref program.types
    let record  = deref types.get(value.type)
    if (record.flags | types.get(target).flags) & .Simd or
       record.flags & .Unnamed or
       record.index != types.get(target).index
    {
        return false
    }

    var from, into: Array!{u64}
    dimensionsOf(types, value.type, ref from)
    dimensionsOf(types, target, ref into)
    let index = Format.toString("%", context.index)
    let sym   = context.role == .Argument ? program.names.get(context.callee) : ""
    let what  = Argument{sym.count != 0 ? "index" : "", index}     // A name that no template has is left out
    let whose = Argument{sym.count != 0 ? "sym" : "", sym}
    let left  = Argument{"type", program.typeName(value.type)}
    let right = Argument{"requested-type", program.typeName(target)}
    if from.count != into.count
    {
        let count  = Format.toString("%", from.count)
        let wanted = Format.toString("%", into.count)
        body.report(.SemaErrArrayCastNumDims, node, what, whose, left, right, {"count", count}, {"value", wanted})
        return true
    }

    for size, i in from where size != into[i]
    {
        let count  = Format.toString("%", size)
        let wanted = Format.toString("%", into[i])
        body.report(.SemaErrArrayCastDimMismatch, node, what, whose, left, right, {"left", count}, {"right", wanted})
        return true
    }

    let isRead = value.kind == .Data or value.kind == .Constant
    body.report(isRead ? .SemaErrArrayCastExpectedAggregateConstant : .SemaErrArrayCastRequiresConstFolding, node, what, whose, left, right)
    return true
}

// Returns the name of the type of a value for a message. The numbers of a tuple or of a record that is written
// there have no type yet.
private func givenName(body: *Body, value: Operand, node: NodeId)->String
{
    let program = body.program
    if value.kind == .Function and program.types.kindOf(value.type) == .Function
    {
        return signatureOf(program, program.owners[value.first])
    }

    let count = body.openFields.count
    if node == 0 or
       insideParens(body.tree(), node) != body.openRecord or
       program.types.kindOf(value.type) != .Record or
       program.types.get(value.type).count * 2 != count
    {
        return program.typeName(value.type)
    }

    let isTuple = cast(bool, program.types.get(value.type).flags & .Tuple)
    var result  = String.from(isTuple ? "(" : "{")
    for i in count / 2
    {
        result.append(i == 0 ? "" : ", ")
        if not isTuple
        {
            result.append(program.names.get(body.openFields[i * 2]))
            result.append(": ")
        }

        result.append(program.typeName(body.openFields[i * 2 + 1]))
    }

    result.append(isTuple ? ")" : "}")
    return result
}

// Returns the name of the type of a constant, which shows that its elements cannot be written.
private func readOnlyName(program: *Program, type: TypeId)->String
{
    let kind = program.types.kindOf(type)
    return kind == .Array
           ? program.typeName(program.types.withFlags(type, .Const))
           : kind == .Struct ? Format.toString("const %", program.typeName(type)) : program.typeName(type)
}

func reportCast(body: *Body, problem: DiagnosticId, value: Operand, target: TypeId, node: NodeId, context: CastContext)->Operand
{
    let program = body.program
    let result  = program.typeName(target)
    var source  = givenName(body, value, node)
    if problem == .SemaErrCannotCastConst and
       context.role != .Argument and
       (value.isKnown() or program.types.kindOf(target) == .Interface)
    {
        // Nothing in the type of a constant tells that it is read-only.
        source = readOnlyName(program, value.type)
    }

    if program.hasErased and context.role != .Explicit and openErased(program, target) != target
    {
        return body.reject(.SemaErrErasedParamForged, node, {"type", source}, {"requested-type", result})
    }

    if problem == .SemaErrDowncastDynamic
    {
        let tree = body.tree()
        let what = tree.kindOf(node) == .CastExpr ? tree.child(node, Slot.CastExpr.Value) : node
        return body.acceptsFailure or body.propagates
               ? body.reject(problem, what, {"type", program.typeName(body.typeOf(value.type).element)})
               : body.reject(.SemaErrFallibleCastRequiresHandler, node)
    }

    if problem == .SemaErrCannotCast and
       target == Native.Bool and
       context.role == .Explicit and
       isNeverNull(program, value.type)
    {
        return conditionOf(body, value, node)
    }

    let given = program.types.kindOf(value.type)
    if problem == .SemaErrCannotCast and
       given == .Array and
       program.types.kindOf(target) == .Array and
       reportArrays(body, value, target, node, context)
    {
        return Operand.error()
    }

    let goalKind  = program.types.kindOf(target)
    let isStructs = given == .Struct and goalKind == .Record or (given == .Struct or given == .Record) and goalKind == .Struct
    if problem == .SemaErrCannotCast and
       isStructs and
       reportFields(body, value.type, target, node, context)
    {
        return Operand.error()
    }

    var wanted = #move result
    if source.toString() == wanted.toString() and value.type != target
    {
        // Two types with the same short name are told apart by where they are declared.
        source = fullTypeName(program, value.type)
        wanted = fullTypeName(program, target)
    }

    let isNative = program.types.get(value.type).flags & .Native != .Zero
    let isWanted = program.types.get(target).flags & .Native != .Zero
    if given == .Function and goalKind == .Function and isNative != isWanted
    {
        // Nothing else in the name of a function type tells how it is called.
        source.insert(0, isNative ? "#[Swag.CallingConvention(.C)] " : "")
        wanted.insert(0, isWanted ? "#[Swag.CallingConvention(.C)] " : "")
    }

    let name   = program.names.get(context.name)
    let callee = program.names.get(context.callee)
    if problem == .SemaErrBitCastSize
    {
        let left  = Format.toString("%", program.types.bitsOf(value.type))
        let right = Format.toString("%", program.types.bitsOf(target))
        return body.reject(problem, node, {"type", source}, {"requested-type", wanted}, {"left", left}, {"right", right})
    }

    switch context.role
    {
    case .Initial where name.count != 0:
        body.report(problem, node, {"type", source}, {"requested-type", wanted}, {"init-sym", name})

    case .Return where callee.count != 0:
        body.report(problem, node, {"type", source}, {"requested-type", wanted}, {"return-fn", callee})

    case .Field:
        body.report(problem, node, {"type", source}, {"requested-type", wanted}, {"value", name}, {"decl-sym", callee})

    case .Argument:
        let index = Format.toString("%", context.index)
        if context.isMoved and problem == .SemaErrCannotCast
        {
            wanted.insert(0, "#move ")
        }

        if name.count == 0 and problem == .SemaErrCannotCast
        {
            let what = Format.toString("has type '%', but the parameter needs '%'", source, wanted)
            body.report(problem, node, {"index", index}, {"sym", callee}, {"what", what})
        }
        else
        {
            body.report(problem, node, {"type", source}, {"requested-type", wanted}, {"index", index}, {"sym", callee}, {"param", name})
        }

    default:
        body.report(problem, node, {"type", source}, {"requested-type", wanted})
    }

    if problem == .SemaErrCannotCastPointerNarrowing and program.types.kindOf(target) == .Enum
    {
        program.explain(.SemaNoteEnumUnderlyingCast, {"opt-type", program.typeName(program.types.get(target).element)})
    }

    let isHeld = value.flags & .Let and value.local != 0 and not (program.types.get(value.type).flags & .Const)
    if problem == .SemaErrCannotCastConst and isHeld
    {
        let local = ref body.locals[value.local - 1]
        if local.token != NoToken
        {
            let note = local.isFixed ? DiagnosticId.SemaNoteCaptureReadOnly : .SemaNoteLetVariableDeclaredHere
            program.reportToken(local.source, note, local.token, {"sym", program.names.get(local.name)})
        }
    }

    // An explicit cast is worth suggesting only when it would work.
    var retry = context
    retry.role = .Explicit
    if problem == .SemaErrCannotCast and
       context.role != .Explicit and
       (context.role != .Argument or given == .Struct and goalKind == .Struct) and
       not context.isComputed and
       planCast(program, value, target, retry).step != .Fail
    {
        body.report(.SemaNoteCastExplicit, node)
    }

    return Operand.error()
}

private func convertConstant(body: *Body, value: Operand, target: TypeId, step: CastStep, node: NodeId, context: CastContext)->Operand
{
    let source = body.program.types.storageKind(value.type)
    var result = Operand.constant(target, value.bits)
    if step != .Integer and body.program.types.kindOf(target) == .Enum and not context.bits
    {
        // The value itself is converted first, then looked for.
        let plain = convert(body, value, body.typeOf(target).element, node, context)
        if plain.isError() or isMember(body.program, target, plain.bits)
        {
            result.kind = plain.kind
            result.bits = plain.bits
            return result
        }

        return reportCast(body, .SemaErrCannotCast, value, target, node, context)
    }

    switch step
    {
    case .Integer:
        return convertConstantInteger(body, value, target, node, context)

    case .IntegerToFloat:
        return roundTo(target, body.program.wideOf(value).toFloat())

    case .Float:
        return roundTo(target, value.toFloat())

    case .FloatToInteger:
        let number = value.toFloat()
        let limit  = 18446744073709551616.0_f64
        let size   = Math.abs(number)
        if number != number or size >= limit
        {
            return rejectOverflow(body, value, target, node, context)
        }

        let wide = WideInteger{cast(u64, Math.trunc(size)), number < 0 and size >= 1}
        if not wide.fits(integerTarget(body.program, target)) and not context.wraps
        {
            return rejectOverflow(body, value, target, node, context)
        }

        result.bits = canonicalBits(integerTarget(body.program, target), wide.toBits())

    case .ToBool:
        let isFloat = TypeTable.isFloat(source) or source == .FloatLiteral
        return Operand.boolean(isFloat ? value.toFloat() != 0 : not body.program.wideOf(value).isZero())

    case .ToBits:
        if source == .IntegerLiteral and body.program.wideOf(value).high != 0
        {
            return rejectOverflow(body, value, target, node, context)
        }

        result.bits = body.machineBits(value)
        let kind = body.program.types.storageKind(target)
        if kind == .F32
        {
            return Operand.float(target, widenBits(cast #wrap (u32, result.bits)))
        }

        if TypeTable.isInteger(kind) or kind == .Rune
        {
            result.bits = canonicalBits(kind, result.bits)
        }

        // The bits of an untyped float are those of the asked width.
        if source == .FloatLiteral and bitWidth(kind) == 32
        {
            result.bits = canonicalBits(kind, cast(u64, cast #bit (u32, cast(f32, value.toFloat()))))
        }

    default:
        break
    }

    return result
}

// Returns the wide float that stands for the bits of a 32-bit one. The kind of a `NaN` is kept, which
// a conversion does not do.
func widenBits(bits: u32)->f64
{
    let value = cast #bit (f32, bits)
    if value == value
    {
        return cast(f64, value)
    }

    let sign = cast(u64, bits >> 31) << 63
    return cast #bit (f64, sign | 0x7FF0_0000_0000_0000_u64 | (cast(u64, bits & 0x7F_FFFF) << 29))
}

// Returns the bits of a 32-bit float from the wide one that stands for it.
func narrowBits(value: f64)->u32
{
    if value == value
    {
        return cast #bit (u32, cast(f32, value))
    }

    let bits  = cast #bit (u64, value)
    let short = cast(u32, (bits >> 29) & 0x7F_FFFF)
    return cast(u32, bits >> 63) << 31 | 0x7F80_0000_u32 | (short == 0 ? 0x40_0000_u32 : short)
}

private func roundTo(target: TypeId, value: f64)->Operand
{
    return Operand.float(target, target == Native.F32 ? cast(f64, cast(f32, value)) : value)
}

private func convertConstantInteger(body: *Body, value: Operand, target: TypeId, node: NodeId, context: CastContext)->Operand
{
    let program = body.program
    let kind    = integerTarget(program, target)
    let wide    = program.wideOf(value)
    let store   = program.types.storageKind(target)

    // A negative number that has a type of its own gives its bits to one without a sign that has enough of them.
    let given   = program.types.kindOf(value.type)
    let isAsked = context.role == .Explicit and
                  TypeTable.isInteger(given) and
                  wide.isNegative and
                  not TypeTable.isSigned(kind) and
                  program.types.sizeOf(value.type) <= program.types.sizeOf(target)
    if not wide.fits(kind) and
       not context.wraps and
       not isAsked and
       not (isAddressKind(store) and wide.fits(.S64))
    {
        return rejectOverflow(body, value, target, node, context)
    }

    var result = Operand.constant(target, canonicalBits(kind, wide.toBits()))
    if program.types.kindOf(target) == .Enum and not isMember(program, target, result.bits)
    {
        return reportCast(body, .SemaErrCannotCast, value, target, node, context)
    }

    return result
}

// Returns whether the values of a kind are addresses, which any 64 bits can stand for.
func isAddressKind(kind: TypeKind)->bool => kind == .Pointer or kind == .BlockPointer

// Returns whether `cast #bit` can make a value that its target type does not have.
private func forgesValue(program: *Program, value: Operand, target: TypeId)->bool
{
    let plain = program.types.plainOf(target)
    // Flags and open enumerations can have any number.
    return value.type != target and
           program.types.kindOf(plain) == .Enum and
           not program.types.enumOf(plain).isFlags and
           not program.types.enumOf(plain).isOpen and
           (not value.isKnown() or not isMember(program, plain, value.bits))
}

private func isMember(program: *Program, type: TypeId, bits: u64)->bool
{
    let layout = program.types.enumOf(type)
    if layout.isFlags or layout.isOpen
    {
        return true
    }

    for i in layout.firstMember until layout.firstMember + layout.memberCount
    {
        if program.types.members[i].bits == bits
        {
            return true
        }
    }

    return false
}

// Returns the name of what an expression only names, or nothing.
private func nameOfValue(body: *Body, node: NodeId)->string
{
    let tree = body.tree()
    let what = insideParens(tree, node)
    switch tree.kindOf(what)
    {
    case .Identifier:       return body.program.names.get(body.nameOf(what))
    case .MemberAccessExpr: return body.program.names.get(body.nameOf(tree.slot(what, 1)))
    default: return ""
    }
}

private func rejectOverflow(body: *Body, value: Operand, target: TypeId, node: NodeId, context: CastContext)->Operand
{
    let program  = body.program
    let text     = program.constantText(value)
    let result   = program.typeName(target)
    let given    = program.types.storageKind(value.type)
    let isTyped  = TypeTable.isInteger(given) and not TypeTable.isSigned(given)
    let isInto   = TypeTable.isSigned(integerTarget(program, target))
    let isSigned = isInto ? isTyped : program.isNegative(value)
    let id       = isSigned ? DiagnosticId.SemaErrSignedUnsigned : DiagnosticId.SemaErrLiteralOverflow
    if context.role == .Argument
    {
        let index  = Format.toString("%", context.index)
        let callee = program.names.get(context.callee)
        body.report(id, node, {"value", text}, {"requested-type", result}, {"index", index}, {"sym", callee})
    }
    else if id == .SemaErrLiteralOverflow and nameOfValue(body, node).count != 0
    {
        body.report(id, node, {"value", text}, {"requested-type", result}, {"sym", nameOfValue(body, node)})
    }
    else
    {
        body.report(id, node, {"value", text}, {"requested-type", result})
    }

    if isSigned
    {
        program.explain(isInto ? .SemaNoteUnsignedSigned : .SemaNoteSignedUnsigned)
    }

    return Operand.error()
}

private func convertValue(body: *Body, value: Operand, target: TypeId, step: CastStep, context: CastContext)->Operand
{
    let builder = ref body.builder
    let source  = body.program.types.storageKind(value.type)
    let type    = body.irType(target)
    switch step
    {
    case .Integer:
        return Operand.value(target, convertInteger(body, value, target, context))

    case .IntegerToFloat:
        let op = TypeTable.isSigned(source) ? IrOp.IntToFloatS : IrOp.IntToFloatU
        return Operand.value(target, builder.compute(op, type, widened(body, value)))

    case .FloatToInteger:
        return Operand.value(target, convertFloatToInteger(body, value, target, context))

    case .Float:
        return Operand.value(target, builder.compute(.FloatToFloat, type, body.scalar(value)))

    case .ToBool:
        return testNonZero(body, value)

    case .ToBits:
        let bits = body.scalar(value)
        if isIntegerLike(source) and isIntegerLike(body.program.types.storageKind(target))
        {
            return Operand.value(target, resize(body, bits, source, type))
        }

        return Operand.value(target, body.irType(value.type) == type ? bits : builder.compute(.BitCast, type, bits))

    case .ArrayToSlice, .ArrayToPointer where value.kind == .Data and
                                              cast(bool, value.flags & .Let) and
                                              not (body.typeOf(target).flags & .Const):
        return convertValue(body, body.lent(value), target, step, context)

    case .ArrayToSlice:
        let size  = Math.max(body.sizeOf(body.typeOf(target).kind == .String ? Native.U8 : body.typeOf(target).element), 1)
        let whole = body.sizeOf(value.type)
        let count = whole == 0 ? body.typeOf(value.type).count : whole / size
        if value.kind == .Data
        {
            return Operand.data(target, value.bits, count)
        }

        let address = body.addressOf(value)
        return Operand.value(target, address, builder.constant(.I64, count))

    case .SliceToSlice:
        let ratio = body.sizeOf(body.typeOf(value.type).element) / body.sizeOf(body.typeOf(target).element)
        if value.kind == .Data
        {
            return Operand.data(target, value.bits, value.count * ratio)
        }

        let view = body.pair(value)
        return Operand.value(target, view.first, builder.compute(.Mul, .I64, view.second, builder.constant(.I64, ratio)))

    case .ArrayToPointer:
        return value.kind == .Data
               ? Operand.data(target, value.bits)
               : Operand.value(target, body.addressOf(value))

    case .PairToPointer:
        return value.kind == .Data
               ? Operand.data(target, value.bits)
               : Operand.value(target, body.pair(value).first)

    case .CStringToPair:
        let view = viewCString(body, value, 0)
        return {kind: view.kind, type: target, first: view.first, second: view.second, bits: view.bits, count: view.count}

    case .ToAddress:
        return value.kind == .Data
               ? Operand.data(target, value.bits)
               : Operand.value(target, body.addressOf(value))

    case .ToBase:
        var offset = 0_u64
        discard findBase(body.program, body.typeOf(value.type).element, body.typeOf(target).element, ref offset)
        return value.kind == .Data
               ? Operand.data(target, value.bits + offset)
               : Operand.value(target, builder.addressAt(body.scalar(value), offset))

    default:
        var result = value
        result.type  = target
        result.flags &= ~OperandFlags.Checked
        return result
    }
}

// Makes an array whose elements all have the same value.
private func fillArray(body: *Body, value: Operand, target: TypeId, node: NodeId, context: CastContext)->Operand
{
    let record = deref body.typeOf(target)
    let size   = body.sizeOf(record.element)
    let item   = convert(body, value, record.element, node, context)
    if item.isError()
    {
        return item
    }

    if item.isKnown() and not isCopied(body, item)
    {
        let offset = body.program.addData(record.size, record.align)
        for i in record.count
        {
            body.storeData(offset + i * size, item)
        }

        return Operand.data(target, offset)
    }

    let builder  = ref body.builder
    var held     = body.detach(item)
    let result   = body.addStorage(target)
    let distance = builder.newValue(.I64)
    let next     = builder.addBlock()
    let after    = builder.addBlock()
    let limit    = builder.constant(.I64, record.size)
    builder.copyTo(distance, builder.constant(.I64, 0))
    if record.size == 0
    {
        builder.jump(after)
    }

    // Each element is a copy.
    held.flags &= ~OperandFlags.Owned
    builder.begin(next)
    if not give(body, Operand.place(record.element, builder.compute(.Add, .I64, result.first, distance)), held, node)
    {
        return Operand.error()
    }

    builder.copyTo(distance, builder.compute(.Add, .I64, distance, builder.constant(.I64, size)))
    builder.branch(builder.compare(.LtU, .I64, distance, limit), next, after)
    builder.begin(after)
    return own(body, result)
}

// Makes a struct with only one field from the value of this field.
private func wrapValue(body: *Body, value: Operand, target: TypeId, node: NodeId)->Operand
{
    let program = body.program
    let layout  = deref program.types.structOf(target)
    let field   = deref ref program.types.fields[layout.firstField]
    let item    = convert(body, value, field.type, node, {role: .Field, name: field.name, callee: layout.name})
    if item.isError()
    {
        return item
    }

    if not item.isKnown() or isCopied(body, item)
    {
        let place = body.addStorage(target)
        return give(body, Operand.place(field.type, place.first, place.bits + field.offset), item, node)
               ? own(body, place)
               : Operand.error()
    }

    let record = deref body.typeOf(target)
    let offset = program.addData(record.size, record.align)
    body.storeData(offset + field.offset, item)
    return Operand.data(target, offset)
}

// Makes a struct from the fields of another one that have the same names.
private func convertFields(body: *Body, value: Operand, target: TypeId, node: NodeId)->Operand
{
    let program        = body.program
    let source         = deref program.types.structOf(value.type)
    let layout         = deref program.types.structOf(target)
    let isKnown        = value.kind == .Data and not isCopied(body, value)
    let record         = deref body.typeOf(target)
    let offset         = isKnown ? program.addData(record.size, record.align) : 0_u64
    var place: Operand = isKnown ? Operand.data(target, offset) : body.addStorage(target)
    let isSplit        = splitOwned(body, value)
    for i in layout.fieldCount
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        let other = deref ref program.types.fields[findField(ref program.types, source, field.name)]
        if not canWrite(body, target, ref field) or isForeign(body, ref layout, ref field)
        {
            reportKept(body, .SemaErrStructCastFieldAccess, node, target, ref field)
            return Operand.error()
        }

        let context = CastContext{role: .Field, name: field.name, callee: layout.name}
        var item    = readLate(body, placeOfField(body, value, ref other), 0)
        item.flags |= isSplit and lifetimeOf(program, item.type) != .Zero ? .Owned : .Zero
        if item.type == field.type and
           not (item.flags & .Owned) and
           lifetimeOf(program, item.type) & .Unique != .Zero
        {
            return rejectCopy(body, value.type, node)
        }

        let piece = convert(body, item, field.type, node, context)
        if piece.isError()
        {
            return piece
        }

        if isKnown
        {
            body.storeData(offset + field.offset, piece)
        }
        else if not give(body, Operand.place(field.type, place.first, place.bits + field.offset), piece, node)
        {
            return Operand.error()
        }
    }

    return own(body, place)
}

// Copies an array with every element in a wider type.
private func convertElements(body: *Body, value: Operand, target: TypeId, node: NodeId, wraps: bool)->Operand
{
    let source  = deref body.typeOf(value.type)
    let result  = deref body.typeOf(target)
    let size    = body.sizeOf(source.element)
    let newSize = body.sizeOf(result.element)
    let isKnown = value.kind == .Data
    if body.program.machine.hasLanes and
       isVector(body.program, value.type) and
       isVector(body.program, target)
    {
        let lanes = convertDeviceLanes(body, value, target)
        if lanes.isValue()
        {
            return lanes
        }
    }

    let offset         = isKnown ? body.program.addData(result.size, result.align) : 0_u64
    var place: Operand = isKnown ? Operand.data(target, offset) : body.addStorage(target)
    for i in source.count
    {
        let item = isKnown
                   ? body.loadData(source.element, value.bits + i * size)
                   : Operand.place(source.element, value.first, value.bits + i * size)
        let wider = convert(body, item, result.element, node, {role: .Explicit, wraps: wraps})
        if wider.isError()
        {
            return wider
        }

        if isKnown
        {
            body.storeData(offset + i * newSize, wider)
        }
        else
        {
            body.store(Operand.place(result.element, place.first, place.bits + i * newSize), wider)
        }
    }

    return place
}

// Returns whether a string, a slice, an address or a number is not zero, as a `bool`.
func testNonZero(body: *Body, value: Operand)->Operand
    where ends body.builder.guards
    where ends body.builder.marks.counts
    where ends body.builder.marks.ranges
    where ends body.builder.target.code
    where ends body.builder.target.values
{
    let builder = ref body.builder
    if value.kind == .Data or value.kind == .Function
    {
        return Operand.boolean(true)
    }

    if value.kind == .Constant
    {
        return Operand.boolean(body.machineBits(value) != 0)
    }

    if body.kindOf(value.type) == .Closure
    {
        let place = body.placeOf(value)
        let first = builder.load(.I64, place.first, place.bits)
        return Operand.value(Native.Bool, builder.compare(.Ne, .I64, first, builder.constant(.I64, 0)))
    }

    if body.isPair(value.type)
    {
        // An interface can have a table without an object.
        let parts = body.pair(value)
        let first = body.kindOf(value.type) == .Interface ? parts.second : parts.first
        return Operand.value(Native.Bool, builder.compare(.Ne, .I64, first, builder.constant(.I64, 0)))
    }

    let type    = body.irType(value.type)
    let isFloat = type == .F32 or type == .F64
    let number  = body.scalar(value)
    return Operand.value(Native.Bool, builder.compare(isFloat ? .NeF : .Ne, type, number, builder.constant(type, 0)))
}

// Returns a register with at least 32 bits that holds an integer.
private func widened(body: *Body, value: Operand)->IrValue
{
    let kind = body.program.types.storageKind(value.type)
    let bits = body.scalar(value)
    return bitWidth(kind) < 32
           ? body.builder.compute(TypeTable.isSigned(kind) ? .ExtendS : .ExtendU, .I32, bits)
           : bits
}

// Changes the width of an integer, extending it as `kind` does.
func resize(body: *Body, value: IrValue, kind: TypeKind, type: IrType)->IrValue
    where ends body.builder.guards
    where ends body.builder.marks.ranges
    where ends body.builder.target.code
    where ends body.builder.target.values
{
    let width  = bitWidth(kind)
    let target = irWidth(type)
    if width == target
    {
        return value
    }

    let op = width > target ? IrOp.Truncate : TypeTable.isSigned(kind) ? IrOp.ExtendS : IrOp.ExtendU
    return body.builder.compute(op, type, value)
}

// Returns the width in bits of a machine type.
func irWidth(type: IrType)->u32
{
    return sizeOf(type) * 8
}

private func convertInteger(body: *Body, value: Operand, target: TypeId, context: CastContext)->IrValue
{
    let types     = ref body.program.types
    let builder   = ref body.builder
    let from      = types.storageKind(value.type)
    let result    = integerTarget(body.program, target)
    let bits      = body.scalar(value)
    let type      = body.irType(value.type)
    let width     = bitWidth(from)
    let newWidth  = bitWidth(result)
    let isSigned  = TypeTable.isSigned(from)
    let isChecked = body.has(.Overflow) and not context.wraps and from != .Bool
    if isLoose(value)
    {
        // Both signs are possible: the high bits are those of a number of the target.
        let cut = resize(body, bits, from, irTypeOf(result))
        if isChecked and newWidth < width
        {
            let high   = builder.compute(.ShrS, type, bits, builder.constant(type, newWidth))
            let isHigh = builder.compare(.LtU, type, builder.constant(type, 1), builder.compute(.Add, type, high, builder.constant(type, 1)))
            builder.trapWhen(isHigh, .Overflow)
        }

        return cut
    }

    if isChecked
    {
        let limit = TypeTable.isSigned(result) ? (1_u64 << (newWidth - 1)) - 1 : Swag.U64.Max >> (64 - newWidth)
        if isSigned and TypeTable.isSigned(result)
        {
            if newWidth < width
            {
                let cut  = builder.compute(.Truncate, irTypeOf(result), bits)
                let back = builder.compute(.ExtendS, type, cut)
                builder.trapWhen(builder.compare(.Ne, type, back, bits), .Overflow)
                return cut
            }
        }
        else if isSigned and newWidth >= width
        {
            builder.trapWhen(builder.compare(.LtS, type, bits, builder.constant(type, 0)), .Overflow)
        }
        else if newWidth < width or newWidth == width and TypeTable.isSigned(result) != isSigned
        {
            // A negative source reads as a value above every limit.
            builder.trapWhen(builder.compare(.LtU, type, builder.constant(type, limit), bits), .Overflow)
        }
    }

    return resize(body, bits, from, irTypeOf(result))
}

private func convertFloatToInteger(body: *Body, value: Operand, target: TypeId, context: CastContext)->IrValue
{
    let builder  = ref body.builder
    let kind     = integerTarget(body.program, target)
    let isSigned = TypeTable.isSigned(kind)
    let width    = bitWidth(kind)
    let number   = body.scalar(value)
    if body.has(.Overflow) and not context.wraps
    {
        // Both limits are exact in 64-bit floats. The comparisons are false with a NaN.
        let power   = Math.pow(2.0_f64, cast(f64, isSigned ? width - 1 : width))
        let low     = isSigned ? (width == 64 ? -power : -power - 1) : -1_f64
        let wide    = body.irType(value.type) == .F64 ? number : builder.compute(.FloatToFloat, .F64, number)
        let least   = builder.constant(.F64, cast #bit (u64, low))
        let most    = builder.constant(.F64, cast #bit (u64, power))
        let isAbove = builder.compare(isSigned and width == 64 ? .LeF : .LtF, .F64, least, wide)
        let isBelow = builder.compare(.LtF, .F64, wide, most)
        let isIn    = builder.compute(.And, .I8, isAbove, isBelow)
        builder.trapWhen(builder.compare(.Eq, .I8, isIn, builder.constant(.I8, 0)), .Overflow)
    }

    return builder.compute(isSigned ? .FloatToIntS : .FloatToIntU, irTypeOf(kind), number)
}

// Gives a constant that still adapts to its context the type it has without one.
func settle(body: *Body, value: Operand, node: NodeId, isUnsigned = false)->Operand
{
    switch body.kindOf(value.type)
    {
    case .IntegerLiteral:
        if isLoose(value)
        {
            return convert(body, value, isUnsigned ? Native.U32 : Native.S32, node)
        }

        let wide = body.program.wideOf(value)
        if not wide.fits(.S64) and not wide.fits(.U64)
        {
            return body.reject(.SemaErrLiteralTooBig, node, {"value", body.program.constantText(value)})
        }

        if isUnsigned and not wide.isNegative
        {
            return convert(body, value, wide.fits(.U32) ? Native.U32 : Native.U64, node)
        }

        let kind = wide.defaultKind()
        return convert(body, value, kind == .S32 ? Native.S32 : kind == .S64 ? Native.S64 : Native.U64, node)

    case .FloatLiteral:
        let number  = value.toFloat()
        let isShort = number != number or cast(f64, cast(f32, number)) == number
        return convert(body, value, isShort ? Native.F32 : Native.F64, node)

    case .CharacterLiteral:
        return convert(body, value, Native.Rune, node)

    default:
        return value
    }
}
