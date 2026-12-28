#global #[Swag.StrictSafety, Swag.NeverLocks]

namespace Swag
{
    // Declarations an attribute can be applied to, as given to [[AttrUsage]].
    enum AttributeUsage: u32
    {
        Enum              = 0x00000001     // Attribute can be used on an enum
        EnumValue         = 0x00000002     // Attribute can be used on an enum value
        StructVariable    = 0x00000004     // Attribute can be used on a struct field
        GlobalVariable    = 0x00000008     // Attribute can be used on a global variable
        Variable          = 0x00000010     // Attribute can be used on any variable
        Struct            = 0x00000020     // Attribute can be used on a struct
        Function          = 0x00000040     // Attribute can be used on a function
        FunctionParameter = 0x00000080     // Attribute can be used on a function parameter
        File              = 0x00000100     // Attribute can be used with '#global'
        Constant          = 0x00000200     // Attribute can be used on a constant
        Alias             = 0x00000400     // Attribute can be used on an alias
        Scope             = 0x00000800     // Attribute acts on a lexical scope instead of a declaration
        Multi             = 0x01000000     // Attribute can be used more than once
        Gen               = 0x02000000
        All               = 0x04000000
    }

    // Calling convention of a function, as given to [[Foreign]].
    enum CallConv: u8
    {
        C              // Target C ABI for the selected platform
        WindowsX64     // Concrete Windows x64 ABI
        Swag           // Swag compiled/JIT ABI for the current target runtime
    }

    // #########################################################
    // Attributes
    // #########################################################

    // Declares which declarations the attribute that carries it can be applied to.
    attr AttrUsage(usage: AttributeUsage)

    // Allows the attribute that carries it to appear more than once on one declaration.
    attr AttrMulti()

    // Assigns one category to a '#test' function for selection with '--test-tag'.
    //
    // Categories beginning with `integration.` run only when explicitly included.
    // Prefix a filter with `!` to exclude a category; exclusions take precedence.
    #[AttrUsage(AttributeUsage.Function)]
    attr TestTag(name: string)

    // Allows the function, or the struct, to be evaluated at compile time.
    #[AttrUsage(AttributeUsage.Function | AttributeUsage.Struct)]
    attr ConstExpr()

    // Promises that a call does not write memory visible to its caller.
    //
    // The compiler may keep memory values across the call. Only use this on functions
    // whose full implementation, including functions they call, upholds the promise.
    #[AttrUsage(AttributeUsage.Function)]
    attr ReadOnly()

    // Prints the micro instructions generated for a function, a struct, or a file.
    //
    // Without a parameter, the instructions are printed right before the emit pass. Otherwise
    // each parameter names a stage, spelled `pre-<pass>` or `post-<pass>`.
    #[AttrUsage(AttributeUsage.Function | AttributeUsage.Struct | AttributeUsage.File)]
    attr PrintMicro(stages: string...)

    // Prints the AST of a function, a struct, or a file.
    //
    // Without a parameter, prints after semantic analysis. The available stages are
    // `pre-sema` and `post-sema`.
    #[AttrUsage(AttributeUsage.Function | AttributeUsage.Struct | AttributeUsage.File)]
    attr PrintAst(stages: string...)

    // Restricts a function, global variable, or constant to compile time: it is never emitted in generated code.
    #[AttrUsage(AttributeUsage.Function | AttributeUsage.GlobalVariable | AttributeUsage.Constant)]
    attr Compiler()

    // Inlines the function at every call site.
    #[AttrUsage(AttributeUsage.Function)]
    attr Inline()

    // Asks the backend never to inline the function.
    #[AttrUsage(AttributeUsage.Function)]
    attr NoInline()

    // Makes the function a macro: its body is expanded at each call site, in a scope of its own.
    #[AttrUsage(AttributeUsage.Function)]
    attr Macro()

    // Makes the function a mixin: its body is expanded at each call site, in the caller's scope.
    #[AttrUsage(AttributeUsage.Function)]
    attr Mixin()

    // Lets an 'opCast' overload apply as an implicit conversion.
    #[AttrUsage(AttributeUsage.Function)]
    attr Implicit()

    // Requires every call to name the argument for the parameter that carries it.
    //
    // A positional value cannot bind a named-only parameter, so two parameters of one type
    // cannot swap roles unnoticed. A parameter with a default value may still be left out.
    #[AttrUsage(AttributeUsage.FunctionParameter)]
    attr Named()

    // Asserts that an opaque 'opSet' body fully initializes its destination.
    //
    // Ordinary Swag bodies are inferred automatically. Reserve this assertion for bodies
    // the compiler cannot inspect, such as foreign or generated implementations.
    #[AttrUsage(AttributeUsage.Function)]
    attr FullInit()

    // The operator an overload hook is being asked to implement.
    //
    // The compiler passes it as the generic value argument of 'opBinary', 'opBinaryRight',
    // 'opUnary', 'opAssign' and 'opIndexAssign'. Each spelling has its own member, so a hook
    // never has to guess: 'Sub' and 'Neg' are distinct even though both are written '-'.
    // The member order is part of the compiler contract; do not reorder or renumber.
    enum Operator
    {
        // Binary operators: + - * / % & | ^ << >>
        Add
        Sub
        Mul
        Div
        Mod
        BitAnd
        BitOr
        BitXor
        Shl
        Shr

        // Unary operators: not + - ~
        Not
        Pos
        Neg
        BitNot

        // Compound assignments: += -= *= /= %= &= |= ^= <<= >>=
        AddAssign
        SubAssign
        MulAssign
        DivAssign
        ModAssign
        BitAndAssign
        BitOrAssign
        BitXorAssign
        ShlAssign
        ShrAssign
    }

    impl Operator
    {
        // Returns the source spelling of the operator.
        //
        // Generated code and diagnostics use it to name the operator an overload implements.
        #[ConstExpr]
        mtd symbol()->string
        {
            switch #complete me
            {
            case .Add:          return "+"
            case .Sub:          return "-"
            case .Mul:          return "*"
            case .Div:          return "/"
            case .Mod:          return "%"
            case .BitAnd:       return "&"
            case .BitOr:        return "|"
            case .BitXor:       return "^"
            case .Shl:          return "<<"
            case .Shr:          return ">>"
            case .Not:          return "not"
            case .Pos:          return "+"
            case .Neg:          return "-"
            case .BitNot:       return "~"
            case .AddAssign:    return "+="
            case .SubAssign:    return "-="
            case .MulAssign:    return "*="
            case .DivAssign:    return "/="
            case .ModAssign:    return "%="
            case .BitAndAssign: return "&="
            case .BitOrAssign:  return "|="
            case .BitXorAssign: return "^="
            case .ShlAssign:    return "<<="
            case .ShrAssign:    return ">>="
            }
        }
    }

    // Lets an 'opBinary' overload also apply when its receiver is the right operand.
    //
    // For a generic 'opBinary', the optional parameters restrict this to the listed operators.
    #[AttrUsage(AttributeUsage.Function)]
    attr Commutative(operators: Operator...)

    // Generates operator overloads for the struct.
    #[AttrUsage(AttributeUsage.Struct)]
    attr Operators(operators: string...)

    // Excludes a struct field from generated operator overloads.
    #[AttrUsage(AttributeUsage.StructVariable)]
    attr OperatorIgnore()

    // States that a pointer field owns what it points to.
    //
    // A plain `*T` field says nothing about ownership: it may just as well be a back-reference
    // to a parent or a callback target. A field marked with this attribute holds an allocation
    // that lives and dies with the struct, exactly like a `[*] T` buffer does. A pointer read
    // out of it is a view of the struct, and the compiler rejects a use of that view after a
    // call that released or replaced the allocation.
    // ```swag
    // struct Tree
    // {
    //     #[Swag.Owns]
    //     root:   maybe *Node     // Released by the tree.
    //     parent: maybe *Tree     // A back-reference, not owned.
    // }
    //
    // impl Tree
    // {
    //     mtd opDrop() { Core.Memory.delete(.root) }
    // }
    // ```
    // The field must be a pointer, or a list of pointers as `Array!{*Node}`, whose objects then
    // belong to the struct, or an interface, whose object then does. One method of this interface
    // must say `where drops` of the interface: it releases the object. The struct must declare an
    // `opDrop`: that is where what the field owns is released. A node that points to others of its
    // type needs none: what holds the first one of the chain releases them all.
    #[AttrUsage(AttributeUsage.StructVariable)]
    attr Owns()

    // States that a field refers to something that the struct does not own.
    //
    // A value of the struct is then a view itself: it cannot outlive what the field shows. The compiler
    // does not check this yet.
    // ```swag
    // struct Cursor
    // {
    //     #[Swag.View]
    //     text: string     // Belongs to who made the cursor.
    //     at:   u64
    // }
    // ```
    #[AttrUsage(AttributeUsage.StructVariable)]
    attr View()

    // States that a field refers to the object that owns this one, such as the parent of a window.
    //
    // The field must be a `maybe *T`: it is null when nothing owns the object. The compiler does not
    // check yet that it is kept right.
    #[AttrUsage(AttributeUsage.StructVariable)]
    attr Up()

    // Names the lock that a variable is used with.
    //
    // `lock` is a field of the same struct, or a variable of the same namespace. In a source with [[Swag.StrictSafety]],
    // the variable is only reached where the compiler sees that this lock is held: in the scope of `scopedLock`, or in a
    // function with `where holds`. A lock that others can hold too, as `scopedLockShared` takes it, is enough to read.
    // ```swag
    // struct Cache
    // {
    //     #[Swag.Level("Cache")]
    //     lock: Swag.Mutex
    //     #[Swag.GuardedBy("lock")]
    //     count: u32
    // }
    // ```
    // A local variable needs no lock, since no other task has it.
    #[AttrUsage(AttributeUsage.StructVariable | AttributeUsage.GlobalVariable)]
    attr GuardedBy(lock: string)

    // Binds a variable to an [[Swag.Executor]], which alone uses it.
    //
    // `executor` is a variable of the program, in the same module or in an imported one. In a source with
    // [[Swag.StrictSafety]], the variable is only reached by work submitted to this executor, or in a function `where on` it.
    // ```swag
    // var g_Ui: Swag.Executor
    //
    // #[Swag.BoundTo("g_Ui")]
    // var g_Title: String
    //
    // func setTitle(text: string)
    //     where on g_Ui
    // {
    //     g_Title = String.from(text)
    // }
    // ```
    #[AttrUsage(AttributeUsage.StructVariable | AttributeUsage.GlobalVariable)]
    attr BoundTo(executor: string)

    // Names the level of a lock, of an executor or of a channel.
    //
    // A task that holds a lock only takes one of a higher level, so that tasks cannot wait for each other in a circle.
    // All the locks with the same name have the same level: only [[Swag.lockAll]] takes two of them. A lock without a
    // level is taken alone, or under a lock of a module that imports this one.
    //
    // The level "Swag" is the one of the locks of the runtime, above all the others. An allocator can only take a lock that has it, since
    // memory is asked for under any lock. Nothing is taken under this lock: no other one, no memory, and no wait.
    //
    // On what holds an end of a [[Swag.channel]], it gives the level of the channel. A task that receives from one and sends to another
    // needs the second one above the first one. Both ends of a channel have the same level wherever they go.
    #[AttrUsage(AttributeUsage.StructVariable |
                AttributeUsage.GlobalVariable |
                AttributeUsage.Variable |
                AttributeUsage.FunctionParameter)]
    attr Level(name: string)

    // Orders the levels of a module, the lowest one first. A module has one order.
    //
    // The levels of an imported module are above those of the modules that import it.
    // ```swag
    // #global #[Swag.LevelOrder("Document", "Cache", "Pool")]
    // ```
    #[AttrUsage(AttributeUsage.File)]
    attr LevelOrder(names: string...)

    // Makes a 'return' in the macro or mixin leave the macro itself rather than its caller.
    #[AttrUsage(AttributeUsage.Function)]
    attr CalleeReturn()

    // Declares that a call to the function never comes back, like 'Swag.panic'.
    //
    // The code after a call is reported as unreachable, and a function with a return type
    // needs no 'return' after it. The function itself has no return type, contains no
    // 'return', and ends every path with 'Swag.panic', 'unreachable', or a call to another
    // 'NoReturn' function.
    #[AttrUsage(AttributeUsage.Function)]
    attr NoReturn()

    // Declares a function implemented outside the current module.
    //
    // 'module' defaults to the module the declaring file belongs to, which only a generated
    // module API leaves out. 'function' defaults to the flattened public API name there, and
    // to the declaration name for a function of a native library.
    // 'fwdMoveFunction' names the separate native symbol for the move variant of '#fwd'.
    #[AttrUsage(AttributeUsage.Function)]
    attr Foreign(module: string = "", function: string = "", link: string = "", callconv: CallConv = Swag.CallConv.Swag,
                 fwdMoveFunction: string = "")

    // Chooses the ABI for functions and function values declared in this scope.
    //
    // Use `.C` for callbacks and vtables supplied to native libraries. An annotated
    // function declaration is entered with that convention; an annotated function type
    // calls its target with that convention. The unannotated convention is `.Swag`.
    #[AttrUsage(AttributeUsage.Function |
                AttributeUsage.Struct |
                AttributeUsage.StructVariable |
                AttributeUsage.Alias |
                AttributeUsage.File |
                AttributeUsage.Scope)]
    attr CallingConvention(value: CallConv)

    // Lets a caller ignore the function's result without writing 'discard'.
    #[AttrUsage(AttributeUsage.Function | AttributeUsage.Variable)]
    attr Discardable()

    // Reads every unmarked fallible call in the function body as 'try'.
    //
    // The function must be declared with 'fail'. A call that spells 'catch', 'expect', or
    // 'assume' keeps its own handling, and a written 'try' is reported as redundant. The
    // attribute governs the body it is written on: a function or lambda declared inside it
    // spells its own error handling. A macro or a mixin cannot carry it, because its body
    // belongs to the caller.
    #[AttrUsage(AttributeUsage.Function)]
    attr Propagate()

    // Marks a declaration as deprecated: each use is reported, with 'msg' when one is given.
    #[AttrUsage(AttributeUsage.Function | AttributeUsage.Struct | AttributeUsage.Enum | AttributeUsage.EnumValue)]
    attr Deprecated(msg: maybe string = null)

    // Sets the packing of the struct: the largest alignment given to its fields, in bytes.
    #[AttrUsage(AttributeUsage.Struct)]
    attr Pack(value: u8)

    // Forbids copying the struct.
    #[AttrUsage(AttributeUsage.Struct)]
    attr NoCopy()

    // Marks a struct that stores callbacks invoked with the object owning the field.
    //
    // A callback connected through 'owner.field' with an operator or a method of the struct
    // receives 'owner' with its static type, which starts with the type the callback declares.
    // The owner passes itself as the first argument when it invokes them, and the struct is
    // not copyable, so callbacks never reach another owner.
    #[AttrUsage(AttributeUsage.Struct)]
    attr Signal()

    // Enables dynamic type tests and checked downcasts through pointers to this struct.
    //
    // Adds one compiler-managed metadata pointer to its storage. Structs that embed a
    // dynamic parent by value with 'using' inherit this capability and reuse its slot.
    // Ordinary pointers retain their size. Pointer-valued 'using' fields do not propagate
    // dynamic identity.
    #[AttrUsage(AttributeUsage.Struct)]
    attr DynCast()

    // Exports the struct without its fields: users see its name and methods only.
    //
    // 'runtimeDefault' and 'requiresInit' carry initialization metadata in generated
    // module APIs. Source declarations normally leave both at their defaults.
    #[AttrUsage(AttributeUsage.Struct)]
    attr Opaque(runtimeDefault: bool = false, requiresInit: bool = false)

    // Places the struct field at the offset of the field 'name', so both share storage.
    #[AttrUsage(AttributeUsage.StructVariable)]
    attr Offset(name: string)

    // Makes the enum a set of flags, combined with bitwise operators.
    #[AttrUsage(AttributeUsage.Enum)]
    attr EnumFlags()

    // Forbids two values of the enum from being equal.
    #[AttrUsage(AttributeUsage.Enum)]
    attr NoDuplicate()

    // Declares that the values of the enum are not the full set.
    //
    // A value outside them is expected at runtime, so a switch on it is not meant to be exhaustive.
    #[AttrUsage(AttributeUsage.Enum | AttributeUsage.File)]
    attr Incomplete()

    // Limits the reflected fields of a struct to its public fields and all 'using' fields.
    //
    // Both compile-time and runtime reflection keep these fields in declaration order.
    // The omitted fields still participate in storage, initialization, copying and destruction.
    #[AttrUsage(AttributeUsage.Struct)]
    attr ReflectPublic()

    // Runtime reflection data that [[ExportType]] adds to the type information of a struct.
    #[Swag.EnumFlags]
    enum ExportWhat: u32
    {
        Methods = 0x00000001
        NoZero  = 0x00000002
        None    = 0x00000000
        All     = 0xFFFFFFFF
    }

    // Adds runtime reflection data to the type information of the struct.
    //
    // With `.Methods`, the type information lists the methods of the struct's 'impl' blocks.
    #[AttrUsage(AttributeUsage.Struct)]
    attr ExportType(what: ExportWhat)

    // Leaves the declaration, or the whole file, out of the generated documentation.
    #[AttrUsage(AttributeUsage.All | AttributeUsage.File)]
    attr NoDoc()

    // Enables or disables static sanity checks in a declaration, a block, or a file.
    //
    // The static checks are the borrow analysis and the proven-fault sanitizer (use after move,
    // stack escapes, proven null dereferences, ...), selected with the [[SafetyWhat]] flags.
    // Unlike [[Safety]], they add no runtime cost and are enabled in every build configuration.
    #[AttrUsage(AttributeUsage.All | AttributeUsage.File | AttributeUsage.Scope), AttrMulti]
    attr Sanity(what: SafetyWhat, value: bool)

    // Computed borrow summary of a function, consumed by the static borrow analysis.
    //
    // Bit 'i' of 'returns' means the return value may borrow parameter #i; bit 'i' of
    // 'stores' means parameter #i may be stored in storage that outlives the call;
    // bit 'i*8+j' of 'into' means parameter #j may be stored into storage reachable
    // from parameter #i after the call returns (packed 8x8); bit 'i' of 'frees' means the call invalidates
    // what parameter #i points to (it reaches [[IAllocator.free]] or
    // [[IAllocator.realloc]]); bit 'i' of 'reallocates' means the call may move or
    // release the heap payload parameter #i OWNS, which is what invalidates the views
    // taken into it; bit 'i' of 'returnsPayload' means the returned value is a view INTO
    // that payload rather than merely a value that can reach parameter #i, which is what
    // tells a container accessor apart from a factory handing back an object that keeps a
    // back-reference. Emitted automatically in generated module APIs so summaries cross
    // module boundaries; can also be written manually on a [[Foreign]] function.
    //
    // Bit 'i' of 'returnsStorage' means the result aliases parameter #i's storage,
    // rather than carrying a reference to it in a separate allocation. It only applies
    // to bits also set in 'returns'. Its default preserves the direct-alias assumption
    // of annotations that omit it; generated APIs emit the computed mask explicitly.
    //
    // 'observesExternal' means the call may observe application borrowed storage through
    // globals, thread-local state, hidden aliases, or callbacks. Its default is conservative.
    // A manual 'false' on a [[Foreign]] declaration promises that the native operation
    // only observes application storage through its explicit arguments and invokes no
    // callback that can observe other application storage. Parameter retention remains
    // governed by the other masks. Ordinary function bodies always contribute their
    // computed effects, even when this argument is explicitly 'false'.
    //
    // 'returnsIndirect' and 'storesIndirect' use the same parameter bits as 'returns'
    // and 'stores', but describe borrows carried by the value reached after one
    // dereference of the parameter, rather than the address of that value. Bit
    // 'i*8+j' of 'intoIndirect' means those borrows from parameter #j's pointee may
    // be retained in storage reachable from parameter #i. The destination remains
    // direct. For example, copying 'deref source' into 'deref destination' can retain a
    // pointer field inside the source value without retaining the source's address.
    // These masks add facts; their zero defaults do not erase any direct-mask bits.
    // Bit 'i' of 'freesIndirect' means the call invalidates the pointer held in
    // parameter #i's pointee, without releasing the box holding that pointer.
    // Its zero default preserves summaries generated before this mask existed.
    // Deeper indirection without a separate proof remains conservative.
    //
    // 'returnsFields' lists first-level returned fields that borrow a parameter.
    // Each entry is a parameter index, a colon, and the field name in UTF-8 hex;
    // entries are separated by semicolons. Generated module APIs write this form.
    // 'freesFields' uses the same encoding to list first-level pointer fields on a
    // parameter whose old value the call invalidates. 'resetsFields' lists the fields
    // the callee also reassigns before returning: reading the field after the call is
    // safe, while copies of its old value remain invalid.
    //
    // 'returnsGlobals' lists globals whose pointer value may be returned. 'freesGlobals'
    // lists globals whose pointer values may be released, and 'writesGlobals' lists the
    // globals the callee may reassign. Each entry is a fully scoped symbol name in
    // UTF-8 hex; entries are separated by semicolons. Generated module APIs use this
    // encoding so an importer can match a returned alias with a later global release.
    #[AttrUsage(AttributeUsage.Function)]
    attr BorrowSummary(returns: u64,
                       stores: u64 = 0,
                       into: u64 = 0,
                       frees: u64 = 0,
                       reallocates: u64 = 0,
                       returnsPayload: u64 = 0,
                       returnsStorage: u64 = 0xFFFFFFFFFFFFFFFF,
                       observesExternal: bool = true,
                       returnsIndirect: u64 = 0,
                       storesIndirect: u64 = 0,
                       intoIndirect: u64 = 0,
                       freesIndirect: u64 = 0,
                       returnsFields: string = "",
                       freesFields: string = "",
                       resetsFields: string = "",
                       writesFields: string = "",
                       writesFieldsComplete: bool = false,
                       returnsGlobals: string = "",
                       freesGlobals: string = "",
                       writesGlobals: string = "",
                       resetsGlobals: string = "",
                       writesNothing: bool = false,
                       earlyReadParams: u64 = 0)

    // Safety checks, selected by [[Safety]] at runtime and by [[Sanity]] at compile time.
    #[Swag.EnumFlags]
    enum SafetyWhat: u16
    {
        BoundCheck  = 0x0001     // Out-of-bounds index or slice
        Overflow    = 0x0002     // Arithmetic overflow, and conversions that lose bits or precision
        Math        = 0x0004     // Math functions called outside their domain, such as a negative 'Swag.sqrt'
        DynCast     = 0x0008     // Implicit extraction from erased types
        Switch      = 0x0010     // Unexpected value reaching a switch
        Bool        = 0x0020     // 'bool' holding neither 'true' nor 'false'
        NaN         = 0x0040     // 'NaN' used in float arithmetic
        Unreachable = 0x0080     // 'unreachable' being reached
        Null        = 0x0100     // Dereference of a null pointer
        Memory      = 0x0200     // Memory misuse, mostly found by the sanity pass
        Expect      = 0x0400     // Check presence for 'unwrap' and asserted accesses; 'expect' always panics on error
        Lifecycle   = 0x0800     // Use of moved-from values, and poisoning of abandoned or dropped storage
        Assert      = 0x1000     // Assertions; enabled by default in devmode and by the test command, including release
        Assume      = 0x2000     // Invariants asserted by 'assume', including casts and fallible operations
        ValueBorrow = 0x4000     // Writes or invalidation of storage borrowed by a value argument
        None        = 0x0000     // No check
        All         = 0xFFFF     // Every check
    }

    // Enables or disables runtime safety checks in a declaration, a block, or a file.
    #[AttrUsage(AttributeUsage.All | AttributeUsage.File | AttributeUsage.Scope), AttrMulti]
    attr Safety(what: SafetyWhat, value: bool)

    // Enables or disables optimized code generation in a function, a block, or a file.
    #[AttrUsage(AttributeUsage.Function | AttributeUsage.File | AttributeUsage.Scope), AttrMulti]
    attr Optimize(level: bool)

    // Withdraws the floating-point permissions of the build in a function, a block, or a file.
    //
    // NaN, infinities and the sign of zero keep their meaning, and no multiplication and addition merge,
    // whatever [[Swag.Build.BackendMath]] allows. The results then depend neither on the build
    // configuration nor on the optimizer. The policy of a function applies to the bodies inlined in it: add
    // [[NoInline]] to a function that must keep its own policy.
    //
    // In a shader, products and sums merge, and a sum changes its order, unless this attribute is there. A block only
    // covers its own operations.
    #[AttrUsage(AttributeUsage.Function | AttributeUsage.File | AttributeUsage.Scope)]
    attr StrictFloat()

    // How a warning is reported. See [[Warning]].
    enum WarningLevel: u8
    {
        Disable     // Do not report the warning
        Warning     // Report the warning as a warning
        Error       // Report the warning as an error
    }

    // Sets how one warning, a list of warnings, or every warning is reported in a declaration, a block, or a file.
    //
    // A warning is named by its diagnostic identifier, the string printed in brackets after its severity;
    // `"all"` names every warning at once.
    // ```swag
    // #[Swag.Warning("sema_warn_unreachable_code", .Disable)]
    // #[Swag.Warning("sema_warn_unreachable_code|sema_warn_compiler_warning", .Error)]
    // #global #[Swag.Warning("all", .Error)]
    // ```
    // A decision that names a warning outranks a decision that says `"all"`, and this
    // attribute outranks both [[Swag.Build.Warnings]] and the `--warn-*` command-line options.
    #[AttrUsage(AttributeUsage.All | AttributeUsage.File | AttributeUsage.Scope), AttrMulti]
    attr Warning(what: string, level: WarningLevel)

    // Keeps the alias distinct from its target: no implicit conversion goes between them.
    #[AttrUsage(AttributeUsage.Alias)]
    attr Strict()

    // Asks for the strict safety rules in a file. `swc audit` counts the files without it.
    //
    // The compiler checks today the use of the locks and what tasks reach: see [[Swag.GuardedBy]] and [[Swag.Level]].
    #[AttrUsage(AttributeUsage.File)]
    attr StrictSafety()

    // Gives the clause `never locks` to each function of the file that has no clause `locks`, `waits` or `never` about them.
    //
    // It is checked as the clause is: in a file with [[Swag.StrictSafety]], a function that takes a lock says so. A closure has
    // no clause: what it takes counts for the function that calls it.
    // ```swag
    // #global #[Swag.StrictSafety, Swag.NeverLocks]
    // ```
    #[AttrUsage(AttributeUsage.File)]
    attr NeverLocks()

    // Gives one name to a list of clauses `ends any`.
    //
    // The function is a group: it has a name, its clauses and an empty body, and nothing can call it. A function that says
    // `where ends released` says each clause of the group `released`, for its body and for its callers. A group can also say
    // `ends` with another group.
    // ```swag
    // // All that the application changes or releases between two events.
    // #[Swag.EndsGroup]
    // func released()
    //     where ends any Wnd
    //     where ends any Timer
    // {}
    // ```
    #[AttrUsage(AttributeUsage.Function)]
    attr EndsGroup()

    // Marks a function or a block whose safety somebody read instead of the compiler.
    //
    // `reason` says why it is right, for the next reader, and cannot be empty. `swc audit` lists these
    // blocks. In a file with [[Swag.StrictSafety]], `Mutex.lock` and `Mutex.unlock` by hand need one.
    // ```swag
    // #[Swag.Trusted("The buffer has 'count' elements: 'resize' is the only place that writes both")]
    // {
    //     return .buffer[index]
    // }
    // ```
    #[AttrUsage(AttributeUsage.Function | AttributeUsage.Scope)]
    attr Trusted(reason: string)

    // Marks a function that is dangerous to call, for what no clause can say.
    //
    // `reason` says what its callers answer for, and cannot be empty. Code with [[Swag.StrictSafety]] calls the function, or takes its
    // address, only in a block with [[Swag.Trusted]], and the error gives the reason. The mark says nothing of the body of the function,
    // which is judged as any other one. `swc audit` lists these functions.
    //
    // An operator and what the language calls by itself, such as `opDrop`, cannot have it. A method of an interface has it on the interface too.
    // ```swag
    // #[Swag.NeedsTrust("'count' elements are read from 'data'")]
    // func sumOf(data: [*] const u8, count: u64)->u64
    // ```
    #[AttrUsage(AttributeUsage.Function)]
    attr NeedsTrust(reason: string)

    // Names what starts a function that [[Swag.Shader]] marks.
    enum ShaderStage
    {
        Compute      // Runs once for each invocation of a dispatch.
        Vertex       // Runs for each vertex of a draw, and gives its position.
        Fragment     // Runs for each pixel that a triangle covers, and gives its colors.
        Task         // Runs by workgroups before a mesh stage, and tells how many workgroups of it to run.
        Mesh         // Runs by workgroups, and gives vertices and triangles instead of a vertex stage.
    }

    // Marks a function that a device starts. The compiler makes a SPIR-V module of it.
    //
    // Its parameters are structures, each one there or not: what the previous stage gives, which [[Swag.StageInput]] or a
    // [[Swag.ShaderField]] tells, and its push constants. What it returns goes to the next stage.
    //
    // A task or a mesh stage returns nothing. It writes behind its parameters that are pointers instead:
    //
    // - `*T` is what a task stage gives to the mesh stage, which gets it as a `*const T`. Both can leave it out.
    // - `*[N] T` is the vertices of a mesh stage when a field of `T` is a position, at most `N` of them.
    // - `*[N] #simd [3] u32` is the triangles, each one the places of its three vertices.
    // - `*[N] T` of another structure is what each triangle has of its own.
    //
    // [[Swag.Gpu.setMeshOutputs]] and [[Swag.Gpu.emitMeshTasks]] tell how many there are.
    //
    // It can have generic parameters that are constants: [[Swag.shaderOf]] then names it with its arguments, and each list
    // of them makes a module. A `tls` variable is one of each invocation, and starts with its initial value.
    //
    // It can use the functions of [[Swag.Gpu]], and any function of the program whose code has a meaning there: no
    // allocation, no error, no recursion. A processor cannot call it.
    // ```swag
    // #[Swag.Shader(.Compute), Swag.Workgroup(64)]
    // func double(push: DoublePush)
    // {
    //     let index  = Swag.Gpu.globalInvocationId().x
    //     let values = Swag.Gpu.buffer!{f32}(0, 0, push.values)
    //     values[index] *= 2
    // }
    // ```
    #[AttrUsage(AttributeUsage.Function)]
    attr Shader(stage: ShaderStage)

    // Names what a field of the inputs or of the outputs of a stage is.
    enum ShaderRole
    {
        Smooth             // Goes from one value to another between the vertices, in perspective. Floats are so by default.
        Linear             // Does it on the screen, without perspective.
        Sample             // As `Smooth`, at each sample of a pixel instead of once for all.
        Flat               // Is the one of the first vertex everywhere. Integers are always so.
        PerPrimitive       // Is the one that a mesh stage gives to the whole triangle.
        Position           // Place of a vertex in clip space, which each vertex stage gives.
        StrictPosition     // The same, which two shaders that compute it alike give with the same bits.
        Depth              // Depth of a fragment, instead of the one of the triangle.
        PrimitiveIndex     // Number of a triangle that a mesh stage gives, which [[Swag.Gpu.primitiveIndex]] reads.
    }

    // Tells what a field of a structure that goes from a stage to the next one is.
    //
    // `location` is the number that the fields of the two stages share. Without one, a field takes the one after the field
    // before it, from zero on. The roles that the device knows, such as `Position`, have none.
    // ```swag
    // struct PointVaryings
    // {
    //     #[Swag.ShaderField(.Position)]
    //     position: #simd [4] f32
    //     local:    #simd [2] f32
    // }
    // ```
    #[AttrUsage(AttributeUsage.StructVariable)]
    attr ShaderField(role: ShaderRole = .Smooth, location: u32 = Swag.U32.Max)

    // Tells that a parameter of a [[Swag.Shader]] is what the previous stage gives, when no field of it has a
    // [[Swag.ShaderField]]. For a vertex, it is what the buffers of vertices hold.
    #[AttrUsage(AttributeUsage.FunctionParameter)]
    attr StageInput()

    // Tells that a parameter of a [[Swag.Shader]] holds what the program chooses when it makes a pipeline, rather than when
    // it draws.
    //
    // The device compiles the shader for these values, so a choice between them costs nothing. Each 32 bits of the
    // structure are a specialization constant of the module, whose id is their place: 0 for the first ones, then 1. One
    // that the program does not give is zero.
    #[AttrUsage(AttributeUsage.FunctionParameter)]
    attr Specialize()

    // Makes the depth test before a fragment [[Swag.Shader]] runs, even when it discards or writes to a memory.
    #[AttrUsage(AttributeUsage.Function)]
    attr EarlyDepthTest()

    // Holds the code of a function that [[Swag.Shader]] marks, for the program to give to a device.
    struct ShaderCode
    {
        name:               string                  // Name of the function. The entry point of the module is always `main`.
        words:              [..] const u32          // SPIR-V module for Vulkan 1.3. It is empty in what runs at compile time.
        stage:              ShaderStage             // What starts it.
        workgroup:          [3] u32                 // Number of invocations of a workgroup in each direction.
        constantSize:       u32                     // Size of the push constants, in bytes, or zero.
        specializationSize: u32                     // Size of what [[Swag.Specialize]] marks, in bytes, or zero.
        arguments:          [..] const u64 = []     // Bits of its generic arguments.

        // Structures that the program fills for it: its constants, its specialization and the elements of its buffers. Each
        // one has a hash of its name in the upper half, and a hash of its layout in the lower half. Another version of the
        // shader fits the same program when no name comes with another layout.
        structures: [..] const u64 = []

        // Layout fingerprints of the push and specialization blocks. Zero denotes an absent block.
        constantLayout:       u64 = 0
        specializationLayout: u64 = 0
    }

    // Tells how many invocations of a compute [[Swag.Shader]] run together in each direction.
    #[AttrUsage(AttributeUsage.Function)]
    attr Workgroup(x: u32, y: u32 = 1, z: u32 = 1)

    // Sets the alignment of a struct or a struct field, in bytes.
    #[AttrUsage(AttributeUsage.Struct | AttributeUsage.StructVariable)]
    attr Align(value: u8)
}
