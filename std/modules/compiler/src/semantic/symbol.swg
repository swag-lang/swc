#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

// Refers to a symbol of a [[Compiler.Semantic.Program]]; zero refers to none.
alias SymbolId = u32

// Names what a declaration can introduce.
enum SymbolKind: u8
{
    None               // Nothing
    Namespace          // A namespace; the first one is the root that holds every source
    Block              // The functions, types and constants declared in a function body
    Struct             // A struct, which also holds the content of its `impl` blocks
    Generic            // A generic struct, which its instances give a layout to
    Enum               // An enum, likewise
    Interface          // An interface, which holds its methods
    Implementation     // The content of an `impl Interface for Struct`, in the struct
    Alias              // Another name of a type
    Constant           // A constant
    Global             // A global variable
    Function           // A function; overloads follow each other
    Attribute          // An attribute; overloads follow each other
    Group              // A group, which gives one name to a list of clauses
}

// Holds one declaration that can be referred to by name.
struct Symbol
{
    kind:       SymbolKind       // What it is
    state:      ResolveState     // Whether `type` and `value` are known
    isPrivate:  bool             // Visible from its own source only
    isPublic:   bool             // Visible from the modules that need its own
    hasUsing:   bool             // Another scope lends it its names
    isMixed:    bool             // A declaration of the same name is no function, for the first one alone
    attributes: Attributes       // What its attributes change
    name:       NameId           // Name
    parent:     SymbolId         // Scope that holds it
    next:       SymbolId         // Next declaration of the same name in the same scope
    last:       SymbolId         // Last one of these, for the first one alone
    unit:       u32              // Source that declares it
    node:       NodeId           // Declaration, or zero
    token:      TokenId          // Name in the source
    type:       TypeId           // Type it names, or type of its value
    index:      u32              // Function record of a function, generic declaration, or generic instance plus one
    value:      Operand          // Value of a constant, or place of a global in the module data
}

impl Symbol
{
    // Returns whether it is a variable with a place in the data of the program, unlike one that is `tls`.
    mtd const isPlaced()->bool
    {
        return .kind == .Global and .state == .Done and .value.type != Native.Invalid and .value.count == 0
    }
}

// Names the roles a function can have.
enum FunctionKind: u8
{
    Normal        // Called by name
    Host          // Provided by the program that embeds the engine
    Foreign       // Held by a shared library
    Device        // Computed by a device: a function of `Swag.Shader` without a body
    Test          // `#test`
    Main          // `#main`
    Run           // `#run`
    Init          // `#init`
    PreMain       // `#premain`
    Drop          // `#drop`
    Compute       // `#run { ... }` as a value, which only the compiler runs
    View          // Written by the compiler: finds a value of the type `receiver` in an `any`
    Preset        // Written by the compiler: gives a value of the type `receiver` its default value
    Equal         // Written by the compiler: tells whether two values of the type `receiver` are equal
    Fields        // Written by the compiler: an operator of the struct `receiver` that compares its fields
    Hook          // Written by the compiler: runs the part `hook` of the lifetime of a value of the type `receiver`
    Entry         // Written by the compiler: what C calls for the function `entry`, whose structures are in registers
    End           // Written by the compiler: drops the global variables of a module when the program ends
    Judged        // Written by the compiler: runs a test, which fails after it when one of its checks did
    Attribute     // An attribute, which has parameters and nothing else
    Prototype     // A method that an interface declares without a body, and that nothing writes
    Group         // A list of clauses `ends any`, with `Swag.EndsGroup`, which nothing can call
}

// Holds a function without a body, until every other name is known.
struct AnnouncedFunction
{
    symbol: Symbol           // Its name
    info:   FunctionInfo     // The function
}

// Holds one parameter.
struct Parameter
{
    name:       NameId      // Name, or zero when it is unnamed
    token:      TokenId     // Name in the source
    type:       TypeId      // Type
    typeNode:   NodeId      // Its type in the source, or zero
    init:       NodeId      // Default value, or zero
    isConst:    bool        // The receiver cannot be written
    isMe:       bool        // The receiver of a method
    isVariadic: bool        // Holds every remaining argument
    isMove:     bool        // Its argument is handed over
    uses:       u32         // Its attributes, as in [[Compiler.Semantic.Attributes]]
    isForward:  bool        // Written `#fwd`, which declares one form that copies and one that moves
}

// Holds the form of an inline function that only makes some of its checks.
struct UncheckedForm
{
    function: u32     // The function as it is declared
    checks:   SafetyChecks     // Checks that this form makes
    written:  u32     // The function that holds this form
}

// Holds one function, with a body or provided by the host.
struct FunctionInfo
{
    kind:           FunctionKind      // Role
    signatureState: ResolveState      // Whether the parameters are known
    bodyState:      ResolveState      // Whether the body was lowered
    isMethod:       bool              // Has a receiver
    isInferred:     bool              // Its return type is the type of its body
    isFallible:     bool              // Declared with `fail`
    isWritable:     bool              // The value it finds in an `any` can be written
    isLazy:         bool              // Written only when something calls it
    isLambda:       bool              // A function value, which has no name
    isClosure:      bool              // A function value that receives what it captured
    canCapture:     bool              // A function value that could capture the variables around
    isInTrusted:    bool              // A function value written in trusted code
    hasConstraints: bool              // Has a `where`
    hasConditions:  bool              // A part of it depends on the arguments, and each call tests it. Known once `verdict` is
    isRightShape:   bool              // An operator was told what it is
    verdict:        ResolveState      // Whether its constraints were checked, and accept it. For a group, whether its clauses were read
    hook:           LifetimeFlags     // Part of a lifetime it runs
    never:          Effects           // What it says that it never does
    symbol:         SymbolId          // Name, or zero
    container:      SymbolId          // Scope its body looks names up in
    unit:           u32               // Source that holds it
    node:           NodeId            // Declaration
    before:         NodeId            // Node that precedes all of its own
    receiver:       TypeId            // Type whose `impl` holds it, or `Invalid`
    slot:           u32               // Place in the methods of its interface plus one, or zero
    firstParam:     u32               // First parameter in [[Compiler.Semantic.Program.params]]
    paramCount:     u32               // Number of parameters
    returnType:     TypeId            // Type of its result
    firstCapture:   u32               // First of the values it captures in [[Compiler.Semantic.Program.closureCaptures]]
    captureCount:   u32               // Number of these
    shared:         u32               // Function that has the code of this one plus one, for an instance with erased parameters
    entry:          u32               // Function that C calls instead of this one plus one, or the one that an `Entry` calls, or zero
    target:         u32               // Index in the functions of the module, or in its hosts, except for one of a shared library
    generic:        u32               // Generic declaration plus one, or zero for a function that can be called
    bindings:       u32               // Generic instance plus one, or zero
    firstClause:    u32               // First of its clauses in [[Compiler.Semantic.Program.clauses]]
    clauseCount:    u32               // Number of these
    attributes:     Attributes        // What its attributes change
    written:        u64               // What was known when it was last written, for one that looks for a type in all the others
    version:        u64               // What was known when it was written with the code that it has, for the same one
    verified:       u64               // Version plus one of the code that an evaluation already verified, or zero
}
