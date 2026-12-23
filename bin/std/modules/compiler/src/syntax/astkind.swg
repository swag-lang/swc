#global public

using Core

// Names every kind of syntax node.
//
// The slots each kind fills are named by the namespaces of [[Compiler.Slot]].
enum AstKind: u8
{
    Invalid                   // No node; also what a missing optional child refers to
    File                      // The whole source
    TopLevelBlock             // `{ ... }` around declarations
    EmbeddedBlock             // `{ ... }` around statements
    NamespaceDecl             // `namespace A.B { ... }`
    AutoMemberAccessExpr      // `.name`
    MemberAccessExpr          // `left.name`, or `left?.name`
    AccessModifier            // `private`, `internal`, `public` or `readonly` before a declaration
    UsingDecl                 // `using A, B`
    AliasDecl                 // `alias Name = target`
    Identifier                // A name
    GenericArgListExpr        // `what!{arguments}`
    NamedType                 // A type referred to by name
    QualifiedType             // `const T` or `maybe T`
    BuiltinType               // A native type
    ValuePointerType          // `*T`
    BlockPointerType          // `[*] T`
    MoveRefType               // `#move T`
    SliceType                 // `[..] T`
    ArrayType                 // `[N] T`, or `[?] T` without dimension
    TupleType                 // `(A, B)`
    SimdType                  // `#simd [N] T`
    LambdaType                // `func(A)->B`
    CurrentReturnType         // `#returntype`
    CodeType                  // `#code(a)->T`
    CodeParam                 // A parameter of a `#code` type
    VariadicType              // `...`
    TypedVariadicType         // `T...`
    AttrDecl                  // `attr Name(params)`
    Attribute                 // One attribute of a list
    AttributeList             // `#[...]` and what it applies to
    ConstraintBlock           // `where { ... }`
    ConstraintExpr            // `where condition`
    GenericParamType          // A type parameter
    GenericParamValue         // A compile-time value parameter
    FunctionParamList         // `(params)`
    FunctionParamMe           // The `me` parameter
    NamedArgument             // `name: value`
    LambdaParam               // A parameter of a function value or type
    InterfaceDecl             // `interface Name { ... }`
    InterfaceBody             // The members of an interface
    AggregateBody             // The members of a struct or a union
    StructDecl                // `struct Name { ... }`
    UnionDecl                 // `union Name(Tag) { ... }`
    AnonymousStructDecl       // `struct { ... }` or `{ ... }` as a type
    AnonymousUnionDecl        // `union { ... }` as a type
    TaggedUnionCase           // `case .A: member: T` in a union
    EnumDecl                  // `enum Name: T { ... }`
    EnumBody                  // The values of an enum
    EnumValue                 // One value of an enum
    Impl                      // `impl Name { ... }`, or `impl Name for Type { ... }`
    FunctionDecl              // `func name(...)->T { ... }`
    FunctionExpr              // A function value
    ClosureExpr               // A function value with captures
    ClosureArgument           // One capture
    SingleVarDecl             // A declaration of one name
    MultiVarDecl              // A declaration of several names of one type
    VarDeclList               // Several declarations after one keyword
    VarDeclDestructuring      // `let (a, b) = value`
    IfVarDecl                 // `if let name = value { ... }`
    WithVarDecl               // `with var name = value { ... }`
    InitializerExpr           // An initial value preceded by modifiers
    ParenExpr                 // `(value)`
    RangeExpr                 // `low to high` or `low until high`
    CountOfExpr               // `Swag.countOf(value)`
    UnaryExpr                 // A prefix operator
    BinaryExpr                // An arithmetic or bitwise operator
    LogicalExpr               // `and` or `or`
    RelationalExpr            // A comparison
    NullCoalescingExpr        // `value orelse other`
    OptionalChainExpr         // A postfix chain that holds `?.`
    ConditionalExpr           // `condition ? a : b`
    IndexExpr                 // `value[index]` or `value[low to high]`
    IndexListExpr             // `value[a, b]`
    StructInitializerList     // `Type{...}`
    CallExpr                  // `callee(arguments)`
    IntrinsicCallExpr         // `Swag.name(arguments)`
    DiscardExpr               // `discard value`
    CastExpr                  // `cast(T, value)`
    AsCastExpr                // `T as name` in a `case`
    IsTypeExpr                // `value is T`
    ErrorManagementExpr       // `try`, `catch`, `expect`, `assume`, `unwrap` or postfix `!`
    FailExpr                  // `fail value`
    BoolLiteral               // `true` or `false`
    CharacterLiteral          // `'c'`
    FloatLiteral              // `1.5`
    IntegerLiteral            // `10`
    BinaryLiteral             // `0b01`
    HexaLiteral               // `0xFF`
    NullLiteral               // `null`
    StringLiteral             // `"text"`
    ArrayLiteral              // `[a, b]`
    StructLiteral             // `{a, b}` or `(a, b)`
    CompilerLiteral           // A compiler word that is a value, such as `#line`
    SuffixLiteral             // `10_u8`
    CompilerDiagnostic        // `#assert`, `#print`, `#error` or `#warning`
    CompilerExpression        // An expression evaluated at compile time
    CompilerCall              // A compiler word called with several arguments
    CompilerCallOne           // A compiler word called with one argument
    CompilerRunBlock          // `#run { ... }` as a value
    CompilerRunExpr           // `#run value`
    CompilerCodeBlock         // `#code { ... }`
    CompilerCodeExpr          // `#code => value`
    CompilerFunc              // `#test { ... }`, `#main { ... }` and their family
    CompilerShortFunc         // A compiler function made of one statement
    CompilerTypeExpr          // `#type T`
    CompilerGlobal            // `#global ...`
    CompilerImport            // `#import("module")`
    ScopeStmt                 // `scope(name) { ... }`
    CompilerInject            // `#inject(code)`
    CompilerIf                // `#static if`
    CompilerSwitch            // `#static switch`
    CompilerSwitchCase        // One section of a `#static switch`
    IntrinsicInit             // `Swag.init(place, count)(values)`
    IntrinsicDrop             // `Swag.drop(place, count)`
    IntrinsicPostCopy         // `Swag.postCopy(place, count)`
    IntrinsicPostMove         // `Swag.postMove(place, count)`
    IntrinsicCall             // An intrinsic that builds or opens a language value
    AssignStmt                // `place = value`
    AssignList                // The left side of a multiple assignment
    AssignIgnore              // `_` in a pattern
    IfStmt                    // `if condition { ... }`
    WhileStmt                 // `while condition { ... }`
    ForeachStmt               // `for ref v, i in values { ... }`
    ForCStyleStmt             // `for var i = 0; i < 10; i += 1 { ... }`
    ForStmt                   // `for i in count { ... }`
    ParallelForStmt           // `parallel for i in count { ... }`
    InfiniteLoopStmt          // `for { ... }`
    SwitchStmt                // `switch value { ... }`
    SwitchCaseStmt            // One `case` or `default`
    SwitchCaseBody            // The statements of one section
    ErrorManagementStmt       // `try`, `catch`, `expect` or `assume` as a statement
    ReturnStmt                // `return value`
    BreakStmt                 // `break`
    ScopedBreakStmt           // `break to name`
    ContinueStmt              // `continue`
    FallThroughStmt           // `fallthrough`
    UnreachableStmt           // `unreachable`
    DeferStmt                 // `defer { ... }`
    WithStmt                  // `with value { ... }`
}

// States what one slot of a node holds.
enum SlotKind: u8
{
    None          // The kind has no such slot
    Node          // A [[Compiler.NodeId]], zero when the child is absent
    List          // A list of nodes, read with [[Compiler.SyntaxTree.list]]
    Token         // A [[Compiler.TokenId]], [[Compiler.NoToken]] when it is absent
    TokenList     // A list of tokens, read with [[Compiler.SyntaxTree.list]]
    Value         // A plain number whose meaning depends on the kind
}

// Describes the slots of one kind of node, in source order.
struct AstLayout
{
    public count: u32     // Number of slots
    public slots: [7] SlotKind     // What each slot holds
}

// Names the slots of each kind of node that has some.
namespace Slot
{
    enum File: u32 { Globals, Usings, Children }
    enum TopLevelBlock: u32 { Children }
    enum EmbeddedBlock: u32 { Children }
    enum NamespaceDecl: u32 { Name, Children }
    enum AutoMemberAccessExpr: u32 { Name }
    enum MemberAccessExpr: u32 { Left, Name }
    enum AccessModifier: u32 { What }
    enum UsingDecl: u32 { Children }
    enum AliasDecl: u32 { Name, Target }
    enum GenericArgListExpr: u32 { What, Arguments }
    enum NamedType: u32 { Name }
    enum QualifiedType: u32 { Type }
    enum BuiltinType: u32 { Kind }
    enum ValuePointerType: u32 { Pointee }
    enum BlockPointerType: u32 { Pointee }
    enum MoveRefType: u32 { Pointee }
    enum SliceType: u32 { Pointee }
    enum ArrayType: u32 { Dimensions, Element }
    enum TupleType: u32 { Children }
    enum SimdType: u32 { Array }
    enum LambdaType: u32 { Params, ReturnType }
    enum CodeType: u32 { Params, Type }
    enum CodeParam: u32 { Name, Type }
    enum TypedVariadicType: u32 { Type }
    enum AttrDecl: u32 { Name, Params }
    enum Attribute: u32 { Call }
    enum AttributeList: u32 { Children, Body }
    enum ConstraintBlock: u32 { Children }
    enum ConstraintExpr: u32 { Condition }
    enum GenericParamType: u32 { Bound, Default }
    enum GenericParamValue: u32 { Type, Default }
    enum FunctionParamList: u32 { Children }
    enum NamedArgument: u32 { Value }
    enum LambdaParam: u32 { Type, Default }
    enum InterfaceDecl: u32 { Name, GenericParams, Constraints, Base, Body }
    enum InterfaceBody: u32 { Children }
    enum AggregateBody: u32 { Children }
    enum StructDecl: u32 { Name, GenericParams, Constraints, Body }
    enum UnionDecl: u32 { Name, GenericParams, Constraints, Tag, Body }
    enum AnonymousStructDecl: u32 { Body }
    enum AnonymousUnionDecl: u32 { Tag, Body }
    enum TaggedUnionCase: u32 { Values, Member }
    enum EnumDecl: u32 { Name, Type, Body }
    enum EnumBody: u32 { Children }
    enum EnumValue: u32 { Init }
    enum Impl: u32 { Name, For, Children }
    enum FunctionDecl: u32 { Name, Intrinsic, GenericParams, Params, ReturnType, Constraints, Body }
    enum FunctionExpr: u32 { Params, ReturnType, Body }
    enum ClosureExpr: u32 { Captures, Params, ReturnType, Body }
    enum ClosureArgument: u32 { Alias, Value }
    enum SingleVarDecl: u32 { Name, Type, Init }
    enum MultiVarDecl: u32 { Names, Type, Init }
    enum VarDeclList: u32 { Children }
    enum VarDeclDestructuring: u32 { Names, Pattern, Init }
    enum IfVarDecl: u32 { Var, Where, Then, Else }
    enum WithVarDecl: u32 { Var, Body }
    enum InitializerExpr: u32 { Value }
    enum ParenExpr: u32 { Value }
    enum RangeExpr: u32 { Low, High }
    enum CountOfExpr: u32 { Value }
    enum UnaryExpr: u32 { Value }
    enum BinaryExpr: u32 { Left, Right }
    enum LogicalExpr: u32 { Left, Right }
    enum RelationalExpr: u32 { Left, Right }
    enum NullCoalescingExpr: u32 { Left, Right }
    enum OptionalChainExpr: u32 { Value }
    enum ConditionalExpr: u32 { Condition, Then, Else }
    enum IndexExpr: u32 { Value, Index }
    enum IndexListExpr: u32 { Value, Indices }
    enum StructInitializerList: u32 { What, Arguments }
    enum CallExpr: u32 { Callee, Arguments }
    enum IntrinsicCallExpr: u32 { Intrinsic, Callee, Arguments }
    enum DiscardExpr: u32 { Values }
    enum CastExpr: u32 { Type, Value }
    enum AsCastExpr: u32 { Value, Type }
    enum IsTypeExpr: u32 { Value, Type }
    enum ErrorManagementExpr: u32 { Value, Capture, Handler, ErrorName }
    enum FailExpr: u32 { Value }
    enum ArrayLiteral: u32 { Children }
    enum StructLiteral: u32 { Children }
    enum SuffixLiteral: u32 { Literal, Suffix }
    enum CompilerDiagnostic: u32 { Children }
    enum CompilerExpression: u32 { Value }
    enum CompilerCall: u32 { Children }
    enum CompilerCallOne: u32 { Argument }
    enum CompilerRunBlock: u32 { Body }
    enum CompilerRunExpr: u32 { Value }
    enum CompilerCodeBlock: u32 { Binders, Body }
    enum CompilerCodeExpr: u32 { Binders, Value }
    enum CompilerFunc: u32 { Body }
    enum CompilerShortFunc: u32 { Body }
    enum CompilerTypeExpr: u32 { Type }
    enum CompilerGlobal: u32 { Mode, Name, What }
    enum CompilerImport: u32 { Module, Location, Link, Version }
    enum ScopeStmt: u32 { Name, Body }
    enum CompilerInject: u32 { Code, Instructions, Replacements, BindingNames, Bindings }
    enum CompilerIf: u32 { Condition, Then, Else }
    enum CompilerSwitch: u32 { Value, Cases }
    enum CompilerSwitchCase: u32 { Values, Body }
    enum IntrinsicInit: u32 { What, Count, Arguments }
    enum IntrinsicDrop: u32 { What, Count }
    enum IntrinsicPostCopy: u32 { What, Count }
    enum IntrinsicPostMove: u32 { What, Count }
    enum IntrinsicCall: u32 { Intrinsic, Arguments }
    enum AssignStmt: u32 { Left, Right }
    enum AssignList: u32 { FieldNames, Children }
    enum IfStmt: u32 { Condition, Then, Else }
    enum WhileStmt: u32 { Condition, Body }
    enum ForeachStmt: u32 { Names, What, Where, Body }
    enum ForCStyleStmt: u32 { Var, Condition, Step, Body }
    enum ForStmt: u32 { Names, What, Where, Body }
    enum ParallelForStmt: u32 { Low, High, Closure }
    enum InfiniteLoopStmt: u32 { Body }
    enum SwitchStmt: u32 { Value, Cases }
    enum SwitchCaseStmt: u32 { Values, Where, Body }
    enum SwitchCaseBody: u32 { Children }
    enum ErrorManagementStmt: u32 { Body, Capture, Handler, ErrorName }
    enum ReturnStmt: u32 { Value }
    enum ScopedBreakStmt: u32 { Name }
    enum DeferStmt: u32 { Body }
    enum WithStmt: u32 { Value, Body }
}

private func layoutOf(slots: SlotKind...)->AstLayout
{
    var result: AstLayout
    for slot, i in slots
    {
        result.slots[i] = slot
    }

    result.count = cast(u32, slots.count)
    return result
}

private func buildLayouts()->[AstKind] AstLayout
{
    var table: [AstKind] AstLayout
    table[.File]                  = layoutOf(.List, .List, .List)
    table[.TopLevelBlock]         = layoutOf(.List)
    table[.EmbeddedBlock]         = layoutOf(.List)
    table[.NamespaceDecl]         = layoutOf(.TokenList, .List)
    table[.AutoMemberAccessExpr]  = layoutOf(.Node)
    table[.MemberAccessExpr]      = layoutOf(.Node, .Node)
    table[.AccessModifier]        = layoutOf(.Node)
    table[.UsingDecl]             = layoutOf(.List)
    table[.AliasDecl]             = layoutOf(.Token, .Node)
    table[.GenericArgListExpr]    = layoutOf(.Node, .List)
    table[.NamedType]             = layoutOf(.Node)
    table[.QualifiedType]         = layoutOf(.Node)
    table[.BuiltinType]           = layoutOf(.Value)
    table[.ValuePointerType]      = layoutOf(.Node)
    table[.BlockPointerType]      = layoutOf(.Node)
    table[.MoveRefType]           = layoutOf(.Node)
    table[.SliceType]             = layoutOf(.Node)
    table[.ArrayType]             = layoutOf(.List, .Node)
    table[.TupleType]             = layoutOf(.List)
    table[.SimdType]              = layoutOf(.Node)
    table[.LambdaType]            = layoutOf(.List, .Node)
    table[.CodeType]              = layoutOf(.List, .Node)
    table[.CodeParam]             = layoutOf(.Token, .Node)
    table[.TypedVariadicType]     = layoutOf(.Node)
    table[.AttrDecl]              = layoutOf(.Token, .Node)
    table[.Attribute]             = layoutOf(.Node)
    table[.AttributeList]         = layoutOf(.List, .Node)
    table[.ConstraintBlock]       = layoutOf(.List)
    table[.ConstraintExpr]        = layoutOf(.Node)
    table[.GenericParamType]      = layoutOf(.Node, .Node)
    table[.GenericParamValue]     = layoutOf(.Node, .Node)
    table[.FunctionParamList]     = layoutOf(.List)
    table[.NamedArgument]         = layoutOf(.Node)
    table[.LambdaParam]           = layoutOf(.Node, .Node)
    table[.InterfaceDecl]         = layoutOf(.Token, .List, .List, .Node, .Node)
    table[.InterfaceBody]         = layoutOf(.List)
    table[.AggregateBody]         = layoutOf(.List)
    table[.StructDecl]            = layoutOf(.Token, .List, .List, .Node)
    table[.UnionDecl]             = layoutOf(.Token, .List, .List, .Node, .Node)
    table[.AnonymousStructDecl]   = layoutOf(.Node)
    table[.AnonymousUnionDecl]    = layoutOf(.Node, .Node)
    table[.TaggedUnionCase]       = layoutOf(.List, .Node)
    table[.EnumDecl]              = layoutOf(.Token, .Node, .Node)
    table[.EnumBody]              = layoutOf(.List)
    table[.EnumValue]             = layoutOf(.Node)
    table[.Impl]                  = layoutOf(.Node, .Node, .List)
    table[.FunctionDecl]          = layoutOf(.Token, .Value, .List, .Node, .Node, .List, .Node)
    table[.FunctionExpr]          = layoutOf(.List, .Node, .Node)
    table[.ClosureExpr]           = layoutOf(.List, .List, .Node, .Node)
    table[.ClosureArgument]       = layoutOf(.Token, .Node)
    table[.SingleVarDecl]         = layoutOf(.Token, .Node, .Node)
    table[.MultiVarDecl]          = layoutOf(.TokenList, .Node, .Node)
    table[.VarDeclList]           = layoutOf(.List)
    table[.VarDeclDestructuring]  = layoutOf(.TokenList, .Node, .Node)
    table[.IfVarDecl]             = layoutOf(.Node, .Node, .Node, .Node)
    table[.WithVarDecl]           = layoutOf(.Node, .Node)
    table[.InitializerExpr]       = layoutOf(.Node)
    table[.ParenExpr]             = layoutOf(.Node)
    table[.RangeExpr]             = layoutOf(.Node, .Node)
    table[.CountOfExpr]           = layoutOf(.Node)
    table[.UnaryExpr]             = layoutOf(.Node)
    table[.BinaryExpr]            = layoutOf(.Node, .Node)
    table[.LogicalExpr]           = layoutOf(.Node, .Node)
    table[.RelationalExpr]        = layoutOf(.Node, .Node)
    table[.NullCoalescingExpr]    = layoutOf(.Node, .Node)
    table[.OptionalChainExpr]     = layoutOf(.Node)
    table[.ConditionalExpr]       = layoutOf(.Node, .Node, .Node)
    table[.IndexExpr]             = layoutOf(.Node, .Node)
    table[.IndexListExpr]         = layoutOf(.Node, .List)
    table[.StructInitializerList] = layoutOf(.Node, .List)
    table[.CallExpr]              = layoutOf(.Node, .List)
    table[.IntrinsicCallExpr]     = layoutOf(.Value, .Node, .List)
    table[.DiscardExpr]           = layoutOf(.List)
    table[.CastExpr]              = layoutOf(.Node, .Node)
    table[.AsCastExpr]            = layoutOf(.Node, .Node)
    table[.IsTypeExpr]            = layoutOf(.Node, .Node)
    table[.ErrorManagementExpr]   = layoutOf(.Node, .Node, .Node, .Token)
    table[.FailExpr]              = layoutOf(.Node)
    table[.ArrayLiteral]          = layoutOf(.List)
    table[.StructLiteral]         = layoutOf(.List)
    table[.SuffixLiteral]         = layoutOf(.Node, .Node)
    table[.CompilerDiagnostic]    = layoutOf(.List)
    table[.CompilerExpression]    = layoutOf(.Node)
    table[.CompilerCall]          = layoutOf(.List)
    table[.CompilerCallOne]       = layoutOf(.Node)
    table[.CompilerRunBlock]      = layoutOf(.Node)
    table[.CompilerRunExpr]       = layoutOf(.Node)
    table[.CompilerCodeBlock]     = layoutOf(.TokenList, .Node)
    table[.CompilerCodeExpr]      = layoutOf(.TokenList, .Node)
    table[.CompilerFunc]          = layoutOf(.Node)
    table[.CompilerShortFunc]     = layoutOf(.Node)
    table[.CompilerTypeExpr]      = layoutOf(.Node)
    table[.CompilerGlobal]        = layoutOf(.Value, .TokenList, .Node)
    table[.CompilerImport]        = layoutOf(.Token, .Token, .Token, .Token)
    table[.ScopeStmt]             = layoutOf(.Token, .Node)
    table[.CompilerInject]        = layoutOf(.Node, .TokenList, .List, .TokenList, .List)
    table[.CompilerIf]            = layoutOf(.Node, .Node, .Node)
    table[.CompilerSwitch]        = layoutOf(.Node, .List)
    table[.CompilerSwitchCase]    = layoutOf(.List, .Node)
    table[.IntrinsicInit]         = layoutOf(.Node, .Node, .List)
    table[.IntrinsicDrop]         = layoutOf(.Node, .Node)
    table[.IntrinsicPostCopy]     = layoutOf(.Node, .Node)
    table[.IntrinsicPostMove]     = layoutOf(.Node, .Node)
    table[.IntrinsicCall]         = layoutOf(.Value, .List)
    table[.AssignStmt]            = layoutOf(.Node, .Node)
    table[.AssignList]            = layoutOf(.TokenList, .List)
    table[.IfStmt]                = layoutOf(.Node, .Node, .Node)
    table[.WhileStmt]             = layoutOf(.Node, .Node)
    table[.ForeachStmt]           = layoutOf(.TokenList, .Node, .Node, .Node)
    table[.ForCStyleStmt]         = layoutOf(.Node, .Node, .Node, .Node)
    table[.ForStmt]               = layoutOf(.TokenList, .Node, .Node, .Node)
    table[.ParallelForStmt]       = layoutOf(.Node, .Node, .Node)
    table[.InfiniteLoopStmt]      = layoutOf(.Node)
    table[.SwitchStmt]            = layoutOf(.Node, .List)
    table[.SwitchCaseStmt]        = layoutOf(.List, .Node, .Node)
    table[.SwitchCaseBody]        = layoutOf(.List)
    table[.ErrorManagementStmt]   = layoutOf(.Node, .Node, .Node, .Token)
    table[.ReturnStmt]            = layoutOf(.Node)
    table[.ScopedBreakStmt]       = layoutOf(.Token)
    table[.DeferStmt]             = layoutOf(.Node)
    table[.WithStmt]              = layoutOf(.Node, .Node)
    return table
}

private const AstLayouts: [AstKind] AstLayout = #run buildLayouts()     // Slots of every kind of node

impl AstKind
{
    // Returns the slots of the nodes of this kind.
    func layout(me)->AstLayout => AstLayouts[me]

    // Returns the number of slots of the nodes of this kind.
    func slotCount(me)->u32 => AstLayouts[me].count
}
