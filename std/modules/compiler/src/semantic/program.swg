#global internal
#global namespace Semantic

using Core

// Holds one source of the program.
struct SourceUnit
{
    source:     *const SourceFile         // Text
    syntax:     *SyntaxUnit               // Tokens, tree and diagnostics
    base:       u32                       // Position of its first byte among the sources, which follow each other
    isHost:     bool                      // Declares the functions of the host, without their body
    isOwn:      bool                      // Belongs to the compiler
    isLazy:     bool                      // Only what something uses is checked and written
    module:     u32      = NoModule       // Module it is a part of
    place:      SymbolId = RootSymbol     // Scope that holds its declarations
    usings:     u32                       // Last of its own scopes in [[Compiler.Semantic.Program.usings]] plus one, or zero
    messages:   maybe *DiagnosticList     // Receives the messages instead of the syntax, or nothing
    isStrict:   bool                      // Has `Swag.StrictSafety`, or is read as if it had it, to compare the clauses with the bodies
    asksStrict: bool                      // Has `Swag.StrictSafety`
    isCalm:     bool                      // Strict, and a function says that it never panics
    neverLocks: bool                      // Has `Swag.NeverLocks`
    isBelow:    bool                      // Stands for a module that the others import, unless it is strict
    isLoaded:   bool                      // The setup of the module loads it, so it can import too
    isSkipped:  bool                      // A condition at its start is false: it declares nothing
}

impl SourceUnit
{
    // Returns whether its code can name what the module declares.
    mtd const isOfModule()->bool
        where never writes => not .isLazy and not .isOwn and (.isStrict or not .isBelow)

    // Returns whether a position among the sources is that of one of its bytes.
    mtd const contains(position: u32)->bool => position >= .base and position - .base < .source.count()

    // Returns the list that receives the messages.
    mtd const diagnostics()->*DiagnosticList => .messages orelse ref .syntax.diagnostics
}

// Holds the range of an error.
struct ErrorPlace
{
    unit:   u32     // Source
    start:  u32     // Byte offset
    length: u32     // Byte length
    id:     DiagnosticId     // Which error it is
}

// Something that a function of a device does and that it does not have.
//
// A function that only runs when the program is compiled can do it.
struct DeviceRefusal
{
    unit: u32
    node: NodeId
    type: TypeId     // The vector that it has no type for
}

// Fills one placeholder of a message.
struct Argument
{
    placeholder: string     // Placeholder name
    insertion:   String     // Text to insert
}

// Holds a top-level statement that can only be looked at once every name is collected.
struct Postponed
{
    unit:   u32              // Source
    parent: SymbolId         // Scope that holds it
    node:   NodeId           // Statement
    before: NodeId           // Node that precedes all of its own
    traits: Traits           // What the declarations inside inherit
    state:  ResolveState     // Whether it was applied
}

// A library of this machine that is in use.
struct LoadedLibrary
{
    name:   String
    handle: NativeLibrary
}

// Returns the library called `name`, loaded once in `libraries`, or null when the system cannot load it.
func loadLibrary(libraries: *Array!{LoadedLibrary}, name: string)->maybe *LoadedLibrary
{
    for ref it in libraries where it.name == name
    {
        return it
    }

    var handle = catch NativeLibrary.load(name)
    {
        return null
    }

    libraries.add(LoadedLibrary{name, #move handle})
    return libraries.backPtr()
}

// Lends the names of a scope to another one, for the code of one source.
struct Using
{
    place:     SymbolId     // Scope that receives the names
    unit:      u32          // Source that has the declaration
    from:      SymbolId     // Namespace, struct or enum that has them
    isPrivate: bool         // Written `private`: a name it lends is not taken from another source of the module
    next:      u32          // Next one of the same source plus one, or zero
}

// Holds a `using` declaration whose targets are not known yet.
struct WaitingUsing
{
    unit:      u32          // Source
    place:     SymbolId     // Scope that receives the names
    node:      NodeId       // Declaration
    isPrivate: bool         // The rest of the module does not receive them
}

// Holds what the declarations of a list inherit.
struct Traits
{
    isPublic:   bool           // Visible from the modules that need this one
    isPrivate:  bool           // Visible from their own source only
    attributes: Attributes     // Attributes written around them
    isLazy:     bool           // The functions are only written when something calls them
}

// Tells whether the compiler provides what a name of the runtime tells, once it was asked.
enum Provision: u8
{
    Unknown
    No
    Yes
}

// A function, and the next one of the same name in any scope.
struct NamedFunction
{
    symbol: SymbolId     // Its declaration
    next:   u32          // Place in the list plus one, or zero
}

// Holds what is known about the whole program while it is analyzed and lowered.
struct Program
{
    units:           Array!{SourceUnit}                 // Sources
    isStrict:        bool                               // One of them has `Swag.StrictSafety`
    placed:          Array!{u32}                        // Those that the compiler did not write itself, in the order of their positions
    scanned:         u64                                // Number of them that were searched for those names
    makesMessages:   bool                               // One of the sources names `errorAllocator`
    readsPanics:     bool                               // One of them names `Swag.catchPanic`
    asksBorrows:     bool                               // One of them names `Swag.SafetyWhat.ValueBorrow`
    keptParams:      Array!{u64}                        // Parameters copied at the start of a function, by function of the module and number
    latest:          HashSet!{u32}                      // Functions of the module with a `defer`, which runs after they read their result
    holdsValues:     bool                               // A call tells the runtime that it holds a value
    types:           TypeTable                          // Types
    names:           NameTable                          // Names
    symbols:         Array!{Symbol}                     // Declarations; the first one means none, the second one is the root
    erased:          HashSet!{SymbolId}                 // What stands for the erased parameters in the code that calls share
    hasErased:       bool                               // One of the sources has an erased parameter
    functions:       Array!{FunctionInfo}               // Functions, in the order they were met
    params:          Array!{Parameter}                  // Parameters of every function
    pending:         Array!{u32}                        // Functions whose body must be lowered
    askedMember:     NameId                             // The member asked of the name looked for, or zero
    around:          maybe *Body                        // The function being lowered, whose variables the signatures inside can name
    namesAttribute:  bool                               // The name looked for is the one of an attribute
    postponed:       Array!{Postponed}                  // Declarations that need the others to be known
    named:           Array!{NamedFunction}              // Functions, linked by name
    signatures:      Array!{NamedFunction}              // Functions whose parameters are known, linked by a hash of what they have in common
    receivers:       HashTable!{u32, bool}              // Whether each function read for it writes its receiver
    usings:          Array!{Using}                      // Scopes whose names can be used from another one
    waitingUsings:   Array!{WaitingUsing}               // `using` declarations whose targets are not known yet
    modules:         Array!{ModuleInfo}                 // Modules of the sources, or nothing when they have no name
    library:         Library                            // Sources of the runtime that something needed
    isFile:          bool                               // The program does not run inside the compiler
    canStop:         bool                               // Nobody wants the result once the task that makes it is cancelled
    guardsTests:     bool                               // The program only runs its tests when its arguments ask for them
    testGuard:       u32 = NoValue                      // Function that tells it
    sourceRoot:      string = ""                        // Base directory for shader source names
    parts:           maybe *const ProgramParts          // Set before the sources are added
    isShaderText:    bool                               // The sources are the text of shaders alone
    hasTests:        bool                               // `#test` functions are checked and written
    testFiles:       Array!{String}                     // Texts of which the path of the tests to keep holds one, or nothing for all
    testTags:        Array!{String}                     // Tags of the tests to keep, or of those to leave out after `!`
    configuration:   String                             // Value of `#cfg`
    config:          u64                                // Address of the `Swag.Build.Config` that `Swag.compiler` gives at the start, or zero
    configPlace:     u64                                // Where it is in the data, or zero
    tags:            Array!{CompilerTag}                // What `#hastag` and `#gettag` find
    isSetup:         bool                               // It is the setup of a module, which can import others
    target:          Swag.TargetOs                      // System that a setup asks about, while its own code runs on `system`
    imports:         Array!{LoweredImport}              // Those that it imports
    cpu:             String                             // Value of `#cpu`
    warnings:        WarningLevels                      // Levels of the warnings where no attribute decides
    contractsFloats: bool                               // Its functions round once a product and the sum that uses it
    describesLinks:  bool                               // Other programs can share its functions and its variables
    meetsOthers:     bool                               // Its values can come from another program of the process, whose types have other descriptions
    isLoaded:        bool                               // The file is a library that a program can load itself
    showsVariables:  bool                               // A debugger shows the variables of its functions
    hasRuntime:      bool                               // Its sources include those of the runtime
    system:          Swag.TargetOs                      // System the program is made for
    machine:         CodeTarget                         // What its code is made of
    waitingShaders:  Array!{u32}                        // Functions whose stage attribute still needs name lookup
    shaders:         Array!{u32}                        // Functions that a device starts
    shaderUses:      Array!{ShaderUse}                  // Those whose code the program holds
    shaderCode:      Array!{SpirvShader}                // Code of the ones that are compiled
    shaderLinks:     Array!{ShaderLink}                 // Pairs to validate once both sets of varyings are known
    shaderCount:     u64                                // First ones of them that are compiled
    layouts:         HashTable!{TypeId, u32}            // Place of each type in [[Compiler.IrDevice.layouts]]
    tables:          Array!{DeviceTable}                // Type of the elements of each table of descriptors, as in [[Compiler.IrDevice.resources]]
    runtimeHosts:    [RuntimeCall] u32                  // Place of each one in the hosts plus one
    context:         u64                                // First argument of the printing functions
    checks:          SafetyChecks                       // Checks to generate, unless a source changes them
    otherChecks:     SafetyChecks                       // The same for the imported modules
    marks:           Array!{StoredMarks}                // Beside the functions of the module, what the analysis of the values reads
    foundValues:     HashSet!{u64}                      // Position and message of each mistake that it found
    endedViews:      Array!{EndedView}                  // Views of what a call released, until the analysis of the releases ends
    keptJudgments:   KeptJudgments                      // What the analyses found in the functions of the imported modules, when a build kept these
    spare:           SpareNames                         // Names declared for nothing, whose report a wrong view takes back
    module:          IrModule                           // Result
    printed:         String                             // What `#print` and the code that ran at compile time printed, until someone takes it
    printedRuns:     String                             // The part of it that the `#run` functions of the program printed
    included:        Array!{String}                     // Paths of the files that `#include` read
    linked:          Array!{String}                     // Names that `#foreignlib` gives
    asksSystem:      bool                               // What ran at compile time asked the system for what can change, such as a file
    facts:           maybe *SourceFacts                 // Receives what the sources do not say, or null when nobody asks
    proposal:        maybe *ClauseProposal              // Receives the clauses that the signatures lack, or null when nobody asks
    checksClauses:   bool                               // Compare the public functions with their clauses, and check no other rule of the strict sources
    needs:           Array!{SymbolId}                   // Declarations that are being checked, each one needed by the one before
    evaluated:       Array!{bool}                       // Functions of the module that ran at compile time
    runs:            Array!{u32}                        // Functions that [[runAtBuild]] runs, while it does
    unstarted:       Array!{u32}                        // Those of them that start a module, but need a library that is not on this machine
    starts:          Array!{ModuleStart}                // Functions that start the imported modules, in the order of their runs
    seenStarts:      u64                                // Functions that were looked at for this list
    observed:        maybe *HashSet!{u64} = null        // Receives what the functions of `runs` change, when they only run for that
    isObserved:      bool                               // They ended well
    ranImports:      bool                               // The `#run` of the imported modules ran, and their variables hold what these wrote
    unset:           HashSet!{u64}                      // Variables that these would give a value, by their place in the data
    unsetUses:       Array!{UnsetUse}                   // Whether each function of the module uses one of them
    variables:       HashTable!{u64, SymbolId}          // Variable of the program at each place of its data
    globals:         Array!{GlobalVariable}             // Global variables, in the order they were resolved
    endedGlobals:    u64                                // Number of them that the functions below know
    ends:            Array!{ModuleEnd}                  // What ends the variables of each module that has some to drop
    dataMap:         DataMap                            // Where the values and the addresses of its data are
    locations:       HashTable!{u64, u64}               // Place in the data of each written part of a source, by its position and its length
    owners:          Array!{u32}                        // Record of each function of the module
    workers:         u32                                // Largest number of threads, or zero for one per processor; nothing depends on it
    steps:           s64                                // Instructions that compile-time evaluations can still run
    depth:           u32                                // Weight of the expressions and declarations under way
    isTooDeep:       bool                               // An expression that nests too deeply was reported
    isTooLong:       bool                               // A chain of declarations that need each other was reported
    isPartial:       bool                               // Something unsupported was reported, and left out
    withheld:        HashTable!{u64, DiagnosticId}      // Errors not reported since then, by the place of each
    assertionOperands: Array!{AssertionOperand}         // Effects of assertion operands to check once the bodies are known
    errors:          u32                                // Number of errors reported by the analysis
    equalities:      HashTable!{u32, u32}               // Function that compares two values of each type that needs one
    identities:      HashTable!{TypeId, u64}            // Records of each struct whose values tell the whole they are in
    views:           HashTable!{u32, u32}               // Function that finds a value of each type a program looks for in an `any`
    interfaces:      InterfaceTable                     // Implementations of the interfaces
    infos:           TypeInfoTable                      // Descriptions of the types that the program can look at
    viewed:          ViewCandidates                     // Types that the functions of `views` look at
    overloadSets:    HashTable!{u64, OverloadSet}       // Functions of the names that have many, by the first one and the source of the call
    lifetimes:       HashTable!{u32, LifetimeFlags}     // What the lifetime of the values of a type involves
    hooks:           HashTable!{u64, u32}               // Function that runs a part of the lifetime of the values of a type
    openStructs:     u32                                // Number of structs being laid out, whose instances wait to declare what depends on a condition
    conditions:      Array!{SymbolId}                   // Scopes of the conditions being evaluated, one inside the other
    assumed:         u64 = Swag.U64.Max                 // First of them whose outcome was assumed, or the maximum
    choosing:        u32                                // Conditions of declarations being evaluated, one inside the other
    openLifetimes:   u32                                // Number of times the lifetime of a type could not be known yet
    unions:          HashTable!{u64, u32}               // Last symbol made for each tagged union without a name
    implementers:    HashTable!{u64, bool}              // Sources that implement each type
    believers:       HashTable!{SymbolId, bool}         // Whether the module of each struct with a block believes its fields, for strict code
    sharedPlaces:    HashTable!{u64, u64}               // Place of the variables that functions declare `global`, by function and name
    refusals:        Array!{DeviceRefusal}              // What the functions of a device do that it cannot, which only matters when it runs them
    unchecked:       Array!{UncheckedForm}              // Inline functions written again without checks that their callers do not make
    lowered:         u64                                // Functions already looked at by [[Compiler.Semantic.lowerNeeded]]
    loweredNeeded:   u64                                // The same in `needed`
    later:           LaterFunctions                     // Functions left for later
    needed:          Array!{u32}                        // Functions that are only written because something calls them
    attributeUses:   Array!{AttributeUse}               // Attributes, in the order they were met
    attributeValues: Array!{AttributeValue}             // Values they give to their parameters
    rareAttributes:  Array!{RareAttributes}             // What few declarations receive; the first one has nothing
    checkedUses:     u64                                // Number of attributes already checked
    origins:         Array!{ForeignOrigin}              // Where the functions without a body come from
    foreignHosts:    Array!{ForeignHost}                // Places of these functions in the hosts, one for each way they are called
    announced:       Array!{AnnouncedFunction}          // Functions without a body met until now
    clauses:         Array!{Clause}                     // Clauses of the signatures
    clausePlaces:    Array!{ClausePlace}                // Places that they name
    clauseFields:    Array!{NameId}                     // Fields of these places, `using` ones included
    generics:        Array!{GenericDecl}                // Generic declarations
    mixins:          Array!{MixinName}                  // Macros and mixins
    firstMixins:     HashTable!{NameId, u32}            // Place of the first one of each name
    captures:        Array!{Capture}                    // Names around the functions declared in others
    lambdas:         Array!{Lambda}                     // Functions made from the function values
    dataFunctions:   Array!{DataFunction}               // Functions that the constants of the strict sources name
    closureCaptures: Array!{ClosureCapture}             // Values that the closures capture
    closureData:     HashTable!{u32, u32}               // Closure made from each function without captures, plus one
    noClosure:       u64                                // Data of a null closure plus one, or zero
    parallelHelpers: HashTable!{u64, u32}               // Resolved scalar calls by caller function and call node
    gridReads:       HashTable!{u64, NameId}            // Checked GridIndex2 neighbor callees by partition function and node
    lambdaPlaces:    HashTable!{u64, u32}               // Last one made from each node, plus one
    expansionCalls:  Array!{ExpansionCall}              // Calls replaced by the code of a macro, by number
    genericParams:   Array!{GenericParam}               // Parameters of every generic declaration
    genericArgs:     Array!{Operand}                    // Arguments of every instance
    instances:       Array!{GenericInstance}            // Instances, in the order they were asked for
    instanceKeys:    HashTable!{String, u32}            // Place of the instance for a declaration and its arguments, plus one
    instance:        u32                                // Instance being checked plus one, or zero
    quiet:           u32                                // Number of attempts under way, whose errors only count
    hushed:          u32                                // Number of errors that were not shown
    lastHushed:      DiagnosticId                       // The last of them
    kept:            Array!{KeptMessage}                // Messages of the attempt that keeps them
    keptLevel:       u32                                // Value of `quiet` in this attempt, or zero
    wasReported:     bool                               // The last error was added to the messages
    lastPlace:       ErrorPlace                         // Where the last error is
    notedUnit:       u32                                // Source of the last error or warning, whose notes follow it
    dropsNotes:      bool                               // This error or warning was already there, with its notes
    isFlushing:      bool                               // The statements that wait for every name are being handled
    isApplying:      bool                               // The `using` declarations that wait are being applied
    expansion:       u32                                // Number of the macro being expanded, for its `#uniq` names
    lastExpansion:   u32                                // Number of the last one
    provided:        Array!{Provision}                  // Whether the compiler provides what each name of the runtime tells
    compared:        WrittenPlace                       // Storage of the last place compared with another one
    constrained:     Array!{u32}                        // Functions that have a `where`
    constrainedIn:   HashSet!{SymbolId}                 // Scopes that hold them
    optimized:       OptimizedFunctions                 // Functions that the long evaluations already optimized
    texts:           u32                                // Function that finds the texts of an error plus one, or zero
    judged:          Array!{JudgedTest}                 // Functions that run the tests, when one of the checks can fail
    searched:        u64                                // Number of functions among which the tests have one

    private
    {
        tokenNames:  Array!{Array!{NameId}}           // For each source, the name that each token spells once it was asked for, or zero
        nameScopes:  Array!{u64}                      // For each name, one bit for the scopes that declare it, by the end of their number
        lookup:      HashTable!{u64, SymbolId}        // First declaration of a scope and a name
        relocated:   Array!{u32}                      // For each 8 bytes of the data, the relocation of the address that starts there plus one, or zero
        markBytes:   Array!{u8}                       // Where the marks of a function are prepared
        literals:    NameTable                        // Texts of the string constants
        literalData: Array!{u64}                      // Data offset of each text, plus one
        lists:       Array!{Array!{u32}}              // Empty lists that nothing uses, which keep their storage for the next ones
        operands:    Array!{Array!{Operand}}          // The same for operands
        arguments:   Array!{Array!{CallArgument}}     // The same for the arguments of a call
        nameHeads:   HashTable!{NameId, u32}          // Last function of each name, in `named` plus one
        sameHeads:   HashTable!{u64, u32}             // Last function of each signature, in `signatures` plus one
    }
}

// The most the expressions and the declarations under way can weigh, which bounds the native stack.
//
// The parser bounds what nests inside delimiters, but neither a long chain of operators and accesses nor one of
// declarations that need each other. A thread has 8 MB: written by the `devmode` compiler, the worst
// chain, one of calls, needs 3.6 KB for each unit, and this limit leaves a fifth of the stack free.
const DepthLimit = 1792_u32

// What a declaration weighs beside an expression.
const DeclarationWeight = 8_u32

// The module of a source that belongs to none.
const NoModule = Swag.U32.Max

// The scope that holds the declarations of the sources without a module, and the modules.
const RootSymbol = 1_u32

impl Program
{
    // Forgets the previous program.
    mtd clear()
    {
        .units.clear()
        .placed.clear()
        .modules.clear()
        .types.clear()
        .names.clear()
        .symbols.clear()
        .functions.clear()
        .params.clear()
        .pending.clear()
        .postponed.clear()
        .usings.clear()
        .lowered       = 0
        .loweredNeeded = 0
        .later         = {}
        .constrained.clear()
        .constrainedIn.clear()
        .waitingUsings.clear()
        .tokenNames.clear()
        .nameScopes.clear()
        .provided.clear()
        .linked.clear()
        .evaluated.clear()
        .starts.clear()
        .seenStarts = 0
        .ranImports = false
        .unstarted.clear()
        .unset.clear()
        .unsetUses.clear()
        .included.clear()
        .asksSystem = false
        .printed.clear()
        .printedRuns.clear()
        .lookup.clear()
        .nameHeads.clear()
        .sameHeads.clear()
        .optimized.clear()
        .named.clear()
        .signatures.clear()
        .receivers.clear()
        .relocated.clear()
        .equalities.clear()
        .identities.clear()
        .views.clear()
        .infos.clear()
        .viewed = {}
        .overloadSets.clear()
        .interfaces.clear()
        .lifetimes.clear()
        .hooks.clear()
        .implementers.clear()
        .needed.clear()
        .unchecked.clear()
        .sharedPlaces.clear()
        .origins.clear()
        .attributeUses.clear()
        .rareAttributes.clear()
        .rareAttributes.add(RareAttributes{})
        .attributeValues.clear()
        .checkedUses = 0
        .foreignHosts.clear()
        .announced.clear()
        .clauses.clear()
        .clausePlaces.clear()
        .clauseFields.clear()
        .generics.clear()
        .mixins.clear()
        .firstMixins.clear()
        .captures.clear()
        .lambdas.clear()
        .lambdaPlaces.clear()
        .closureCaptures.clear()
        .closureData.clear()
        .noClosure = 0
        .isStrict  = false
        .expansionCalls.clear()
        .genericParams.clear()
        .genericArgs.clear()
        .instances.clear()
        .instanceKeys.clear()
        .conditions.clear()
        .assumed       = Swag.U64.Max
        .instance      = 0
        .expansion     = 0
        .lastExpansion = 0
        .quiet         = 0
        .hushed        = 0
        .kept.clear()
        .keptLevel           = 0
        .texts               = 0
        .meetsOthers         = false
        .library.space       = 0
        .library.spaceName   = 0
        .library.mathScope   = 0
        .library.memoryScope = 0
        .library.vectorScope = 0
        .library.rangeScope  = 0
        .library.threadScope = 0
        .library.hasCpu      = false
        .library.hasBuild    = false
        .library.hasVerdict  = false
        .judged.clear()
        .keptJudgments       = {}
        .searched            = 0
        .library.hasReversed = false
        .library.infoUnit    = 0
        .library.infoType    = Native.Invalid
        .library.processUnit = 0
        .library.contextUnit = 0
        .library.runtime.clear()
        .library.count = 0
        .library.end   = 0
        .literals.clear()
        .literalData.clear()
        .locations.clear()
        .owners.clear()
        .steps  = TotalSteps
        .module = {}
        .dataMap.clear()
        .variables.clear()
        .globals.clear()
        .endedGlobals = 0
        .ends.clear()
        .errors = 0
        .depth  = 0
        .withheld.clear()
        .isPartial = false
        .isTooDeep = false
        .isTooLong = false
        for ref known in .runtimeHosts
        {
            deref known = 0
        }

        .symbols.add(Symbol{})
        .symbols.add(Symbol{kind: .Namespace, state: .Done})

        // Offset zero is never used, so that no constant has the address of the module data.
        .module.data.resize(16)
        .module.variables.add(IrVariable{0, 16, 16, true})
        .dataMap.starts.add(0)
    }

    // --------------------------------------------------------------------------------------------
    // Storage

    // Returns an empty list, with the storage of one that was given back.
    mtd takeList()->Array!{u32}
    {
        if .lists.isEmpty()
        {
            return {}
        }

        return .lists.popBack()
    }

    // Gives back a list from [[takeList]].
    mtd giveList(list: #move Array!{u32})
        where ends .lists
    {
        list.clear()
        .lists.add(#move list)
    }

    // Returns an empty list of operands, with the storage of one that was given back.
    mtd takeOperands()->Array!{Operand}
    {
        if .operands.isEmpty()
        {
            return {}
        }

        return .operands.popBack()
    }

    // Gives back a list from [[takeOperands]].
    mtd giveOperands(list: #move Array!{Operand})
        where ends .operands
    {
        list.clear()
        .operands.add(#move list)
    }

    // Returns an empty list of arguments, with the storage of one that was given back.
    mtd takeArguments()->Array!{CallArgument}
    {
        if .arguments.isEmpty()
        {
            return {}
        }

        return .arguments.popBack()
    }

    // Gives back a list from [[takeArguments]].
    mtd giveArguments(list: #move Array!{CallArgument})
        where ends .arguments
    {
        list.clear()
        .arguments.add(#move list)
    }

    // --------------------------------------------------------------------------------------------
    // Sources and messages

    // Returns the syntax tree of a source.
    #[Swag.Inline]
    mtd const treeOf(unit: u32)->*const SyntaxTree
        where never writes => ref .units[unit].syntax.tree

    // Returns the kind of a token.
    mtd const tokenKind(unit: u32, token: TokenId)->TokenKind
    {
        return token == NoToken ? .Invalid : .units[unit].syntax.tokens.items[token].kind
    }

    // Returns the text of a token.
    mtd const tokenText(unit: u32, token: TokenId)->string
        where never writes
    {
        if token == NoToken
        {
            return ""
        }

        let tokens = ref .units[unit].syntax.tokens
        return .units[unit].source.slice(tokens.items[token].start, tokens.lengthOf(token))
    }

    // Gives back what remembers the name of each token, which only a message still asks for once the bodies are written.
    mtd forgetTokenNames()
        where ends .tokenNames
    {
        .tokenNames.free()
    }

    // Returns the name a token spells.
    mtd nameOf(unit: u32, token: TokenId)->NameId
    {
        if unit < .tokenNames.count
        {
            let known = ref .tokenNames[unit]
            if token < known.count and known[token] != 0
            {
                return known[token]
            }
        }

        return token == NoToken ? 0 : .readName(unit, token)
    }

    // Finds the name of a token that was not asked for yet, or that changes.
    #[Swag.NoInline]
    private mtd readName(unit: u32, token: TokenId)->NameId
    {
        if .tokenNames.count <= unit
        {
            .tokenNames.resize(.units.count)
        }

        let known = ref .tokenNames[unit]
        let text  = .tokenText(unit, token)
        if text.count != 0 and text[0] == '#' and .tokenKind(unit, token).isCompilerUniq()
        {
            return .names.intern(Format.toString("%:%", text, .expansion))
        }

        if known.isEmpty()
        {
            known.resize(.units[unit].syntax.tokens.items.count)
        }

        known[token] = .names.intern(text)
        return known[token]
    }

    // Returns the name of a type as the source would write it.
    mtd const typeName(type: TypeId, inReturnType = false)->String
    {
        var result: String
        .types.appendName(ref result, type, ref .names, inReturnType: inReturnType)
        return result
    }

    // Returns the text of a scalar constant.
    mtd const constantText(value: Operand)->String
    {
        let kind = .types.storageKind(value.type)
        switch kind
        {
        case .Bool:
            return value.bits != 0 ? "true" : "false"

        case .F32:
            return floatText(value.toFloat(), true)

        case .F64, .FloatLiteral:
            return floatText(value.toFloat(), false)

        case .Null:
            return "null"

        case .Rune, .CharacterLiteral:
            var text: String
            text.append(cast(rune, cast(u32, value.bits)))
            return text

        case .S8, .S16, .S32, .S64, .IntegerLiteral:
            return .wideOf(value).toText()

        default:
            return Format.toString("%", value.bits)
        }
    }

    // Returns whether an integer constant is below zero.
    //
    // The `count` of an integer literal tells its sign, since its bits cover more than one type.
    mtd const isNegative(value: Operand)->bool
    {
        let kind = .types.storageKind(value.type)
        if kind == .IntegerLiteral
        {
            return value.count != 0
        }

        return TypeTable.isSigned(kind) and (value.bits >> 63) != 0
    }

    // Returns the sign and the magnitude of an integer constant.
    mtd const wideOf(value: Operand)->WideInteger
    {
        if .types.storageKind(value.type) != .IntegerLiteral
        {
            return WideInteger.fromBits(value.bits, .isNegative(value))
        }

        let isNegative = value.count != 0
        let high       = (cast(u64, value.second) << 32) | value.first
        return {isNegative ? 0_u64 - #wrap value.bits : value.bits, isNegative, high}
    }

    // Reports a message on a name, or on the start of the node that holds it when it is `_`, which has no token.
    mtd reportName(unit: u32, id: DiagnosticId, name: u32, node: NodeId, args: Argument...)
    {
        if name == NoToken
        {
            .reportToken(unit, id, .treeOf(unit).node(node).token, args)
        }
        else
        {
            .reportToken(unit, id, name, args)
        }
    }

    // Reports a message over `length` bytes from `start` in a source.
    mtd reportAt(unit: u32, id: DiagnosticId, start, length: u32, args: Argument...)
    {
        .wasReported = false
        let severity = severityOf(id)
        if severity <= .Warning
        {
            .notedUnit = unit
        }

        if severity == .Error
        {
            .lastPlace = {unit, start, length, id}
        }

        if .quiet != 0
        {
            let count = severity == .Error ? 1_u32 : 0_u32
            .errors += count
            .hushed += count
            if count != 0
            {
                .lastHushed = id
            }

            if .keepsMessages()
            {
                .keepMessage(unit, id, start, length, args)
            }

            return
        }

        // What was left out can declare a name, use it, or give a meaning to an operation.
        if .isPartial and isConsequence(id)
        {
            let key = cast(u64, unit) << 32 | start
            if not .withheld.contains(key)
            {
                .withheld.add(key, id)
            }

            return
        }

        .isPartial = .isPartial or id == .SemaErrNotSupported

        // A note stays with its error, even when it shows another source.
        let isNote = severity > .Warning
        let owner  = isNote ? .notedUnit : unit
        let list   = .units[owner].diagnostics()
        if isNote and .dropsNotes
        {
            return
        }

        // The same code can be looked at more than once, such as the body of a `defer`.
        .dropsNotes = false
        for ref known in list.items where not isNote and
                                          known.id == id and
                                          known.start == start and
                                          known.length == length and
                                          known.severity <= .Warning
        {
            .errors     += known.severity == .Error ? 1 : 0
            .dropsNotes = true
            return
        }

        var values: Array!{DiagnosticArgument}
        values.add(DiagnosticArgument{"", ""})
        for arg in args
        {
            values.add(DiagnosticArgument{arg.placeholder, arg.insertion.toString()})
        }

        let count = list.errorCount
        list.report(id, start, length, values.toSlice())
        if owner != unit
        {
            list.placeLast(.units[unit].source)
        }

        if isNote and repeatsNote(list)
        {
            discard list.items.popBack()
        }

        .errors      += list.errorCount - count
        .wasReported = true
        if (.instance != 0 or .expansion != 0) and list.errorCount != count
        {
            noteInstances(me)
            noteExpansions(me)
        }
    }

    // Adds a note to the error that was just reported, unless it was not shown.
    mtd note(unit: u32, id: DiagnosticId, first, last: TokenId, args: Argument...)
        where ends .kept
    {
        let tokens = ref .units[unit].syntax.tokens
        let start  = tokens.items[first].start
        let length = tokens.items[last].start + tokens.lengthOf(last) - start
        if .keepsMessages()
        {
            .keepMessage(unit, id, start, length, args)
            return
        }

        if not .wasReported
        {
            return
        }

        .addNote(unit, id, start, length, noteArguments(args).toSlice())
    }

    // Adds a note after the error or the warning that was just reported.
    mtd addNote(unit: u32, id: DiagnosticId, start, length: u32, values: [..] const DiagnosticArgument)
    {
        let list = .units[.notedUnit].diagnostics()
        list.report(id, start, length, values)
        if unit != .notedUnit
        {
            list.placeLast(.units[unit].source)
        }
    }

    // Adds a note that has no place of its own to the error that was just reported, unless it was not shown.
    mtd explain(id: DiagnosticId, args: Argument...)
        where ends .kept
    {
        let place = .lastPlace
        if .keepsMessages()
        {
            .keepMessage(place.unit, id, place.start, place.length, args)
            return
        }

        if not .wasReported
        {
            return
        }

        .addNote(place.unit, id, place.start, place.length, noteArguments(args).toSlice())
        .units[.notedUnit].diagnostics().items.backPtr().isBare = true
    }

    // Shows a token of the same source beside the error that was just reported.
    mtd label(unit: u32, token: TokenId, text: string)
    {
        if .wasReported
        {
            let tokens = ref .units[unit].syntax.tokens
            .units[unit].diagnostics().labelError(tokens.items[token].start, tokens.lengthOf(token), text)
        }
    }

    // Shows other tokens of the same source beside the error that was just reported.
    mtd labelRange(unit: u32, first, last: TokenId, text: string)
    {
        if .wasReported
        {
            let tokens = ref .units[unit].syntax.tokens
            let start  = tokens.items[first].start
            .units[unit].diagnostics().labelError(start, tokens.items[last].start + tokens.lengthOf(last) - start, text)
        }
    }

    // Reports a message at a token.
    mtd reportToken(unit: u32, id: DiagnosticId, token: TokenId, args: Argument...)
    {
        let tokens = ref .units[unit].syntax.tokens
        .reportAt(unit, id, tokens.items[token].start, tokens.lengthOf(token), args)
    }

    // Reports a declaration reached through too many others. The ones that follow in the same chain would only repeat it.
    mtd reportTooLong(unit: u32, token: TokenId)
    {
        if not .isTooLong
        {
            .isTooLong = .quiet == 0
            .reportToken(unit, .SemaErrNotSupported, token, {"what", "a declaration that depends on so many others"})
        }
    }

    // Returns the source of a node.
    mtd const placeOf(unit: u32, node: NodeId, id = DiagnosticId.SemaErrNotSupported)->ErrorPlace
    {
        let tokens      = ref .units[unit].syntax.tokens
        var first, last = 0_u32
        .extentOf(unit, node, ref first, ref last)
        let start = tokens.items[first].start
        return {unit, start, tokens.items[last].start + tokens.lengthOf(last) - start, id}
    }

    // Reports a message over the source of a node.
    mtd report(unit: u32, id: DiagnosticId, node: NodeId, args: Argument...)
    {
        let place = .placeOf(unit, node)
        .reportAt(unit, id, place.start, place.length, args)
    }

    // Finds the first and the last token of a node.
    //
    // It stops looking inside of what nests too deeply, whose extent is then only a part.
    mtd const extentOf(unit: u32, node: NodeId, first, last: *TokenId, level = 0_u32)
    {
        let tree   = .treeOf(unit)
        let kind   = tree.kindOf(node)
        let tokens = ref .units[unit].syntax.tokens
        var children: Array!{NodeId}
        deref first = tree.node(node).token
        deref last  = deref first

        // A declaration is shown by its name or its first word, and a value entirely.
        switch kind
        {
        case .SingleVarDecl, .StructDecl, .UnionDecl, .EnumDecl, .FunctionDecl, .AliasDecl:
            deref first = tree.slot(node, 0) == NoToken ? tree.node(node).token : tree.slot(node, 0)
            deref last  = deref first
            return

        default:
            break
        }

        if level < DepthLimit
        {
            tree.children(node, ref children)
        }

        for child in children
        {
            var childFirst, childLast = 0_u32
            .extentOf(unit, child, ref childFirst, ref childLast, level + 1)
            deref first = Math.min(deref first, childFirst)
            deref last  = Math.max(deref last, childLast)
        }

        switch kind
        {
        case .CallExpr, .IntrinsicCallExpr, .IntrinsicCall, .IndexExpr,
             .IndexListExpr, .ParenExpr, .StructLiteral, .ArrayLiteral,
             .StructInitializerList, .CastExpr, .CompilerCallOne, .ConstraintBlock:
            var depth = 0
            for i in deref first until cast(u32, tokens.items.count)
            {
                switch tokens.items[i].kind
                {
                case .SymLeftParen, .SymLeftBracket, .SymLeftCurly, .SymAttrStart:
                    depth += 1

                case .SymRightParen, .SymRightBracket, .SymRightCurly:
                    depth -= 1
                    if depth <= 0 and i >= deref last
                    {
                        deref last = depth < 0 ? deref last : i
                        return
                    }

                case .EndOfFile:
                    return

                default:
                    break
                }
            }

        default:
            break
        }
    }

    // --------------------------------------------------------------------------------------------
    // Declarations

    // Adds a declaration to `parent`, after the others of the same name.
    mtd declare(symbol: Symbol)->SymbolId
    {
        let id  = cast(u32, .symbols.count)
        let key = (cast(u64, symbol.parent) << 32) | symbol.name
        .symbols.add(symbol)

        // The other modules see a namespace once it has something for them.
        var space = symbol.isPublic and symbol.name != 0 ? symbol.parent : 0_u32
        while space != 0 and .symbols[space].kind == .Namespace and not .symbols[space].isPublic
        {
            .symbols[space].isPublic = true
            space = .symbols[space].parent
        }

        if symbol.name == 0
        {
            return id
        }

        if symbol.kind == .Function
        {
            let head = .nameHeads.tryFind(symbol.name)
            .named.add({id, head ? head.value : 0_u32})
            .nameHeads[symbol.name] = cast(u32, .named.count)
        }

        let entry = .lookup.tryFind(key)
        if entry == null
        {
            if .nameScopes.count <= symbol.name
            {
                .nameScopes.resize(cast(u64, symbol.name) + 1)
            }

            .nameScopes[symbol.name] |= 1_u64 << (symbol.parent & 63)
            .symbols[id].last        = id
            .lookup.add(key, id)
            return id
        }

        let first = ref .symbols[entry.value]
        .symbols[first.last].next = id
        first.last    = id
        first.isMixed = first.isMixed or first.kind != .Function or symbol.kind != .Function
        return id
    }

    // Links a function to the others whose signature has the same hash. Returns the place of the last one of them in
    // `signatures` plus one, or zero.
    mtd linkSignature(symbol: SymbolId, hash: u64)->u32
        where ends .signatures
    {
        let head  = .sameHeads.tryFind(hash)
        let known = head ? head.value : 0_u32
        .signatures.add({symbol, known})
        .sameHeads[hash] = cast(u32, .signatures.count)
        return known
    }

    // Keeps what the analysis of the values reads beside the code of a function of the module.
    mtd keepMarks(target: u32, marks: *const FunctionMarks)
        where ends .marks
    {
        if .marks.count <= target
        {
            .marks.resize(.module.functions.count)
        }

        deref ref .marks[target] = StoredMarks.from(marks, ref .markBytes)
    }

    // Shows what the analysis reads beside the code of a function of the module.
    mtd const marksOf(target: u32)->KeptMarks
        where result keeps me => .marks[target].open()

    // Returns the first declaration of `name` in `parent`, or zero.
    mtd const find(parent: SymbolId, name: NameId)->SymbolId
    {
        // Most scopes around the code do not have the name.
        if name >= .nameScopes.count or (.nameScopes[name] >> (parent & 63)) & 1 == 0
        {
            return 0
        }

        let entry = .lookup.tryFind((cast(u64, parent) << 32) | name)
        return entry == null ? 0 : entry.value
    }

    // Returns the place in `named` plus one of the last function `name`, or zero.
    mtd const firstNamed(name: NameId)->u32
    {
        let entry = .nameHeads.tryFind(name)
        return entry ? entry.value : 0_u32
    }

    // Returns a function record.
    #[Swag.Inline]
    mtd function(index: u32)->*FunctionInfo
        where never writes => ref .functions[index]

    // Returns the parameters of a function.
    mtd const paramsOf(index: u32)->[..] const Parameter => .paramsOf(ref .functions[index])
    mtd const paramsOf(info: *const FunctionInfo)->[..] const Parameter => rangeOf(ref .params, info.firstParam, info.paramCount)

    // Returns the clauses of the signature of a function.
    mtd const clausesOf(info: *const FunctionInfo)->[..] const Clause => rangeOf(ref .clauses, info.firstClause, info.clauseCount)

    // Returns the places that a clause names after its subject.
    mtd const placesOf(clause: *const Clause)->[..] const ClausePlace => rangeOf(ref .clausePlaces, clause.firstPlace, clause.placeCount)

    // Returns the names that lead from the start of a place to its field.
    mtd const fieldsOf(place: *const ClausePlace)->[..] const NameId => rangeOf(ref .clauseFields, place.firstField, place.fieldCount)

    // Returns what a closure captures.
    mtd const capturesOf(info: *const FunctionInfo)->[..] const ClosureCapture => rangeOf(ref .closureCaptures, info.firstCapture, info.captureCount)

    // Returns the parameters of a generic declaration.
    mtd const paramsOf(decl: *const GenericDecl)->[..] const GenericParam => rangeOf(ref .genericParams, decl.firstParam, decl.paramCount)

    // Returns the arguments of an instance.
    mtd const argumentsOf(instance: *const GenericInstance)->[..] const Operand =>
        rangeOf(ref .genericArgs, instance.firstArg, .generics[instance.generic].paramCount)

    // Returns the name of a symbol alone, such as `area`, valid until the next name is added.
    mtd const simpleName(symbol: SymbolId)->string
        where never writes => .names.get(.symbols[symbol].name)

    // Returns the full name of a symbol, such as `Shapes.Circle.area`.
    mtd const fullName(symbol: SymbolId)->String
    {
        var result: String
        .appendFullName(ref result, symbol)
        return result
    }

    private mtd const appendFullName(result: *String, symbol: SymbolId)
    {
        let item = ref .symbols[symbol]
        if .symbols[item.parent].name != 0
        {
            .appendFullName(result, item.parent)
            result.append(".")
        }

        result.append(.names.get(item.name))
    }

    // --------------------------------------------------------------------------------------------
    // Module data

    // Reserves zeroed bytes in the module data, for a constant unless `isVariable` is set.
    //
    // A value of at least one cache line starts on one, as the globals do. It can move,
    // so the byte after it belongs to no other: the address of an end stays apart from a start.
    mtd addData(size: u64, align: u64, isVariable = false)->u64
        where ends .dataMap.starts
        where ends .module.variables
    {
        const CacheLine = 64_u64
        let wanted = cast(u32, size < CacheLine ? Math.max(align, 1) : Math.max(align, CacheLine))
        let offset = Memory.align(.module.data.count, wanted)
        .module.data.resize(offset + size + 1)
        .module.variables.add(IrVariable{offset, size + 1, wanted, not isVariable})
        .module.dataAlign = Math.max(.module.dataAlign, wanted)
        .dataMap.starts.add(offset)
        return offset
    }

    // Writes the low `size` bytes of `bits` in zeroed data. A null string or slice is longer than them.
    mtd writeData(offset, size, bits: u64)
    {
        for i in Math.min(size, 8)
        {
            .module.data[offset + i] = cast(u8, (bits >> cast(u32, i * 8)) & 0xFF)
        }
    }

    // Reads `size` bytes as an unsigned number.
    mtd const readData(offset, size: u64)->u64
    {
        var result = 0_u64
        for i in size
        {
            result |= cast(u64, .module.data[offset + i]) << cast(u32, i * 8)
        }

        return result
    }

    // Asks for the address of `target` to be written at `offset`, or only some of its bytes.
    mtd relocate(offset, target: u64, isFunction = false, parts = 0xFF_u8)
        where ends .dataMap.addresses
        where ends .dataMap.links
        where ends .module.relocations
        where ends .relocated
    {
        let known = .relocatedAt(offset)
        if known != 0
        {
            .module.relocations[known - 1] = {offset, isFunction, target, parts}
            return
        }

        .module.relocations.add({offset, isFunction, target, parts})
        .relocated.growResize(offset / 8 + 1)
        .relocated[offset / 8] = cast(u32, .module.relocations.count)
        .dataMap.noteAddress(offset)
    }

    // Forgets the addresses that a plain value of `size` bytes replaces at `offset`. Returns false when it
    // only replaces a part of one.
    mtd forgetAddresses(offset, size: u64)->bool
    {
        // The one of a packed value can start anywhere.
        let end   = offset + size
        var place = .nextAddress(offset - Math.min(offset, 7), end)
        while place < end
        {
            let index = .relocatedAt(place)
            if index != 0
            {
                if place < offset or place + 8 > offset + size
                {
                    return false
                }

                // The last one takes its place in the list.
                let last = .module.relocations.popBack()
                if last.offset != place
                {
                    .module.relocations[index - 1] = last
                    .relocated[last.offset / 8]    = index
                }

                .relocated[place / 8] = 0
            }

            place = .nextAddress(place + 1, end)
        }

        return true
    }

    // Gives `size` bytes at `offset` to a value that replaces the addresses, or the parts of them, that are there.
    // Returns false when it holds an address too, and one that is there keeps a part.
    mtd replaceAddresses(offset, size: u64, holdsAddress: bool)->bool
    {
        if holdsAddress
        {
            return .forgetAddresses(offset, size)
        }

        let end   = offset + size
        var place = .nextAddress(offset - Math.min(offset, 7), end)
        while place < end
        {
            let relocation = ref .module.relocations[.relocatedAt(place) - 1]
            for i in 8_u32 where place + i >= offset and place + i < end
            {
                relocation.parts &= ~cast #wrap (u8, 1_u32 << i)
            }

            if relocation.parts == 0
            {
                discard .forgetAddresses(place, 8)
            }

            place = .nextAddress(place + 1, end)
        }

        return true
    }

    // Returns the address to write at `offset`, or null when it holds a plain value.
    mtd const relocationAt(offset: u64)->maybe *const IrRelocation
    {
        let known = .relocatedAt(offset)
        return known == 0 ? null : ref .module.relocations[known - 1]
    }

    // Returns, for each 8 bytes of the data, the relocation of the address that starts there plus one, or zero.
    mtd const relocatedPlaces()->*const Array!{u32} => ref .relocated

    // Returns the place in the relocations plus one of the address at `offset`, or zero.
    private mtd const relocatedAt(offset: u64)->u32
    {
        // Two addresses never start in the same 8 bytes.
        let index = offset / 8 < .relocated.count ? .relocated[offset / 8] : 0_u32
        return index != 0 and .module.relocations[index - 1].offset == offset ? index : 0_u32
    }

    // Returns the characters of a string constant.
    mtd const dataText(value: Operand)->String
    {
        var text: String
        for i in value.count
        {
            text.append(.module.data[value.bits + i])
        }

        return text
    }

    // Tells whether bytes of the module data are all zeros, and hold no address.
    mtd isZeroData(offset, size: u64)->bool
    {
        if not isZero(.module.data.toSlice()[offset until offset + size])
        {
            return false
        }

        return .nextAddress(offset, offset + size) == offset + size
    }

    // Copies bytes of the module data with the addresses they hold.
    mtd copyData(target, source, size: u64)
        where ends .dataMap.addresses
        where ends .dataMap.links
        where ends .module.relocations
        where ends .relocated
    {
        if size
        {
            let data = .module.data.toSlice()
            Slice.copy(data[target until target + size], data[source until source + size])
        }

        var place = .nextAddress(source, source + size)
        while place < source + size
        {
            let relocation = deref unwrap .relocationAt(place)
            .relocate(target + (place - source), relocation.target, relocation.isFunction, relocation.parts)
            place = .nextAddress(place + 1, source + size)
        }
    }

    // Returns the data offset of a text, stored once and followed by a zero byte.
    mtd addText(text: string)->u64
    {
        if text.count == 0
        {
            return 0
        }

        let id = .literals.intern(text)
        while .literalData.count <= id
        {
            .literalData.add(0)
        }

        if .literalData[id] == 0
        {
            let offset = .addData(text.count + 1, 1)
            for i in text.count
            {
                .module.data[offset + i] = text[i]
            }

            .literalData[id] = offset + 1
        }

        return .literalData[id] - 1
    }

    // Returns the constant text of `value`, valid until the module data changes.
    mtd const textOf(value: Operand)->string
    {
        return Swag.makeString(.module.data.storage() + value.bits, value.count)
    }

    // Makes a string constant.
    mtd stringOperand(text: string)->Operand
    {
        return Operand.data(Native.String, .addText(text), text.count)
    }
}

// Returns whether the last note says what another one of the same error does.
private func repeatsNote(list: *const DiagnosticList)->bool
{
    let count = list.items.count - 1
    let last  = ref list.items[count]
    for known in list.items[0 until count].reversed()
    {
        if known.severity <= .Warning
        {
            break
        }

        if known.start == last.start and
           known.origin.path == last.origin.path and
           known.message == last.message
        {
            return true
        }
    }

    return false
}

// Returns how much a message matters.
private func severityOf(id: DiagnosticId)->DiagnosticSeverity
{
    for ref template in DiagnosticTemplates where template.id == id
    {
        return template.severity
    }

    return .Error
}

// Returns whether a message can come from a part of the program that was already refused.
private func isConsequence(id: DiagnosticId)->bool
{
    switch id
    {
    case .SemaErrUnknownSymbol, .SemaErrUnusedVariable, .SemaErrUnusedParameter,
         .SemaErrCannotCast, .SemaErrTypeNotIndexable, .SemaErrTypeNotVisitable,
         .SemaErrBinaryOperandType, .SemaErrCompareOperandType:
        return true

    default: return false
    }
}

// Returns the position of a node in the sources, as in [[Compiler.IrInst.position]].
func positionOf(program: *const Program, unit: u32, node: NodeId)->u32
{
    return positionOfToken(program, unit, program.units[unit].syntax.tree.node(node).token)
}

// Returns the position of a token of the source `unit` in the program.
func positionOfToken(program: *const Program, unit: u32, token: TokenId)->u32
{
    let source = ref program.units[unit]
    return source.base + source.syntax.tokens.items[token].start
}

// Tells which function a constant names, such as the first value of a variable or of a field. No code takes its address.
struct DataFunction
{
    unit:     u32
    position: u32     // As in [[Compiler.IrInst.position]]
    target:   u32
    isMade:   bool     // Only an instance or an expansion has it
}

// Returns whether writing a constant in the module data writes an address too.
func holdsAddress(program: *const Program, value: Operand)->bool
{
    if value.kind == .Function
    {
        return true
    }

    if value.kind != .Data
    {
        return false
    }

    let kind = program.types.storageKind(value.type)
    let end  = value.bits + program.types.sizeOf(value.type)
    return not TypeTable.isAggregate(kind) or program.nextAddress(value.bits, end) < end
}

// Returns the arguments of a note, after the empty one that starts them.
private func noteArguments(args: Argument...)->Array!{DiagnosticArgument}
{
    var result: #returntype
    result.add(DiagnosticArgument{"", ""})
    for arg in args
    {
        result.add(DiagnosticArgument{arg.placeholder, arg.insertion.toString()})
    }

    return result
}
