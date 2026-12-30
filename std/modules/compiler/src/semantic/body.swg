#global internal
#global namespace Semantic

using Core

// Remembers a name that the code of a function declares for nothing.
struct UnusedName
{
    id:    DiagnosticId     // What it is
    unit:  u32              // Source of its declaration
    token: TokenId          // Its declaration
    name:  NameId           // Itself
}

// Holds the use of a variable that can still have no value.
struct EarlyUse
{
    id:        DiagnosticId     // What it is
    unit:      u32              // Source that uses it
    node:      NodeId           // Its use, or zero for the end of its block
    name:      NameId           // Itself
    field:     NameId           // Its field that is used, or zero
    source:    u32              // Source of its declaration
    token:     TokenId          // Its declaration
    expansion: u32              // Macro that uses it
}

// Named reductions and symbolic operators share the same partition lifecycle.
enum ReductionOp: u8 { Invalid, Add, BitAnd, BitOr, BitXor, Min, Max }

func reductionSign(token: TokenKind)->ReductionOp
{
    switch token
    {
    case .SymPlus:       return .Add
    case .SymAmpersand:  return .BitAnd
    case .SymPipe:       return .BitOr
    case .SymCircumflex: return .BitXor
    default:             return .Invalid
    }
}

func reductionOp(body: *Body, sign: TokenId)->ReductionOp
{
    let token = body.program.tokenKind(body.unit, sign)
    if token != .Identifier
    {
        return reductionSign(token)
    }

    let text = body.program.tokenText(body.unit, sign)
    return text == "min" ? .Min : text == "max" ? .Max : .Invalid
}

// Holds a part of a variable captured with `reduce`.
struct Reduction
{
    operator: ReductionOp     // It joins the part to the variable
    address:  IrValue         // Address of the variable
    part:     Operand         // The part of this partition
}

// Holds one name declared inside a function body.
struct Local
{
    name:       NameId                       // Name
    source:     u32                          // Source that writes the name
    token:      TokenId                      // Name in that source
    value:      Operand                      // Where it is, or its value when it is constant
    known:      Operand                      // Value for the code that the compiler runs, when it is known but also has a place
    isParam:    bool                         // Declared by the parameter list
    isTaken:    bool                         // Such a parameter, which `#move` lets the function take
    isCapture:  bool                         // Captured by the closure
    isShared:   bool                         // A closure holds its address
    reduction:  ReductionOp                  // Captured with `reduce`: the operator that joins its parts, or `Invalid`
    isFixed:    bool                         // Captured by value: its name cannot be written, although its fields can
    isUsed:     bool                         // Read somewhere
    isConstant: bool                         // Made of the elements of a constant, for a slice declared by `let`
    isUnset:    bool                         // Declared without a value that its type needs
    isOuter:    bool                         // Belongs to the function around, which this one cannot reach
    isExpanded: bool                         // Parameter of a macro or of a mixin
    isDefault:  bool                         // Such a parameter, with its default value
    isTestable: bool                         // Such a parameter, declared `maybe`: its code can test a value never null
    isMixed:    bool                         // Declared by a macro or by a mixin, which other uses can need
    isTyped:    bool                         // Its declaration states its type
    isMany:     bool                         // Selected code declares another one of the same name in the same block
    isFresh:    bool                         // Nothing can have given a value to its `late` fields yet
    jumpCount:  u32                          // Number of statements that can be left around the declaration
    offset:     u64                          // Place that `#offsetof` gives it among the variables of the function
    isOwner:    bool                         // Its value ends with its block, and can leave with the function
    unit:       u32                          // Source of the statements of its block
    shared:     SymbolId                     // Declaration of a `global` in a function, which the ones inside can use, or zero
    siblings:   [..] const u32 = []          // Statements of its block
    hasEnd:     IrValue        = NoValue     // Whether it received a value, when only the execution tells
    shown:      u32                          // Place in the shown variables of the function plus one, or zero
    shownAt:    u32                          // Number of instructions before it was shown
    uses:       u32                          // Attributes of its declaration, for a variable of a strict source
}

// Names what `break` and `continue` can leave.
enum JumpScopeKind: u8
{
    Loop         // A loop
    Switch       // A `switch`
    Named        // A `scope`
    Replaced     // Code given to a macro, whose `break` and `continue` mean something else
}

// Holds a statement that `break` or `continue` can leave.
struct JumpScope
{
    kind:       JumpScopeKind     // What it is
    name:       NameId            // Name of a `scope`
    onBreak:    u32               // Block after the statement
    onContinue: u32               // Block of the next iteration
    site:       u32               // Place of what replaces them, whose statements stand for the blocks
    onNext:     u32 = NoValue     // Block of the next section of a `switch`, or `NoValue`
    defers:     u64               // Number of `defer` statements active outside
    merged:     FactSet           // What every way out of a `switch` agrees on
    isMerged:   bool              // `merged` is set
    node:       NodeId            // The loop, for `assumed`, or the `scope`
    assumed:    Array!{u32}       // Proofs that every turn of a loop must make again
}

// Holds a test of a chain with `?.`, which gives null when the value is.
struct Absence
{
    block:  u32     // Where the test goes then, a block without code yet
    defers: u64     // Entries of `defers` that this path has built
}

// Remembers a position in the code of a body, to forget what an expression that is only looked at adds.
struct BodyMark
{
    builder: BuilderMark     // Position in the code
    defers:  u64             // Number of `defer` statements
}

// Remembers where the runtime keeps the texts of the messages made from a position on.
struct MessageMark
{
    name:   NameId      // Variable made right after it, whose value a `fail` uses, or zero
    token:  TokenId     // Where the variable is declared
    errors: u64         // Number of handlers around
    start:  Operand     // Place of the next text
    block:  Operand     // Last text with its own memory
}

// Holds a `defer` statement met in the body, or the end of a value.
struct Deferred
{
    kind:        DeferKind             // What it is
    isLowered:   bool                  // The code of a statement was written at least once
    isCancelled: bool                  // The value belongs to something else
    modifiers:   u16                   // `NodeModifier.Fail` or `NoFail` when it does not always run
    body:        NodeId                // Statement to run
    before:      NodeId                // Node that precedes the statement
    parent:      SymbolId              // Scope the statement looks names up in
    local:       u32                   // Variable that ends plus one, or zero
    localCount:  u64                   // Number of names the statement can see
    place:       Operand               // Value that ends
    guard:       IrValue = NoValue     // Tells whether the path taken built the value, or `NoValue` when all do
    expansion:   u32                   // Macro that holds the statement, or zero for the function itself
    view:        u32                   // Names the statement can see
    warnings:    WarningLevels         // What the attributes around the statement do to each warning
}

// Side of `and` or `or`, whose types are reported together.
struct ConditionSide
{
    type:      TypeId     // Its type
    isWanted:  bool       // The next condition is such a side
    isRefused: bool       // It cannot be a `bool`
    negation:  NodeId = NoValue     // The `not` whose operand is the next condition, or [[Compiler.NoValue]]
}

// Checks and lowers one function body, or evaluates a constant expression outside of any.
//
// Checking and lowering are one pass: each expression gives an [[Compiler.Semantic.Operand]], and
// the instructions that compute it are already written when it is returned.
struct Body
{
    shown:          ShownCode                    // Variables that a debugger shows
    program:        *Program                     // Whole program
    unit:           u32                          // Source that holds the code
    function:       u32            = NoValue     // Function record, or `NoValue` for a constant expression
    parent:         SymbolId                     // Innermost scope of declarations
    isFunction:     bool                         // It is the code of a function, not an expression
    hadErrors:      u32                          // Number of errors before the function
    frameSize:      u64                          // Bytes of the variables declared until now, as `#offsetof` counts them
    unused:         Array!{UnusedName}           // Names it declares for nothing
    early:          Array!{EarlyUse}             // Uses of variables that can still have no value
    contracts:      Array!{NullContract}         // Variables it declares `maybe` with a value
    returnsAny:     bool                         // A `return` gives a value that could be null
    returnsNull:    bool                         // One of them can be null
    receiver:       TypeId                       // Type whose `impl` holds the code, or `Invalid`
    returnType:     TypeId                       // Type of the result
    isInferring:    bool                         // The first returned value gives the return type
    openNode:       NodeId                       // Array type whose initial value gives the size, or zero
    isConstant:     bool                         // Only compile-time values are accepted
    isAssumed:      bool                         // An `unreachable` that is not checked tells that a path is never taken
    isJoining:      bool                         // The left side of an assignment that joins a value to a reduction
    gridPoint:      IrValue        = NoValue     // Storage of the immutable grid index
    gridCounter:    IrValue        = NoValue     // Underlying flat counter read by gridPoint.index
    gridWidth:      IrValue        = NoValue     // Width of the enclosing parallel grid, or NoValue
    gridHeight:     IrValue        = NoValue     // Height of the enclosing parallel grid, or NoValue
    gridVolume:     bool                         // Coordinates include a third axis
    reductions:     Array!{Reduction}            // What the function joins at its end
    isLooking:      bool                         // The value of the expression is not needed, only its type
    namesGroup:     bool                         // A clause `ends` is read, which can name a group
    isPattern:      bool                         // The signature is that of a generic function, whose types are not known
    isPure:         bool                         // The code run at compile time cannot use the functions of the host
    readsGlobals:   bool                         // The code runs at compile time, with the variables of the program
    runsBlock:      bool                         // The value is the one of a `#run` block, which can return its own variables
    outerCount:     u64                          // Names of the function around a constant expression, which come first
    owner:          TypeId                       // Enum whose values are being computed, or `Invalid`
    bareEnum:       TypeId                       // Enum whose members can be written without a dot, or `Invalid`
    looseFloat:     TypeId                       // Type of a choice between float literals, or `Invalid` for the usual one
    reproven:       Array!{u32}                  // Paths that the code of a macro or of a mixin proved
    doubted:        Array!{u32}                  // Proven paths that the current loop can assert again
    isRefused:      bool                         // Something that decides where the code goes was refused
    startErrors:    u32                          // Errors of the program before this code
    isArgument:     bool                         // The literal being evaluated is an argument, or a part of one
    isDiscardable:  bool                         // The last function called allows its result to be ignored
    checks:         SafetyChecks                 // Mistakes the code detects
    isNative:       bool                         // The function types follow the C convention
    isWindows:      bool                         // They follow the one of Windows, for a program of another system
    warnings:       WarningLevels                // Levels that the attributes around give to the warnings
    isStrictFloat:  bool                         // `Swag.StrictFloat` holds around, which the declarations inherit
    isTrusted:      bool                         // `Swag.Trusted` holds around
    localUses:      u32                          // Attributes of the variables being declared, as `uses` of [[Compiler.Semantic.Attributes]]
    resultAddress:  IrValue        = NoValue     // Where to write a result that lives in memory
    errorAddress:   IrValue        = NoValue     // Where to write the error of a function that can fail
    errors:         Array!{ErrorTarget}          // What handles errors around the current position, the innermost one last
    messageMarks:   Array!{MessageMark}          // Those of the variables that errors are made from
    failNames:      Array!{NameId}               // Names that the `fail` statements of the function use
    hasFailNames:   bool                         // `failNames` is known
    caught:         IrValue        = NoValue     // Address of the error that the handler around the code received
    errorStart:     u64                          // First of them the current code can reach
    failures:       u64                          // Number of operations that can fail met so far
    acceptsFailure: bool                         // A word around the expression tells that it can fail
    isAssuming:     bool                         // This word is `assume`
    propagates:     bool                         // Every failure goes to the caller, as `Swag.Propagate` asks
    isDiscarding:   bool                         // The result of the next expression is ignored
    builder:        FunctionBuilder              // Instructions
    locals:         Array!{Local}                // Names in scope
    jumps:          Array!{JumpScope}            // Statements that can be left
    defers:         Array!{Deferred}             // Statements to run when their block is left
    addressed:      Array!{NameId}               // Names whose address is taken
    asksPlace:      bool                         // The next element is needed where it is rather than as a value
    absences:       Array!{Absence}              // Tests of the chains around the code, whose failure ends them
    boxed:          Array!{NameId}               // Names in registers that an `any` refers to, which need an address
    taken:          Array!{NameId}               // Parameters of macros that a closure captures by address, which need a copy
    qualified:      Operand                      // Value before the `.Interface` just read, or nothing
    openEnums:      Array!{TypeId}               // Enums that a `switch` or a `with` is about, whose members need no dot
    subjects:       Array!{Operand}              // Values that a leading dot refers to, the innermost one last
    paths:          Array!{AccessPath}           // Places about which something was proven
    variablePaths:  Array!{u32}                  // Path of each variable by its number, or zero
    caseTests:      Array!{CaseTest}             // What was told about tagged unions, in the order of the code
    part:           PartFacts                    // What the left part of the last `and` or `or` lowered proves
    noted:          maybe *PartFacts             // Receives what a condition proves and changes, or null
    nullTested:     NodeId                       // Call whose result is only compared
    zeroTested:     NodeId                       // Intrinsic whose result is only tested for equality with zero
    asserted:       AssertedMember               // Member of a tagged union that `!` or `unwrap` applies to
    checked:        FactSet                      // Paths that are proven not to be null here
    slotNode:       NodeId                       // Expression whose place is asked for, whether it has a value or not
    keepsParts:     bool                         // The values built by the next condition live until the end of the statement
    framed:         Array!{NameId}               // Those that were in `boxed`, which only has their value then
    written:        Array!{NameId}               // Parameters that something can write, which need their own copy
    isCapturing:    bool                         // A closure takes the value, which can still be none
    compared:       NodeId                       // Place whose address is only compared
    failed:         Array!{u64}                  // Loops, each with a proof that a turn does not make again
    lendsLets:      bool                         // The arrays declared with `let` need a place, since something can write in one
    statements:     [..] const u32 = []          // Statements of the current block
    hasOuter:       bool                         // It was already told that a variable of the function around cannot be used
    untyped:        NodeId                       // Argument, or element of one, whose type nothing around it tells
    openRecord:     NodeId                       // Last tuple or record literal that got its type from its fields
    openFields:     Array!{u32}                  // The name and the type of each one, before a number without type gets one
    returnedName:   NameId                       // Variable being declared that every `return` gives, or zero
    destination:    Operand                      // Place the next expression can build its result in
    views:          Array!{NameView}             // Names that the code lowered away from its place cannot see
    view:           u32                          // View of the current code plus one, or zero when it sees every name
    expansions:     Array!{Expansion}            // Macros expanded so far, after the function itself
    expansion:      u32                          // Macro that holds the current code, or zero for the function itself
    codes:          Array!{CodeValue}            // Code given to them
    sites:          Array!{CodeSite}             // Places of the statements that replace `break` and `continue`
    trailing:       NodeId                       // Block given to the next call to `trailingCall`, or zero
    trailingCall:   NodeId                       // Call that the block follows
    captured:       u64                          // Number of names that belong to the function around, which come first
    takesCode:      bool                         // The signature is that of a macro, which can receive code
    scopeStart:     u64                          // First name of the current block
    sectionStart:   u64                          // First name of the code that the closest compile-time condition selects
    jumpStart:      u64                          // First statement the current code can leave
    isDeferring:    bool                         // The body of a `defer` is being lowered
    before:         NodeId                       // Node that precedes the current statement
    wholeSwitches:  Array!{NodeId}               // Those over an enum that have a section for every value
    referred:       Operand                      // Address of the constant that the variable of the last `ref` holds, for the code that the compiler runs
    referredFrom:   IrValue                      // Address that this `ref` gives when the program runs
    lastElement:    ElementOrigin                // Element of an array the last index named, its address being its place
    side:           ConditionSide                // Last side of `and` or `or` that was evaluated
    isBeforeMore:   bool                         // A statement comes after the one around in the same section of a `switch`
    isFollowed:     bool                         // Another statement comes after the current one in its block
    isPast:         bool                         // The current statement goes on where nothing should, without its guard
}

impl Body
{
    // Prepares the evaluation of constant expressions of a source.
    func forConstants(program: *Program, unit: u32, parent: SymbolId)->Body
    {
        var result = Body{program: program, unit: unit, parent: parent, isConstant: true, checks: program.checks}
        result.builder.start("", .Void)
        return result
    }

    // Returns a body that evaluates constants where a function is declared.
    func forConstants(program: *Program, info: *const FunctionInfo)->Body => forConstants(program, info.unit, info.container)

    // --------------------------------------------------------------------------------------------
    // Access to the program

    #[Swag.Inline]
    {
        // Returns the syntax of the source.
        mtd const tree()->*const SyntaxTree
            where never writes => .program.treeOf(.unit)

        // Returns whether the code detects a mistake.
        mtd const has(check: SafetyChecks)->bool => .checks & check != .Zero

        // Returns a type.
        mtd const typeOf(type: TypeId)->*const TypeRecord => .program.types.get(type)

        // Returns the family of a type.
        mtd const kindOf(type: TypeId)->TypeKind => .program.types.kindOf(type)

        // Returns the size of a type in bytes. A type of a source read on demand gets its layout when code needs it.
        mtd const sizeOf(type: TypeId)->u64
        {
            completeType(.program, type)
            return .program.types.sizeOf(type)
        }
    }

    // Returns whether a type is written `T...`.
    mtd const isVariadicType(node: NodeId)->bool
    {
        let tree = .tree()
        let item = unnamedType(tree, node)
        return tree.kindOf(item) == .TypedVariadicType or tree.kindOf(item) == .VariadicType
    }

    // Returns the kind of the token of a node.
    mtd const operatorOf(node: NodeId)->TokenKind
    {
        return .program.tokenKind(.unit, .tree().node(node).token)
    }

    // Returns the name the token of a node spells.
    mtd nameOf(node: NodeId)->NameId => .program.nameOf(.unit, .tree().node(node).token)

    // Returns the text of the token of a node.
    mtd const textOf(node: NodeId)->string => .program.tokenText(.unit, .tree().node(node).token)

    // Makes the next instructions refer to the source of `node`.
    mtd locate(node: NodeId)
    {
        if .tree().node(node).token != NoToken
        {
            .builder.position  = positionOf(.program, .unit, node)
            .builder.checks    = sanityOf(.checks)
            .builder.isGuarded = guardsBorrows(me)
            .builder.levels    = .warnings
        }
    }

    // Reports a message over a node.
    mtd report(id: DiagnosticId, node: NodeId, args: Argument...)
    {
        .program.report(.unit, id, node, args)
    }

    // Reports an error over a node and returns the operand that stands for it.
    mtd reject(id: DiagnosticId, node: NodeId, args: Argument...)->Operand
    {
        .program.report(.unit, id, node, args)
        return Operand.error()
    }

    // Reports an error over what a call calls, its opening parenthesis included.
    mtd rejectCall(id: DiagnosticId, node: NodeId, args: Argument...)->Operand
    {
        // An attribute can be written without parentheses.
        let kind = .tree().kindOf(node)
        if kind == .Identifier or kind == .MemberAccessExpr or kind == .Attribute
        {
            return .reject(id, node, args)
        }

        var first, last = 0_u32
        .program.extentOf(.unit, .tree().slot(node, kind == .CallExpr ? 0 : 1), ref first, ref last)
        let tokens = ref .program.units[.unit].syntax.tokens
        let start  = tokens.items[first].start
        let end    = tokens.items[.tree().node(node).token].start + tokens.lengthOf(.tree().node(node).token)
        .program.reportAt(.unit, id, start, Math.max(end, start + 1) - start, args)
        return Operand.error()
    }

    // Reports an error over the token of a node alone.
    mtd rejectToken(id: DiagnosticId, node: NodeId, args: Argument...)->Operand
    {
        .program.reportToken(.unit, id, .tree().node(node).token, args)
        return Operand.error()
    }

    // Reports a part of the language that this compiler does not handle.
    mtd unsupported(node: NodeId, what: string)->Operand
    {
        return .reject(.SemaErrNotSupported, node, {"what", what})
    }

    // Gives a variable its place after those declared before it.
    private mtd placeLocal(local: *Local)
    {
        if .isFunction and local.value.isValue()
        {
            let record = deref .typeOf(local.value.type)
            let align  = Math.max(cast(u64, record.align), 1)
            local.offset = (.frameSize + align - 1) & ~(align - 1)
            .frameSize   = local.offset + record.size
        }
    }

    // --------------------------------------------------------------------------------------------
    // Names

    // Declares a name in the current block, unless it hides another one.
    mtd declareLocal(name: NameId, token: TokenId, value: Operand)->*Local
    {
        return .declareLocalOf(.unit, name, token, value)
    }

    // Declares a name that the source `unit` writes, which a macro can take from its caller.
    mtd declareLocalOf(unit: u32, name: NameId, token: TokenId, value: Operand)->*Local
    {
        if name != 0
        {
            // Selected code can declare again a name of the block around, which cannot be used after it.
            for i in Math.max(.scopeStart, .sectionStart) until .locals.count
            {
                let known = ref .locals[i]
                if known.name != name
                {
                    continue
                }

                .program.reportToken(unit, known.isParam ? .SemaErrGhosting : .SemaErrAlreadyDefined, token, {"tok", .program.names.get(name)})
                .program.reportToken(known.source, .SemaNoteOtherDefinition, known.token, {"tok", .program.names.get(name)})
                known.isUsed = true
                break
            }
        }

        .locals.add(Local{name: name, source: unit, token: token, value: value, isMixed: .expansion != 0})
        let local = .locals.backPtr()
        local.value.local = cast(u32, .locals.count)
        .placeLocal(local)
        showLocal(me, local)
        return local
    }

    // Returns the index of a name in scope plus one, or zero.
    mtd const findLocal(name: NameId)->u32
    {
        var i       = .locals.count
        var current = .view
        for
        {
            let first = current == 0 ? 0_u64 : .views[current - 1].first
            while i > first
            {
                i -= 1
                if .locals[i].name == name
                {
                    return cast(u32, i + 1)
                }
            }

            if current == 0
            {
                return 0
            }

            i       = .views[current - 1].resume
            current = .views[current - 1].parent
        }

        return 0
    }

    // Returns the index plus one of the `me` whose members a dot names, or zero.
    //
    // A closure only uses the one it captures by its name.
    mtd const findReceiver()->u32
    {
        let index = .findLocal(ReceiverName)
        return index != 0 and (.locals[index - 1].isOuter or .locals[index - 1].isCapture) ? 0 : index
    }

    // Forgets the names declared since there were `count` of them, and reports the unused ones.
    mtd dropLocals(count: u64)
        where ends .locals
        where ends .unused
    {
        closeShown(me, count)

        // Nothing more is told about the parameters of a function when one of them is wrong.
        var isBroken = false
        for i in count until .locals.count where .locals[i].isParam and .locals[i].value.type == Native.Invalid
        {
            isBroken = true
        }

        for i in count until .locals.count
        {
            let local = ref .locals[i]
            if isBroken and local.isParam
            {
                continue
            }

            // What an instance does not use can depend on its arguments.
            // An error can hide a use. The runtime leaves names unused in some configurations.
            if local.isUsed or .isFunction and .program.errors != .hadErrors or local.name == 0 or .program.instance != 0 or .expansion != 0 or local.isMixed or .program.units[.unit].isOwn
            {
                continue
            }

            // The methods that an interface already has are often there to do nothing.
            if local.isParam and .program.types.kindOf(.receiver) == .Interface
            {
                continue
            }

            let id = local.isCapture ? DiagnosticId.SemaErrUnusedCapture : local.isParam ? DiagnosticId.SemaErrUnusedParameter : DiagnosticId.SemaErrUnusedVariable
            if .isFunction
            {
                // An error that comes later can still hide a use.
                .unused.add({id, local.source, local.token, local.name})
                continue
            }

            .program.reportToken(local.source, id, local.token, {"sym", .program.names.get(local.name)})
        }

        .locals.resize(count)
        for var path = .checked.after(0); path != 0; path = .checked.after(path)
        {
            if rootOf(me, path) > count
            {
                .checked.remove(path)
            }
        }
    }

    // Reports the variables used too soon, then the names that a whole function does not use, when nothing else is
    // wrong in it.
    mtd reportUnused()
    {
        if .program.errors != .hadErrors
        {
            return
        }

        let expansion = .program.expansion
        for item in .early
        {
            let name  = Argument{"sym", .program.names.get(item.name)}
            let field = Argument{"value", .program.names.get(item.field)}
            .program.expansion = item.expansion
            if item.node != 0
            {
                .program.report(item.unit, item.id, item.node, field, name)
            }
            else
            {
                .program.reportToken(item.source, item.id, item.token, name)
            }

            if item.node != 0 and item.unit == item.source
            {
                .program.label(item.source, item.token, "declared here")
            }
        }

        .program.expansion = expansion
        if not .early.isEmpty()
        {
            return
        }

        if .unused.isEmpty() or callsFailed(me)
        {
            return
        }

        for item in .unused
        {
            .program.reportToken(item.unit, item.id, item.token, {"sym", .program.names.get(item.name)})
        }
    }

    // Remembers the current position.
    mtd const mark()->BodyMark => {.builder.mark(), .defers.count}

    // Forgets the code and the `defer` statements added since `mark`.
    mtd rewind(mark: BodyMark)
        where ends .defers
    {
        .builder.rewind(mark.builder)
        .defers.resize(mark.defers)
    }

    // Returns the place an initial value can be built in, and forgets it: only the outermost
    // expression can use it.
    mtd takeDestination(type: TypeId)->Operand
    {
        let result = .destination
        .destination = {}
        return result.type == type ? result : Operand.nothing()
    }

    // --------------------------------------------------------------------------------------------
    // Values

    // Returns the machine type of a scalar type.
    mtd const irType(type: TypeId)->IrType => irTypeOf(.program.types.storageKind(type))

    // Returns whether a type is stored as an address and a count.
    mtd const isPair(type: TypeId)->bool => TypeTable.isPair(.program.types.storageKind(type))

    // Returns whether a type lives in memory.
    mtd const isAggregate(type: TypeId)->bool => TypeTable.isAggregate(.program.types.storageKind(type))

    // Returns the bits a scalar constant has in a register or in memory.
    mtd const machineBits(value: Operand)->u64
    {
        return .program.types.storageKind(value.type) == .F32
               ? cast(u64, narrowBits(value.toFloat()))
               : value.bits
    }

    // Returns a register that holds a scalar.
    mtd scalar(value: Operand)->IrValue
        where ends .builder.guards
        where ends .builder.marks.counts
        where ends .builder.marks.ranges
        where ends .builder.target.code
        where ends .builder.target.values
    {
        let type = .irType(value.type)
        switch value.kind
        {
        case .Constant:
            return .builder.constant(type, .machineBits(value))

        case .Data:
            if TypeTable.isInteger(.program.types.storageKind(value.type))
            {
                .builder.target.readsDigits = true
            }

            return .builder.compute(.GlobalAddress, .I64, imm: value.bits)

        case .Value:
            return value.first

        case .Place:

            // Preserve the compiler-generated counter as the index of the turn, including
            // in the proof that different turns write disjoint elements of an array.
            if value.first == .gridPoint and
               .gridPoint != NoValue and
               value.type == Native.U64 and
               value.bits == (.gridVolume ? 16 : 8)
            {
                return .gridCounter
            }

            let read = .builder.load(type, value.first, value.bits)
            return type == .I64 and isNumber(.program, value.type) ? .builder.markCount(read) : read

        case .Function:
            return .builder.compute(.FuncAddress, .I64, value.first)

        default:
            return .builder.newValue(type)
        }
    }

    // Returns the registers that hold a string or a slice.
    mtd pair(value: Operand)->struct { first: IrValue, second: IrValue }
        where ends .builder.guards
        where ends .builder.marks.counts
        where ends .builder.marks.ranges
        where ends .builder.target.code
        where ends .builder.target.values
    {
        switch value.kind
        {
        case .Constant:
            let zero = .builder.constant(.I64, 0)
            return {first: zero, second: zero}

        case .Data:

            // Nothing changes the text of a string, which holds no address.
            let kind      = .program.types.storageKind(value.type)
            let isDynamic = TypeTable.isDynamic(kind)
            let first     = kind == .String ? .builder.constantAddress(value.bits) : .builder.compute(.GlobalAddress, .I64, imm: value.bits)
            return {first: first, second: .builder.compute(isDynamic ? .GlobalAddress : .Const, .I64, imm: value.count)}

        case .Value:
            return {first: value.first, second: value.second}

        case .Place:
            let first  = .builder.load(.I64, value.first, value.bits)
            let second = .builder.load(.I64, value.first, value.bits + 8)
            if not TypeTable.isDynamic(.program.types.storageKind(value.type))
            {
                discard .builder.markCount(second)
            }

            return {first: first, second: second}

        default:
            let none = .builder.newValue(.I64)
            return {first: none, second: none}
        }
    }

    // Returns the place of an aggregate, whose constants are in the module data.
    mtd placeOf(value: Operand)->Operand
    {
        if value.kind != .Data
        {
            // Only null makes a constant out of what is in memory.
            return value.kind == .Constant and .isAggregate(value.type)
                   ? Operand.place(value.type, .builder.compute(.GlobalAddress, .I64, imm: nullClosure(.program)))
                   : value
        }

        let isFixed = isVector(.program, value.type)
        return Operand.place(value.type, isFixed ? .builder.constantAddress(value.bits) : .builder.compute(.GlobalAddress, .I64, imm: value.bits))
    }

    // Returns the address of a value in memory.
    mtd addressOf(value: Operand)->IrValue
        where ends .builder.guards
        where ends .builder.marks.ranges
        where ends .builder.target.code
        where ends .builder.target.values
    {
        let place = .placeOf(value)
        return .builder.addressAt(place.first, place.bits)
    }

    // Reads a value into registers of its own, unless it is constant or an aggregate.
    //
    // Later changes of the variable it comes from do not affect the result.
    mtd detach(value: Operand)->Operand
        where ends .builder.guards
        where ends .builder.marks.counts
        where ends .builder.marks.ranges
        where ends .builder.target.code
        where ends .builder.target.values
    {
        if value.isKnown() or not value.isValue() or .isAggregate(value.type)
        {
            return value
        }

        var result = Operand.value(value.type, 0)
        result.flags = value.flags & .Checked
        if .isPair(value.type)
        {
            let parts = .pair(value)
            result.first  = value.flags & .Variable ? .copied(parts.first) : parts.first
            result.second = value.flags & .Variable ? .copied(parts.second) : parts.second
            return result
        }

        let first = .scalar(value)
        result.first = value.flags & .Variable ? .copied(first) : first
        return result
    }

    private mtd copied(value: IrValue)->IrValue
    {
        return .builder.compute(.Copy, .builder.target.values[value], value)
    }

    // Reserves memory for a value of type `type`, whose content is not set.
    mtd addStorage(type: TypeId)->Operand
    {
        let record  = .typeOf(type)
        let address = .builder.addSlot(record.size, Math.max(cast(u32, record.align), 1))
        .builder.markType(address, type)
        if .program.machine.isDevice
        {
            // A device has no bytes there, only values of these types.
            .builder.target.slots.backPtr().layout = localLayoutOf(.program, type)
        }

        return Operand.place(type, address, flags: .Temporary)
    }

    // Returns the array whose elements something can write, which is never in the constants.
    //
    // The function is written again with a place for each of its arrays.
    mtd lent(value: Operand)->Operand
    {
        if value.kind != .Data or not (value.flags & .Let)
        {
            return value
        }

        .lendsLets = true
        let copy = .addStorage(value.type)
        .store(copy, value)
        return copy
    }

    // Writes `value`, already of the type of `target`, in the place `target`.
    mtd store(target: Operand, value: Operand)
    {
        if value.isError() or target.isError()
        {
            return
        }

        if target.kind == .Value
        {
            if .isPair(target.type)
            {
                // Both are read before either is written: they can come from the same variable.
                let parts = .pair(value)
                .builder.copyTo(target.first, parts.first)
                .builder.copyTo(target.second, parts.second)
                updateShown(me, target)
                return
            }

            let given = .scalar(value)
            .builder.copyTo(target.first, given)
            if .builder.marks.encoded.contains(given)
            {
                .builder.marks.encoded.add(target.first)
            }

            updateShown(me, target)
            return
        }

        if .isAggregate(target.type)
        {
            if holdsIdentity(ref .program.types, target.type)
            {
                storeWithIdentity(me, target, value)
                return
            }

            let source = .placeOf(value)
            let size   = .sizeOf(target.type)
            if .program.machine.hasLanes
            {
                copyFields(me, target, value.kind == .Data ? value : source)
            }
            else if isVector(.program, target.type) and size < 16
            {
                storeSmallVector(me, target, value)
            }
            else if isVector(.program, target.type)
            {
                .builder.copyVector(target.first, target.bits, source.first, source.bits, size)
            }
            else
            {
                .builder.copyMemory(target.first, target.bits, source.first, source.bits, size)
            }

            return
        }

        if .isPair(target.type)
        {
            let parts = .pair(value)
            .builder.store(.I64, target.first, target.bits, parts.first)
            .builder.store(.I64, target.first, target.bits + 8, parts.second)
            return
        }

        // The number that tells which object it is shows nothing where it is kept.
        let type  = .irType(target.type)
        var given = .scalar(value)
        if type == .I64 and
           target.local == 0 and
           .builder.marks.encoded.contains(given) and
           isNumber(.program, target.type)
        {
            given = .builder.markCount(.builder.compute(.Copy, .I64, given))
        }

        .builder.store(type, target.first, target.bits, given)
    }

    // Writes a constant, already of the type of the place, in the module data.
    mtd storeData(offset: u64, value: Operand)
    {
        let size = .sizeOf(value.type)
        if value.kind == .Function
        {
            .program.relocate(offset, value.first, true)
            .noteFunction(value.first)
            return
        }

        if value.kind == .Constant
        {
            if .isAggregate(value.type)
            {
                // The data is still empty.
                return
            }

            .program.writeData(offset, size, .machineBits(value))
            return
        }

        if .isAggregate(value.type)
        {
            let code = .kindOf(value.type) == .Closure ? .program.relocationAt(value.bits) : null
            if code != null and code.isFunction
            {
                .noteFunction(cast(u32, code.target))
            }

            .program.copyData(offset, value.bits, size)
            return
        }

        if .isPair(value.type)
        {
            .program.relocate(offset, value.bits)
            if TypeTable.isDynamic(.kindOf(value.type))
            {
                .program.relocate(offset + 8, value.count)
                return
            }

            .program.writeData(offset + 8, 8, value.count)
            return
        }

        .program.relocate(offset, value.bits)
    }

    // Remembers that a constant of a strict source names a function, for [[checkDataFunctions]].
    private mtd noteFunction(target: u32)
    {
        if .program.units[.unit].isStrict
        {
            .program.dataFunctions.add({.unit, .builder.position, target, .program.expansion != 0 or instanceOf(.program, .parent) != 0})
        }
    }

    // Reads a constant of type `type` from the module data.
    mtd const loadData(type: TypeId, offset: u64)->Operand
    {
        if .isAggregate(type)
        {
            let isNull = .kindOf(type) == .Closure and .program.relocationAt(offset) == null
            return isNull ? Operand.constant(type, 0) : Operand.data(type, offset)
        }

        let relocation = .program.relocationAt(offset)
        if .isPair(type)
        {
            // The second word of an `any` is the address of a description.
            let info  = .program.relocationAt(offset + 8)
            let count = info != null ? info.target : .program.readData(offset + 8, 8)
            if relocation == null
            {
                return count == 0 and .typeOf(type).flags & .Maybe
                       ? Operand.constant(type, 0)
                       : Operand.data(type, 0, count)
            }

            return Operand.data(type, relocation.target, count)
        }

        if relocation != null
        {
            if relocation.isFunction
            {
                return {kind: .Function, type: type, first: cast(u32, relocation.target)}
            }

            return Operand.data(type, relocation.target)
        }

        let bits = .program.readData(offset, .sizeOf(type))
        let kind = .program.types.storageKind(type)
        if kind == .F32
        {
            return Operand.float(type, widenBits(cast(u32, bits)))
        }

        return Operand.constant(type, TypeTable.isInteger(kind) ? canonicalBits(kind, bits) : bits)
    }
}

// Returns the machine type of the values of a scalar kind.
func irTypeOf(kind: TypeKind)->IrType
{
    switch kind
    {
    case .Bool, .S8, .U8:     return .I8
    case .S16, .U16:          return .I16
    case .Rune, .S32, .U32, .CharacterLiteral: return .I32
    case .F32:                return .F32
    case .F64, .FloatLiteral: return .F64
    default:                  return .I64
    }
}
