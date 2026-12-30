#global #[Swag.StrictSafety]
#global public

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
    ConstraintBlock           // `when { ... }`
    ConstraintExpr            // `when condition`
    ClauseDecl                // `where ends .items`, and the other clauses of a signature
    GenericParamType          // A type parameter
    GenericParamValue         // A compile-time value parameter
    FunctionParamList         // `(params)`
    NamedArgument             // `name: value`
    LambdaParam               // A parameter of a function value or type
    InterfaceDecl             // `interface Name { ... }`
    InterfaceBody             // The members of an interface
    AggregateBody             // The members of a struct or a union
    StructDecl                // `struct Name { ... }`
    UnionDecl                 // `union Name(Tag) { ... }`
    AnonymousStructDecl       // `struct { ... }` as a type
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
    WhileVarDecl              // `while let name = value { ... }`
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
    MembershipExpr            // `value in (...)` or `value not in (...)`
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
    enum ClauseDecl: u32 { Word, Subject, Places, Target }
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
    enum MembershipExpr: u32 { Value, Items }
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
    enum WhileVarDecl: u32 { Var, Where, Body }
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

private func buildLayouts()->KindTable!{AstKind, AstLayout, AstKind.count}
{
    var table: KindTable!{AstKind, AstLayout, AstKind.count}
    table.set(.File, layoutOf(.List, .List, .List))
    table.set(.TopLevelBlock, layoutOf(.List))
    table.set(.EmbeddedBlock, layoutOf(.List))
    table.set(.NamespaceDecl, layoutOf(.TokenList, .List))
    table.set(.AutoMemberAccessExpr, layoutOf(.Node))
    table.set(.MemberAccessExpr, layoutOf(.Node, .Node))
    table.set(.AccessModifier, layoutOf(.Node))
    table.set(.UsingDecl, layoutOf(.List))
    table.set(.AliasDecl, layoutOf(.Token, .Node))
    table.set(.GenericArgListExpr, layoutOf(.Node, .List))
    table.set(.NamedType, layoutOf(.Node))
    table.set(.QualifiedType, layoutOf(.Node))
    table.set(.BuiltinType, layoutOf(.Value))
    table.set(.ValuePointerType, layoutOf(.Node))
    table.set(.BlockPointerType, layoutOf(.Node))
    table.set(.MoveRefType, layoutOf(.Node))
    table.set(.SliceType, layoutOf(.Node))
    table.set(.ArrayType, layoutOf(.List, .Node))
    table.set(.TupleType, layoutOf(.List))
    table.set(.SimdType, layoutOf(.Node))
    table.set(.LambdaType, layoutOf(.List, .Node))
    table.set(.CodeType, layoutOf(.List, .Node))
    table.set(.CodeParam, layoutOf(.Token, .Node))
    table.set(.TypedVariadicType, layoutOf(.Node))
    table.set(.AttrDecl, layoutOf(.Token, .Node))
    table.set(.Attribute, layoutOf(.Node))
    table.set(.AttributeList, layoutOf(.List, .Node))
    table.set(.ConstraintBlock, layoutOf(.List))
    table.set(.ConstraintExpr, layoutOf(.Node))
    table.set(.ClauseDecl, layoutOf(.Token, .Node, .List, .Node))
    table.set(.GenericParamType, layoutOf(.Node, .Node))
    table.set(.GenericParamValue, layoutOf(.Node, .Node))
    table.set(.FunctionParamList, layoutOf(.List))
    table.set(.NamedArgument, layoutOf(.Node))
    table.set(.LambdaParam, layoutOf(.Node, .Node))
    table.set(.InterfaceDecl, layoutOf(.Token, .List, .List, .Node, .Node))
    table.set(.InterfaceBody, layoutOf(.List))
    table.set(.AggregateBody, layoutOf(.List))
    table.set(.StructDecl, layoutOf(.Token, .List, .List, .Node))
    table.set(.UnionDecl, layoutOf(.Token, .List, .List, .Node, .Node))
    table.set(.AnonymousStructDecl, layoutOf(.Node))
    table.set(.AnonymousUnionDecl, layoutOf(.Node, .Node))
    table.set(.TaggedUnionCase, layoutOf(.List, .Node))
    table.set(.EnumDecl, layoutOf(.Token, .Node, .Node))
    table.set(.EnumBody, layoutOf(.List))
    table.set(.EnumValue, layoutOf(.Node))
    table.set(.Impl, layoutOf(.Node, .Node, .List))
    table.set(.FunctionDecl, layoutOf(.Token, .Value, .List, .Node, .Node, .List, .Node))
    table.set(.FunctionExpr, layoutOf(.List, .Node, .Node))
    table.set(.ClosureExpr, layoutOf(.List, .List, .Node, .Node))
    table.set(.ClosureArgument, layoutOf(.Token, .Node))
    table.set(.SingleVarDecl, layoutOf(.Token, .Node, .Node))
    table.set(.MultiVarDecl, layoutOf(.TokenList, .Node, .Node))
    table.set(.VarDeclList, layoutOf(.List))
    table.set(.VarDeclDestructuring, layoutOf(.TokenList, .Node, .Node))
    table.set(.IfVarDecl, layoutOf(.Node, .Node, .Node, .Node))
    table.set(.WithVarDecl, layoutOf(.Node, .Node))
    table.set(.InitializerExpr, layoutOf(.Node))
    table.set(.ParenExpr, layoutOf(.Node))
    table.set(.RangeExpr, layoutOf(.Node, .Node))
    table.set(.CountOfExpr, layoutOf(.Node))
    table.set(.UnaryExpr, layoutOf(.Node))
    table.set(.BinaryExpr, layoutOf(.Node, .Node))
    table.set(.LogicalExpr, layoutOf(.Node, .Node))
    table.set(.RelationalExpr, layoutOf(.Node, .Node))
    table.set(.NullCoalescingExpr, layoutOf(.Node, .Node))
    table.set(.OptionalChainExpr, layoutOf(.Node))
    table.set(.ConditionalExpr, layoutOf(.Node, .Node, .Node))
    table.set(.IndexExpr, layoutOf(.Node, .Node))
    table.set(.IndexListExpr, layoutOf(.Node, .List))
    table.set(.StructInitializerList, layoutOf(.Node, .List))
    table.set(.CallExpr, layoutOf(.Node, .List))
    table.set(.IntrinsicCallExpr, layoutOf(.Value, .Node, .List))
    table.set(.DiscardExpr, layoutOf(.List))
    table.set(.CastExpr, layoutOf(.Node, .Node))
    table.set(.AsCastExpr, layoutOf(.Node, .Node))
    table.set(.IsTypeExpr, layoutOf(.Node, .Node))
    table.set(.ErrorManagementExpr, layoutOf(.Node, .Node, .Node, .Token))
    table.set(.FailExpr, layoutOf(.Node))
    table.set(.ArrayLiteral, layoutOf(.List))
    table.set(.StructLiteral, layoutOf(.List))
    table.set(.SuffixLiteral, layoutOf(.Node, .Node))
    table.set(.CompilerDiagnostic, layoutOf(.List))
    table.set(.CompilerExpression, layoutOf(.Node))
    table.set(.CompilerCall, layoutOf(.List))
    table.set(.CompilerCallOne, layoutOf(.Node))
    table.set(.CompilerRunBlock, layoutOf(.Node))
    table.set(.CompilerRunExpr, layoutOf(.Node))
    table.set(.CompilerCodeBlock, layoutOf(.TokenList, .Node))
    table.set(.CompilerCodeExpr, layoutOf(.TokenList, .Node))
    table.set(.CompilerFunc, layoutOf(.Node))
    table.set(.CompilerShortFunc, layoutOf(.Node))
    table.set(.CompilerTypeExpr, layoutOf(.Node))
    table.set(.CompilerGlobal, layoutOf(.Value, .TokenList, .Node))
    table.set(.CompilerImport, layoutOf(.Token, .Token, .Token, .Token))
    table.set(.ScopeStmt, layoutOf(.Token, .Node))
    table.set(.CompilerInject, layoutOf(.Node, .TokenList, .List, .TokenList, .List))
    table.set(.CompilerIf, layoutOf(.Node, .Node, .Node))
    table.set(.CompilerSwitch, layoutOf(.Node, .List))
    table.set(.CompilerSwitchCase, layoutOf(.List, .Node))
    table.set(.IntrinsicInit, layoutOf(.Node, .Node, .List))
    table.set(.IntrinsicDrop, layoutOf(.Node, .Node))
    table.set(.IntrinsicPostCopy, layoutOf(.Node, .Node))
    table.set(.IntrinsicPostMove, layoutOf(.Node, .Node))
    table.set(.IntrinsicCall, layoutOf(.Value, .List))
    table.set(.AssignStmt, layoutOf(.Node, .Node))
    table.set(.AssignList, layoutOf(.TokenList, .List))
    table.set(.IfStmt, layoutOf(.Node, .Node, .Node))
    table.set(.WhileStmt, layoutOf(.Node, .Node))
    table.set(.WhileVarDecl, layoutOf(.Node, .Node, .Node))
    table.set(.ForeachStmt, layoutOf(.TokenList, .Node, .Node, .Node))
    table.set(.ForCStyleStmt, layoutOf(.Node, .Node, .Node, .Node))
    table.set(.ForStmt, layoutOf(.TokenList, .Node, .Node, .Node))
    table.set(.ParallelForStmt, layoutOf(.Node, .Node, .Node))
    table.set(.InfiniteLoopStmt, layoutOf(.Node))
    table.set(.SwitchStmt, layoutOf(.Node, .List))
    table.set(.SwitchCaseStmt, layoutOf(.List, .Node, .Node))
    table.set(.SwitchCaseBody, layoutOf(.List))
    table.set(.ErrorManagementStmt, layoutOf(.Node, .Node, .Node, .Token))
    table.set(.ReturnStmt, layoutOf(.Node))
    table.set(.ScopedBreakStmt, layoutOf(.Token))
    table.set(.DeferStmt, layoutOf(.Node))
    table.set(.WithStmt, layoutOf(.Node, .Node))
    table.set(.MembershipExpr, layoutOf(.Node, .List))
    return table
}

private const AstLayouts: KindTable!{AstKind, AstLayout, AstKind.count} = #run buildLayouts()     // Slots of every kind of node

impl AstKind
{
    // Returns the slots of the nodes of this kind.
    mtd layout()->AstLayout => AstLayouts.at(me)

    // Returns the number of slots of the nodes of this kind.
    mtd slotCount()->u32 => AstLayouts.at(me).count

    #[Swag.Inline]
    internal
    {
        // Returns where the slots of the nodes of this kind are described.
        mtd layoutPtr()->*const AstLayout => ref AstLayouts.values[cast(u64, me)]

        // Returns whether the nodes of this kind have more slots than a node holds.
        mtd isWide()->bool
            where never writes => AstLayouts.values[cast(u64, me)].count > 2
    }
}
