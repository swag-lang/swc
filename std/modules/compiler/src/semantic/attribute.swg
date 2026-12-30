#global internal
#global namespace Semantic

using Core

// Names the mistakes the code can detect. The values are those of `Swag.SafetyWhat`.
//
// Where a declaration or a body holds its checks, the high half tells which ones the analysis of the
// values looks for, as `Swag.Sanity` states: see [[Compiler.Semantic.sanityOf]].
#[Swag.EnumFlags]
enum SafetyChecks: u32
{
    Zero        = 0x0000
    BoundCheck  = 0x0001     // Indices and ranges
    Overflow    = 0x0002     // Integer arithmetic, shifts and conversions
    Math        = 0x0004     // Integer divisions by zero
    DynCast     = 0x0008     // Conversions from a type known at run time
    Switch      = 0x0010     // Values no section of a `switch` accepts
    Bool        = 0x0020     // `bool` that is neither `true` nor `false`
    NaN         = 0x0040     // Float operations on `NaN`
    Unreachable = 0x0080     // `unreachable`
    Null        = 0x0100     // Uses of a null pointer
    Memory      = 0x0200     // Uses of memory that was released
    Expect      = 0x0400     // `!` and `unwrap` applied to `null`
    Lifecycle   = 0x0800     // Uses of a value that was moved or dropped, whose bytes are then replaced
    Assert      = 0x1000     // `Swag.assert`
    Assume      = 0x2000     // `assume`
    ValueBorrow = 0x4000     // Writes to a value that a call is using
    All         = 0xFFFF
}

// Returns the static checks that `checks` holds, or places them where it does.
#[Swag.Inline]
{
    func sanityOf(checks: SafetyChecks)->SafetyChecks => cast(SafetyChecks, cast(u32, checks) >> 16)
    func asSanity(checks: SafetyChecks)->SafetyChecks => cast(SafetyChecks, cast(u32, checks & .All) << 16)
}

// States what the attributes of a declaration change.
#[Swag.EnumFlags]
enum AttributeFlags: u32
{
    Zero         = 0x00
    Flags        = 0x01           // `Swag.EnumFlags`
    Strict       = 0x02           // `Swag.Strict`
    Discardable  = 0x04           // `Swag.Discardable`
    Distinct     = 0x08           // `Swag.NoDuplicate`
    Open         = 0x10           // `Swag.Incomplete`
    Propagate    = 0x20           // `Swag.Propagate`
    NoInline     = 0x40           // `Swag.NoInline`
    NoCopy       = 0x80           // `Swag.NoCopy`
    Inline       = 0x100          // `Swag.Inline`
    StrictFloat  = 0x200          // `Swag.StrictFloat`, which the declarations inside inherit
    DynCast      = 0x400          // `Swag.DynCast`
    Methods      = 0x800          // `Swag.ExportType` with the methods
    Reflect      = 0x1000         // `Swag.ReflectPublic`
    Macro        = 0x2000         // `Swag.Macro`
    Mixin        = 0x4000         // `Swag.Mixin`
    CalleeReturn = 0x8000         // `Swag.CalleeReturn`
    Native       = 0x10000        // `Swag.CallingConvention(.C)`, which the declarations inside inherit
    NoReturn     = 0x20000        // `Swag.NoReturn`
    Implicit     = 0x40000        // `Swag.Implicit`
    Commutative  = 0x80000        // `Swag.Commutative`
    Multi        = 0x100000       // `Swag.AttrMulti`
    Equals       = 0x200000       // `Swag.Operators(opEquals)`
    Compare      = 0x400000       // `Swag.Operators(opCompare)`
    Signal       = 0x1000000      // `Swag.Signal`, with `NoCopy`
    Windows      = 0x800000       // `Swag.CallingConvention(.WindowsX64)`, with `Native`, for a program of another system
    Compiler     = 0x2000000      // `Swag.Compiler`
    ConstExpr    = 0x4000000      // `Swag.ConstExpr` of a function
    FullInit     = 0x8000000      // `Swag.FullInit`
    Opaque       = 0x10000000     // `Swag.Opaque`
    StrictSafety = 0x20000000     // `Swag.StrictSafety`, which is then in [[Compiler.Semantic.SourceUnit.isStrict]]
    Trusted      = 0x40000000     // `Swag.Trusted`
    NeverLocks   = 0x80000000     // `Swag.NeverLocks`, which is then in [[Compiler.Semantic.SourceUnit.neverLocks]]
}

// The functions whose code is written again at each call.
const Expanded = AttributeFlags.Macro | .Mixin

// Names a calling convention.
enum Convention: u8
{
    Swag        // That of the functions of the program
    C           // That of the C library of the system
    Windows     // Microsoft x64
    Unknown     // None of them
}

// Tells where a function without a body comes from, as `Swag.Foreign` states it.
struct ForeignOrigin
{
    library:    NameId         // Shared library that holds it, or zero
    symbol:     NameId         // Name in the library, or zero for the name of the function
    archive:    NameId         // Archive that holds it for a file, or zero
    convention: Convention     // How it is called
    isStated:   bool           // `Swag.Foreign` gives the convention itself, and nothing around it changes it
}

// Holds the attributes of a declaration.
//
// Every symbol and every function has them, so that what few declarations receive is apart.
struct Attributes
{
    flags:    AttributeFlags     // What the declaration alone receives
    checks:   SafetyChecks       // Checks of its code, which the declarations inside inherit
    warnings: WarningLevels      // Levels of the warnings, which the declarations inside inherit
    uses:     u32                // Last of them in [[Compiler.Semantic.Program.attributeUses]] plus one, or zero
    rare:     u32                // Place of the others in [[Compiler.Semantic.Program.rareAttributes]], or zero for none
}

// Holds what few declarations receive.
struct RareAttributes
{
    asked:    SafetyChecks        // Checks of [[Compiler.Semantic.Attributes]] that an attribute asks for
    align:    u32                 // Least alignment, or zero
    pack:     u32                 // Largest alignment of the fields, or zero
    shares:   NameId              // Field whose place a field takes, or zero
    commutes: u32                 // Operators of `Swag.Commutative`, one bit each, or zero for all
    foreign:  u32                 // Place of the origin in [[Compiler.Semantic.Program.origins]] plus one, or zero
    usage:    AttributeTarget     // What an attribute accepts, as `Swag.AttrUsage` states it
    danger:   NameId              // Text of `Swag.NeedsTrust`, or zero
}

impl Program
{
    // Returns what `attributes` holds that few declarations receive.
    #[Swag.Inline]
    mtd const rareOf(attributes: *const Attributes)->*const RareAttributes => ref .rareAttributes[attributes.rare]

    // Returns the same to change it, for these attributes alone.
    mtd changeRare(attributes: *Attributes)->*RareAttributes
        where ends .rareAttributes
    {
        let copied = .rareAttributes[attributes.rare]
        .rareAttributes.add(copied)
        attributes.rare = cast(u32, .rareAttributes.count - 1)
        return .rareAttributes.backPtr()
    }
}

// Names what an attribute can be written in front of.
#[Swag.EnumFlags]
enum AttributeTarget: u16
{
    Zero      = 0x000
    Enum      = 0x001
    EnumValue = 0x002
    Field     = 0x004
    Global    = 0x008
    Struct    = 0x010
    Function  = 0x020
    Constant  = 0x040
    Alias     = 0x080
    File      = 0x100
    Block     = 0x200      // Statements, or a list of declarations
    Other     = 0x400      // Any other declaration
    Local     = 0x800      // A local variable
    List      = 0x1000     // A list of declarations, each of which receives what it accepts
    Parameter = 0x2000     // A parameter of a function
    All       = 0x3FFF
}

// Names what an attribute does here.
private enum AttributeEffect: u8
{
    None            // Nothing: it guides the optimizer, the documentation, or a check made elsewhere
    Flag            // Sets a flag
    Switch          // Nothing, but takes a `bool`
    Safety          // Changes the checks
    Sanity          // Changes what the analysis of the values looks for
    Align           // Sets the least alignment
    Pack            // Sets the largest alignment of the fields
    Offset          // Places a field over another one
    Warning         // Changes the level of a warning
    Export          // Adds to the description of a type
    Commutes        // Tells which operators accept their operands in the other order
    Convention      // Chooses how the machine code is called
    Operators       // Tells which operators the compiler writes
    Usage           // Tells what an attribute can be written in front of
    Foreign         // Tells where a function without a body comes from
    Text            // Takes texts, and changes nothing in the program
    Unsupported     // Has a meaning that this compiler does not implement
}

struct KnownAttribute
{
    name:    string
    targets: AttributeTarget
    effect:  AttributeEffect
    flag:    AttributeFlags = .Zero
}

const KnownAttributes: [?] KnownAttribute =
    [
        {"EnumFlags", .Enum, .Flag, .Flags},
        {"NoDuplicate", .Enum, .Flag, .Distinct},
        {"Strict", .Alias, .Flag, .Strict},
        {"Discardable", .Function, .Flag, .Discardable},
        {"Safety", .All, .Safety},
        {"Align", .Field | .Struct, .Align},
        {"Pack", .Struct, .Pack},
        {"Offset", .Field, .Offset},
        {"CallingConvention", .Function | .Struct | .Field | .Alias | .File | .Block, .Convention},
        {"Inline", .Function, .Flag, .Inline},
        {"NoInline", .Function, .Flag, .NoInline},
        {"ConstExpr", .Function | .Struct, .Flag, .ConstExpr},
        {"ReadOnly", .Function, .None},
        {"Implicit", .Function, .Flag, .Implicit},
        {"Commutative", .Function, .Commutes, .Commutative},
        {"FullInit", .Function, .Flag, .FullInit},
        {"TestTag", .Function, .None},
        {"Incomplete", .Enum | .File, .Flag, .Open},
        {"Extensible", .Enum, .None},
        {"Optimize", .Function | .File | .Block, .Switch},
        {"StrictFloat", .Function | .File | .Block, .Flag, .StrictFloat},
        {"Warning", .All, .Warning},
        {"Sanity", .All, .Sanity},
        {"NoDoc", .All, .None},
        {"Opaque", .Struct, .Flag, .Opaque},
        {"ExportType", .Struct, .Export},
        {"ReflectPublic", .Struct, .Flag, .Reflect},
        {"Compiler", .Function | .Constant | .Global, .Flag, .Compiler},
        {"Named", .Parameter, .None},
        {"Using", .All, .None},
        {"Macro", .Function, .Flag, .Macro},
        {"Mixin", .Function, .Flag, .Mixin},
        {"CalleeReturn", .Function, .Flag, .CalleeReturn},
        {"NoReturn", .Function, .Flag, .NoReturn},
        {"Foreign", .Function, .Foreign},
        {"BorrowSummary", .Function, .None},
        {"Propagate", .Function, .Flag, .Propagate},
        {"Deprecated", .Function | .Struct | .Enum | .EnumValue, .Text},
        {"NoCopy", .Struct, .Flag, .NoCopy},
        {"Signal", .Struct, .Flag, .NoCopy | .Signal},
        {"DynCast", .Struct, .Flag, .DynCast},
        {"Operators", .Struct, .Operators},
        {"OperatorIgnore", .Field, .None},
        {"Owns", .Field, .None},
        {"View", .Field, .None},
        {"Up", .Field, .None},
        {"SelfContained", .Other, .None},
        {"Level", .Field | .Global | .Local | .Parameter, .Text},
        {"LevelOrder", .File, .None},
        {"GuardedBy", .Field | .Global, .Text},
        {"BoundTo", .Field | .Global, .Text},
        {"StrictSafety", .File, .Flag, .StrictSafety},
        {"NeverLocks", .File, .Flag, .NeverLocks},
        {"EndsGroup", .Function, .None},
        {"Trusted", .Function | .Block, .Text},
        {"NeedsTrust", .Function, .Text},
        {"PrintMicro", .Function | .Struct | .File, .Text},
        {"PrintAst", .Function | .Struct | .File, .Text},
        {"AttrUsage", .Other, .Usage},
        {"AttrMulti", .Other, .Flag, .Multi}]

// The attributes that a declaration can receive more than once.
private const RepeatedAttributes = ["Optimize", "Safety", "Sanity", "Warning"]

private func canRepeat(name: string)->bool
{
    for item in RepeatedAttributes where item == name
    {
        return true
    }

    return false
}

// Converts the options of a program.
func checksOf(options: SafetyOptions)->SafetyChecks
{
    var result = SafetyChecks.Unreachable | asSanity(.All)
    result |= options.overflow ? .Overflow : .Zero
    result |= options.bounds ? SafetyChecks.BoundCheck | .DynCast | .Switch | .Bool | .NaN | .Memory : .Zero
    result |= options.math ? .Math : .Zero
    result |= options.nullness ? SafetyChecks.Null | .Expect | .Assume : .Zero
    result |= options.asserts ? .Assert : .Zero
    result |= options.cases ? .Switch : .Zero
    result |= options.borrows ? .ValueBorrow : .Zero
    return result
}

// Returns the bits of a value of `Swag.SafetyWhat`.
private func checksNamed(text: string, result: *SafetyChecks)->bool
{
    switch text
    {
    case "BoundCheck":  deref result = .BoundCheck
    case "Overflow":    deref result = .Overflow
    case "Math":        deref result = .Math
    case "DynCast":     deref result = .DynCast
    case "Switch":      deref result = .Switch
    case "Bool":        deref result = .Bool
    case "NaN":         deref result = .NaN
    case "Unreachable": deref result = .Unreachable
    case "Null":        deref result = .Null
    case "Memory":      deref result = .Memory
    case "Expect":      deref result = .Expect
    case "Lifecycle":   deref result = .Lifecycle
    case "Assert":      deref result = .Assert
    case "Assume":      deref result = .Assume
    case "ValueBorrow": deref result = .ValueBorrow
    case "All":         deref result = .All
    case "None":        deref result = .Zero
    default:            return false
    }

    return true
}

// Reads a list of attributes, on top of those that the declaration inherits.
//
// `place` is the scope where the names of the list are looked up.
func readAttributes(program: *Program, unit: u32, node: NodeId, target: AttributeTarget, base: Attributes, place: SymbolId)->Attributes
{
    let tree   = program.treeOf(unit)
    var result = base
    var group  = node
    while tree.kindOf(group) == .AttributeList and tree.child(group, Slot.AttributeList.Body) != 0
    {
        group = tree.child(group, Slot.AttributeList.Body)
    }

    for item in tree.childList(node, Slot.AttributeList.Children)
    {
        var name = tree.kindOf(item) == .Attribute ? tree.child(item, Slot.Attribute.Call) : item
        var call = 0_u32
        if tree.kindOf(name) == .CallExpr
        {
            call = name
            name = tree.child(name, Slot.CallExpr.Callee)
        }

        var use = AttributeUse{unit: unit, item: item, name: name, call: call, group: group, place: place, target: target}
        if tree.kindOf(name) == .MemberAccessExpr
        {
            name = tree.child(name, Slot.MemberAccessExpr.Name)
        }

        readAttribute(program, unit, item, name, call, target, ref result, use)
    }

    return result
}

private func noteRuntime(program: *Program, name: string)
{
    let space = program.find(RootSymbol, program.names.intern("Swag"))
    let id    = program.names.intern(name)
    if program.quiet != 0 or program.find(space, id) == 0 and not loadMissing(program, space, name)
    {
        return
    }

    let symbol = program.find(space, id)
    if symbol != 0
    {
        program.reportToken(program.symbols[symbol].unit, .SemaNoteAttributeDeclaredUsage, program.symbols[symbol].token)
    }
}

// Checks that a trusted block says why it is right, or a function why it is dangerous.
private func checkReason(program: *Program, unit: u32, item: NodeId, list: [..] const u32, name: string)
{
    let tree    = program.treeOf(unit)
    var isEmpty = list.count != 1
    if not isEmpty and tree.kindOf(list[0]) == .StringLiteral
    {
        isEmpty = true
        for letter in program.tokenText(unit, tree.node(list[0]).token) where letter != '"' and letter != ' '
        {
            isEmpty = false
        }
    }

    if isEmpty
    {
        let place = list.count == 1 ? list[0] : item
        if name == "Trusted"
        {
            program.report(unit, .SemaErrTrustedNeedsReason, place)
        }
        else
        {
            program.report(unit, .SemaErrTrustedNeedsReason, place, {"sym", name})
        }
    }
}

private func readAttribute(program: *Program, unit: u32, item, name, call: NodeId, target: AttributeTarget, result: *Attributes, use: AttributeUse)
{
    let tree = program.treeOf(unit)
    let text = program.tokenText(unit, tree.node(name).token)
    let full = Format.toString("Swag.%", text)
    var list: [..] const u32 = []
    if call != 0
    {
        list = tree.childList(call, Slot.CallExpr.Arguments)
    }

    // Any other prefix is that of an attribute of the program.
    let isPrefixed = tree.kindOf(use.name) == .MemberAccessExpr
    let isBuiltin  = isPrefixed and program.tokenText(unit, tree.node(name).token - 2) == "Swag"
    var known: maybe *const KnownAttribute = null
    for ref attribute in KnownAttributes where attribute.name == text and (isBuiltin or not isPrefixed)
    {
        known = attribute
        if attribute.targets & target != .Zero
        {
            break
        }
    }

    if known == null
    {
        if isBuiltin and (text == "Shader" or text == "ShaderField" or text == "Workgroup" or text == "StageInput" or text == "EarlyDepthTest" or text == "Specialize")
        {
            var member = text
            if text == "Shader" or text == "ShaderField"
            {
                member = list.count != 0 ? program.tokenText(unit, lastToken(program, unit, list[0])) : text == "Shader" ? "Compute" : "Smooth"
            }

            let replacement = text == "Workgroup" ? String.from("the group dimensions on the stage, as in Swag.Shader.Compute(8, 8)") : Format.toString("Swag.Shader.%", member)
            program.report(unit, .SemaErrShaderAttributeMoved, name, {"sym", full}, {"what", replacement})
            return
        }

        if isBuiltin
        {
            program.report(unit, .SemaErrUnknownSymbol, name, {"what", "namespace"}, {"type", "Swag"}, {"sym", text})
            return
        }

        recordUse(program, use, true, result)
        return
    }

    if known.targets & target == .Zero and target != .List
    {
        if not isPrefixed
        {
            // The program can have one of the same name.
            recordUse(program, use, true, result)
            return
        }

        program.report(unit, .SemaErrAttributeUsage, item, {"sym", full}, {"what", nameOfTarget(target)})
        noteRuntime(program, text)
        return
    }

    var added = use
    added.known = program.names.intern(text)
    recordUse(program, added, canRepeat(text), result)
    var isRead = true
    switch known.effect
    {
    case .None:
        break

    case .Flag:
        result.flags |= known.flag
        const Modes = AttributeFlags.Inline | Expanded
        let modes = result.flags & Modes
        if known.flag & Modes != .Zero and modes != known.flag
        {
            program.report(unit, .SemaErrAttributeInlineMacroMixinConflict, item)
        }

        const Split = AttributeFlags.Inline | .NoInline
        if known.flag & Split != .Zero and result.flags & Split == Split
        {
            program.report(unit, .SemaErrAttributeInlineNoinlineConflict, item)
        }

        const Written = AttributeFlags.Propagate | Expanded
        if known.flag & Written != .Zero and
           result.flags & .Propagate and
           result.flags & Expanded != .Zero
        {
            program.report(unit, .SemaErrAttributePropagateMacroMixinConflict, item)
        }

    case .Switch:
        if list.count == 1
        {
            var body    = Body.forConstants(program, unit, program.units[unit].place)
            let value   = evaluateValue(ref body, list[0], Native.Bool)
            let context = CastContext{role: .Argument, name: program.names.intern("level"), callee: program.names.intern(text), index: 1}
            discard convert(ref body, value, Native.Bool, list[0], context)
        }

    case .Text:
        var body = Body.forConstants(program, unit, program.units[unit].place)
        for argument, i in list
        {
            let isNull  = tree.kindOf(argument) == .NullLiteral and text == "Deprecated"
            let value   = isNull ? Operand.error() : evaluateValue(ref body, argument, Native.String)
            let param   = text == "Deprecated" ? "msg" : text == "Trusted" or text == "NeedsTrust" ? "reason" : "stages"
            let context = CastContext{role: .Argument, name: program.names.intern(param), callee: program.names.intern(text), index: cast(u32, i) + 1}
            let known   = value.isError() ? value : convert(ref body, value, Native.String, argument, context)
            if text == "NeedsTrust" and known.kind == .Data
            {
                program.changeRare(result).danger = program.names.intern(program.dataText(known))
            }
        }

        if text == "Trusted"
        {
            result.flags |= .Trusted
        }

        if text == "Trusted" or text == "NeedsTrust"
        {
            checkReason(program, unit, item, list, text)
        }

    case .Safety:
        isRead = readSafety(program, unit, list, false, result)

    case .Sanity:
        isRead = readSafety(program, unit, list, true, result)

    case .Warning:
        isRead = readWarning(program, unit, list, result)

    case .Export:

        // What the methods are is the only choice that changes something.
        for argument in list
        {
            for token in tree.node(argument).token to lastToken(program, unit, argument)
            {
                let word = program.tokenText(unit, token)
                result.flags |= word == "Methods" or word == "All" ? .Methods : .Zero
            }
        }

    case .Convention:
        let convention = list.count == 1 ? readConvention(program, unit, list[0]) : Convention.Swag
        if convention == .Unknown
        {
            program.report(unit, .SemaErrCallingConventionInvalidCallconv, list[0])
            return
        }

        // It is the one of C on Windows.
        isRead       = list.count == 1
        result.flags &= ~(AttributeFlags.Native | .Windows)
        result.flags |= convention != .Swag ? .Native : .Zero
        result.flags |= convention == .Windows and program.system != .Windows ? .Windows : .Zero
        let foreign = program.rareOf(result).foreign
        if foreign != 0 and not program.origins[foreign - 1].isStated
        {
            // `Swag.Foreign` can come first. The other declarations of its scope keep what it says.
            var origin = #copy program.origins[foreign - 1]
            origin.convention = conventionAround(result.flags)
            program.origins.add(origin)
            program.changeRare(result).foreign = cast(u32, program.origins.count)
        }

    case .Foreign:
        isRead = readForeign(program, unit, list, result)

    case .Operators:
        isRead = readOperators(program, unit, list, result)

    case .Usage:
        isRead = list.count == 1 and readUsage(program, unit, list[0], result)

    case .Commutes:
        result.flags |= known.flag
        for argument in list
        {
            let word   = program.tokenText(unit, lastToken(program, unit, argument))
            let number = operatorNamed(word)
            if number == NoValue or tree.kindOf(argument) != .AutoMemberAccessExpr and tree.kindOf(argument) != .MemberAccessExpr
            {
                var body    = Body.forConstants(program, unit, program.units[unit].place)
                let type    = runtimeType(program, "Operator")
                let value   = evaluateValue(ref body, argument, type)
                let context = CastContext{role: .Argument, name: program.names.intern("operators"), callee: program.names.intern(text), index: 1}
                discard value.isError() ? value : convert(ref body, value, type, argument, context)
                continue
            }

            program.changeRare(result).commutes |= 1_u32 << number
        }

    case .Align, .Pack:
        let value = list.count == 1 ? readNumber(program, unit, list[0]) : 0_u32
        isRead = value != 0 and value <= (known.effect == .Align ? 4096 : 64) and value & (value - 1) == 0
        let rare = program.changeRare(result)
        if known.effect == .Align
        {
            rare.align = value
        }
        else
        {
            rare.pack = value
        }

    case .Offset:
        isRead = list.count == 1 and tree.kindOf(list[0]) == .StringLiteral
        if isRead
        {
            let quoted = program.tokenText(unit, tree.node(list[0]).token)
            program.changeRare(result).shares = program.names.intern(quoted[1 until quoted.count - 1])
        }

    case .Unsupported:

        // The runtime only uses what the compiler takes into account.
        isRead       = program.units[unit].isOwn
        result.flags |= isRead and text == "DynCast" ? .DynCast : .Zero
    }

    if not isRead
    {
        let what = Format.toString(list.count != 0 ? "the attribute '%' with these arguments" : "the attribute '%'", full)
        program.report(unit, .SemaErrNotSupported, item, {"what", what})
    }
}

// Reads the name of a value of `Swag.CallConv`.
private func readConvention(program: *Program, unit: u32, node: NodeId)->Convention
{
    switch program.tokenText(unit, lastToken(program, unit, node))
    {
    case "Swag":       return .Swag
    case "C":          return .C
    case "WindowsX64": return .Windows
    default:           return .Unknown
    }
}

// Returns the convention that `Swag.CallingConvention` gives to what is declared with these flags.
private func conventionAround(flags: AttributeFlags)->Convention
{
    return not (flags & .Native) ? .Swag : flags & .Windows ? Convention.Windows : .C
}

// Returns whether a name to link is that of an archive or of an object.
func isLinkedFile(name: string)->bool
{
    for extension in [".a", ".o", ".lib", ".obj"] where Utf8.endsWith(cast([..] const u8, name), extension, .Latin1NoCase)
    {
        return true
    }

    return false
}

// Reads the arguments of `Swag.Foreign`, and returns whether this compiler understands them.
private func readForeign(program: *Program, unit: u32, list: [..] const u32, result: *Attributes)->bool
{
    let tree   = program.treeOf(unit)
    var origin = ForeignOrigin{convention: conventionAround(result.flags)}
    for argument, i in list
    {
        const Names = ["module", "function", "link", "callconv", "fwdMoveFunction"]
        let isNamed = tree.kindOf(argument) == .NamedArgument
        let value   = isNamed ? tree.child(argument, Slot.NamedArgument.Value) : argument
        if not isNamed and i >= Names.count
        {
            return false
        }

        let name = isNamed ? program.tokenText(unit, tree.node(argument).token) : Names[i]
        if name == "callconv"
        {
            origin.convention = readConvention(program, unit, value)
            origin.isStated   = true
            if origin.convention == .Unknown
            {
                program.report(unit, .SemaErrForeignInvalidCallconv, value)

                // Nothing is written for a function of the system before a call, so its library is not asked for.
                origin.convention = .C
            }

            continue
        }

        if tree.kindOf(value) != .StringLiteral
        {
            return false
        }

        let quoted = program.tokenText(unit, tree.node(value).token)
        let text   = quoted[1 until quoted.count - 1]
        switch name
        {
        case "module":   origin.library = text.count ? program.names.intern(text) : 0
        case "function": origin.symbol = text.count ? program.names.intern(text) : 0

        // The name of an import library means nothing: the program finds its libraries by itself.
        case "link": origin.archive = isLinkedFile(text) ? program.names.intern(text) : 0
        default:     return false
        }
    }

    // Both names mean the same thing for a program that runs on this system.
    if origin.convention == .Windows and program.system == .Windows
    {
        origin.convention = .C
    }

    program.origins.add(origin)
    program.changeRare(result).foreign = cast(u32, program.origins.count)
    return true
}

func nameOfTarget(target: AttributeTarget)->string
{
    switch target
    {
    case .Enum:      return "an enum"
    case .EnumValue: return "an enum value"
    case .Field:     return "a struct field"
    case .Global:    return "a global variable"
    case .Struct:    return "a struct"
    case .Function:  return "a function"
    case .Constant:  return "a constant"
    case .Alias:     return "an alias"
    case .File:      return "a file"
    case .Block:     return "a block"
    case .Local:     return "a local variable"
    case .Parameter: return "a function parameter"
    default:         return "this declaration"
    }
}

// Returns the last token of a name such as `Swag.SafetyWhat.Overflow`.
func lastToken(program: *const Program, unit: u32, node: NodeId)->TokenId
{
    let tree = program.treeOf(unit)
    switch tree.kindOf(node)
    {
    case .MemberAccessExpr:     return tree.node(tree.child(node, Slot.MemberAccessExpr.Name)).token
    case .AutoMemberAccessExpr: return tree.node(tree.child(node, Slot.AutoMemberAccessExpr.Name)).token
    default: return tree.node(node).token
    }
}

// Reads the names of `Swag.AttributeUsage`, joined with `|`.
private func readUsage(program: *Program, unit: u32, node: NodeId, result: *Attributes)->bool
{
    let tree = program.treeOf(unit)
    switch tree.kindOf(node)
    {
    case .ParenExpr:
        return readUsage(program, unit, tree.slot(node, 0), result)

    case .BinaryExpr:
        return program.tokenKind(unit, tree.node(node).token) == .SymPipe and
               readUsage(program, unit, tree.child(node, Slot.BinaryExpr.Left), result) and
               readUsage(program, unit, tree.child(node, Slot.BinaryExpr.Right), result)

    case .Identifier, .MemberAccessExpr, .AutoMemberAccessExpr:
        break

    default:
        return false
    }

    var added: AttributeTarget
    switch program.tokenText(unit, lastToken(program, unit, node))
    {
    case "Enum":              added = .Enum
    case "EnumValue":         added = .EnumValue
    case "StructVariable":    added = .Field
    case "GlobalVariable":    added = .Global
    case "Variable":          added = AttributeTarget.Field | .Global | .Local | .Parameter
    case "Struct":            added = .Struct
    case "Function":          added = .Function
    case "FunctionParameter": added = .Parameter
    case "File":              added = .File
    case "Constant":          added = .Constant
    case "Alias":             added = .Alias
    case "Scope":             added = .Block
    case "Multi":             result.flags |= .Multi
    case "All":               added = AttributeTarget.All & ~AttributeTarget.File
    default:                  return false
    }

    if added != .Zero
    {
        program.changeRare(result).usage |= added
    }

    return true
}

// Reads `Swag.Safety(what, isEnabled)`, or `Swag.Sanity` when `isStatic`, whose arguments are written as names here.
private func readSafety(program: *Program, unit: u32, list: [..] const u32, isStatic: bool, result: *Attributes)->bool
{
    let tree = program.treeOf(unit)
    var what: SafetyChecks
    if list.count != 2 or not readChecks(program, unit, list[0], ref what)
    {
        return false
    }

    var isEnabled = program.tokenText(unit, tree.node(list[1]).token) == "true"
    if tree.kindOf(list[1]) != .BoolLiteral
    {
        var body  = Body.forConstants(program, unit, program.units[unit].place)
        let value = convert(ref body, evaluateConstant(ref body, list[1], Native.Bool, 0), Native.Bool, list[1])
        isEnabled = value.bits != 0
    }

    if isStatic
    {
        what = asSanity(what)
    }

    result.checks = isEnabled ? result.checks | what : result.checks & ~what
    let asked  = program.rareOf(result).asked
    let wanted = isEnabled ? asked | what : asked & ~what
    if wanted != asked
    {
        program.changeRare(result).asked = wanted
    }

    return true
}

// Reads `Swag.Warning("name|name", level)`, likewise.
private func readWarning(program: *Program, unit: u32, list: [..] const u32, result: *Attributes)->bool
{
    let tree = program.treeOf(unit)
    if list.count != 2 or tree.kindOf(list[0]) != .StringLiteral
    {
        return false
    }

    var level: WarningLevel
    switch program.tokenText(unit, lastToken(program, unit, list[1]))
    {
    case "Disable": level = .Disable
    case "Warning": level = .Warning
    case "Error":   level = .Error
    default:        return false
    }

    let quoted = program.tokenText(unit, tree.node(list[0]).token)
    setWarnings(ref result.warnings, quoted[1 until quoted.count - 1], level)
    return true
}

// Reads the names of checks, joined with `|`.
func readChecks(program: *const Program, unit: u32, node: NodeId, result: *SafetyChecks)->bool
{
    let tree = program.treeOf(unit)
    switch tree.kindOf(node)
    {
    case .ParenExpr:
        return readChecks(program, unit, tree.slot(node, 0), result)

    case .BinaryExpr:
        return program.tokenKind(unit, tree.node(node).token) == .SymPipe and
               readChecks(program, unit, tree.child(node, Slot.BinaryExpr.Left), result) and
               readChecks(program, unit, tree.child(node, Slot.BinaryExpr.Right), result)

    case .MemberAccessExpr, .AutoMemberAccessExpr:
        var checks: SafetyChecks
        let isKnown = checksNamed(program.tokenText(unit, lastToken(program, unit, node)), ref checks)
        deref result |= checks
        return isKnown

    default:
        return false
    }
}

func readNumber(program: *Program, unit: u32, node: NodeId)->u32
{
    var body  = Body.forConstants(program, unit, program.units[unit].place)
    let value = convert(ref body, evaluateValue(ref body, node, Native.U32), Native.U32, node)
    return value.kind == .Constant ? cast(u32, value.bits) : 0_u32
}
