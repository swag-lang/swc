#global #[Swag.StrictSafety]
#global private

/**
# Predefined Attributes

The compiler runtime exports predefined attributes in the 'Swag' namespace.
This page follows the API shipped in 'runtime/attributes.swg'; it is the compact
index, while the relevant language chapters demonstrate the attributes that
change everyday program behavior.

# Declaring Attributes

| Attribute | Purpose |
|---|---|
| 'AttrUsage(usage)' | Restrict the kinds of declarations an attribute accepts |
| 'AttrMulti()' | Allow the same attribute to appear more than once |

'Swag.AttributeUsage' is a flag enum. Combine values such as '.Function',
'.Struct', '.Enum', '.Alias', and '.Variable' with '|'. '.Scope' marks an
attribute that acts on a lexical scope instead of a declaration, and '.File'
one that can be written with '#global'.

The compiler enforces the declared usage: writing an attribute directly on
another kind of declaration is an error, and so is writing it with '#global'
when it does not declare '.File' ('.All' names declarations, not files). An
attribute with no 'AttrUsage' is unrestricted.

# Name Resolution

| Attribute | Purpose |
|---|---|
| 'Using(what: typeinfo...)' | Bring the named scopes into the annotated declaration's scope |

'Swag.Using' is the attribute form of the 'using' statement: it opens the named
namespaces or types inside the declaration it annotates, so their members resolve
unqualified there. Annotating a struct with it is the usual way to let field
attributes be written unqualified:

```swag
#[Swag.Using(Properties)]
struct CaptureOptions
{
    #[Description("Show a large cross at the mouse position")]
    drawCross = true
}
```

This one is declared in 'runtime/core.swg' rather than 'attributes.swg', because it
needs 'typeinfo' and cannot exist in the bootstrap.

# Compile-Time Execution and Code Generation

| Attribute | Purpose |
|---|---|
| 'ConstExpr()' | Allow a function or struct operation to run in a constant expression |
| 'Compiler()' | Keep a function, global, or constant in the compile-time environment |
| 'PrintAst(stages: string...)' | Print the selected declaration's AST for compiler diagnostics |
| 'PrintMicro(stages: string...)' | Print generated Micro IR at selected pipeline stages |
| 'Inline()' | Require inlining |
| 'NoInline()' | Ask the backend not to inline |
| 'Optimize(level: bool)' | Enable or disable optimized code generation |
| 'StrictFloat()' | Ignore the floating-point permissions of the build |

'PrintAst' and 'PrintMicro' are development aids: they write compiler output and
should not be used for program logic.

'Inline' on a public function also applies to calls from another module. The
generated module API carries its body; '#global export' is not needed for this.
If the body cannot be exposed, compilation reports an error instead of silently
removing 'Inline'. Remove the attribute or make the body exportable, for example
by exposing a helper it calls. A reference to a hidden member of an opaque type
also prevents export. Intrinsics such as assertions, context access, and atomic
operations do not prevent a body from being exposed.

A build configuration may let the optimizer assume that no NaN, infinity or negative
zero occurs, and merge a multiplication with an addition. 'StrictFloat' withdraws those
permissions in a function, a block or a file: the results then depend neither on the
configuration nor on the optimizer. The policy of a function applies to the bodies inlined
in it, so add 'NoInline' to a function that must keep its own.

```swag
#[Swag.StrictFloat, Swag.NoInline]
func isNan(value: f64)->bool => value != value
```

# Testing

| Attribute | Purpose |
|---|---|
| 'TestTag(name: string)' | Assign one runtime-selection category to a '#test' function |

Use '--test-tag NAME' to run only tests with the exact matching tag. Repeating
the option selects a union of positive tags. Prefix a filter with '!' to exclude
a tag; exclusions take precedence, so '--test-tag !golden' keeps ordinary tests
without goldens and does not enable integration tests. A test can have one 'TestTag'; omit it when
the test does not belong to a named campaign.
Tags beginning with 'integration.' are excluded from ordinary test runs. Select
them explicitly for tests that need a GPU, a native window, or another host resource.

```swag
#[Swag.TestTag("golden")]
#test
{
    // Compare a text or image snapshot here.
}
```

# Metaprogramming and Call Semantics

| Attribute | Purpose |
|---|---|
| 'Macro()' | Inline a function while preserving the caller's expression context |
| 'Mixin()' | Inject declarations or statements at the call site |
| 'CalleeReturn()' | Make 'return' in a macro or mixin return from the caller |
| 'Implicit()' | Permit an 'opCast' overload as an implicit conversion |
| 'Discardable()' | Permit a function result to be ignored |
| 'NoReturn()' | Declare that a call never comes back, like 'Swag.panic' |
| 'Propagate()' | Read every unmarked fallible call in the function body as 'try' |
| 'Deprecated(msg: maybe string = null)' | Mark an API as deprecated |

# Operators, Matching, and Enums

| Attribute | Purpose |
|---|---|
| 'Operators(operators: string...)' | Generate selected structural operators |
| 'OperatorIgnore()' | Exclude one field from generated operators |
| 'Owns()' | State that a pointer field owns what it points to |
| 'Commutative(operators: Operator...)' | Allow selected binary overloads with the receiver on the right |
| 'FullInit()' | Assert complete initialization for an opaque 'opSet' body the compiler cannot inspect |
| 'Incomplete()' | Document that an enum's declared values are not the full set |
| 'EnumFlags()' | Define an enum whose values form a bit mask |
| 'NoDuplicate()' | Reject duplicate enum values |

Runtime switches over closed enums are exhaustive by default. The 'switch #complete'
modifier requires explicit case coverage without a 'default' arm.

# Layout, Ownership, and Export

| Attribute | Purpose |
|---|---|
| 'Align(value: u8)' | Override alignment for a field or aggregate |
| 'Pack(value: u8)' | Set struct packing |
| 'Offset(name: string)' | Overlay a field on another named field |
| 'NoCopy()' | Forbid copying a struct |
| 'Signal()' | Type the callbacks of a struct field with the struct that owns it |
| 'Opaque()' | Hide a struct's contents from exported module APIs |
| 'ReflectPublic()' | Reflect public fields and all 'using' fields of a struct |
| 'ExportType(what: ExportWhat)' | Export selected runtime reflection data |
| 'Strict()' | Keep an alias distinct for implicit-conversion purposes |
| 'Owns()' | State that a pointer field owns what it points to |
| 'View()' | State that a field refers to something that the struct does not own |
| 'Up()' | State that a 'maybe *T' field refers to the owner of the object |
| 'GuardedBy(lock: string)' | Name the lock that a field or a global is used with |
| 'BoundTo(executor: string)' | Name the executor that alone uses a field or a global |
| 'Level(name: string)' | Name the level of a lock, of an executor, or of a channel on what holds one of its ends |
| 'LevelOrder(names: string...)' | Order the levels of the module, the lowest one first |

'Swag.ExportWhat' currently provides '.Methods' and '.NoZero' flags, plus
'.None' and '.All'. Exporting methods makes 'TypeInfoStruct.methods' available;
it does not make a private method public in source code.

'Signal' marks a struct that stores callbacks its owner invokes with itself. A callback
connected through 'owner.field', by an operator or a method of the struct, receives 'owner'
with its static type, provided it starts with the type the callback declares: a handler of a
derived widget reads its own fields without a cast. A signal is not copyable, so its callbacks
never reach another owner.
*/

#[Swag.Signal]
struct AttrSignal!{T}
{
    #[Swag.View]
    callback: maybe T
}

impl AttrSignal
{
    mtd opAssign!{op: Swag.Operator}(fn: T)
        where .callback keeps fn
    {
        #assert(op == .AddAssign)
        .callback = fn
    }
}

struct AttrWidget
{
    sigPressed: AttrSignal!{func||(*AttrWidget)}
}

impl AttrWidget
{
    mtd press()
    {
        if .sigPressed.callback
        {
            .sigPressed.callback(me)
        }
    }
}

struct AttrCounterWidget
{
    using widget: AttrWidget
    presses:      s32
}

#test
{
    var counter: AttrCounterWidget
    counter.sigPressed += func(widget) { widget.presses += 1 }
    counter.press()
    Swag.require(counter.presses == 1)
}

/**

# Safety and Diagnostics

| Attribute | Purpose |
|---|---|
| 'Safety(what: SafetyWhat, value: bool)' | Enable or disable runtime guards |
| 'Sanity(what: SafetyWhat, value: bool)' | Enable or disable static proven-fault checks |
| 'Warning(what: string, level: WarningLevel)' | Disable, restore, or promote named warnings |
| 'Trusted(reason: string)' | Say why a function or a block is right, where the compiler cannot know it |
| 'NeedsTrust(reason: string)' | Say why a function is dangerous to call, for what no clause can say |
| 'StrictSafety()' | Ask for the strict safety rules in a file |
| 'NeverLocks()' | Give 'never locks' to each function of a file that says nothing about locks |
| 'EndsGroup()' | Give a name to a list of clauses 'ends any', for the clauses 'ends' of other functions |
| 'BorrowSummary(returns, stores = 0, into = 0, frees = 0, reallocates = 0, returnsPayload = 0, ..., returnsFields = "", freesFields = "", resetsFields = "", writesFields = "", writesFieldsComplete = false)' | Describe pointer escape, payload borrowing, and invalidation behavior |

'View', 'Up' and 'Trusted' prepare the strict safety rules, and 'swc audit' counts them. In a file with
'StrictSafety', the compiler checks the locks today: what 'GuardedBy' names is used with its lock, a
lock is only taken under one of a lower 'Level', and the clauses 'holds', 'locks', 'waits' and
'never locks' are right. A lock is taken by 'Swag.scopedLock', and by hand only under 'Trusted'.
It also checks the tasks: what a task can write is for it alone until its 'join', a turn of
'parallel for' writes the element of its own index, and a global that changes is atomic, 'tls', or
guarded by a lock. What 'BoundTo' names is only used by the work submitted to this executor, and by the
functions 'where on' it, and none of these waits for its own executor. What a lock guards is not written from a value that an earlier scope of this lock
showed, unless the code says 'Swag.stale(value)', nor an atomic from its own 'load'.

'NeedsTrust' is for a function whose callers answer for something that its signature cannot say, such as the number of
elements behind a '[*]' pointer. In a file with 'StrictSafety', only trusted code calls the function or takes its address,
and the error gives the reason. The mark says nothing of the body, which is checked as any other one. An operator cannot
have the mark, and a method that implements one of an interface has it only when the interface says it too.

'NeverLocks' is for a file whose functions take no lock, or few of them: it writes the clause 'never locks' for
each function that has neither 'locks', 'waits' nor 'never waits'. The clause is checked as if the function had it,
so a function that takes a lock says so.

'SafetyWhat' is shared by runtime safety and static sanity, although not every
flag has meaningful behavior in both systems. See the dedicated safety and
sanity chapters before overriding defaults.

'BorrowSummary' is emitted automatically for ordinary Swag functions. Write it
manually only for a foreign declaration whose ownership behavior the compiler
cannot inspect. Generated module APIs encode first-level fields of a returned
carrier that borrow a parameter in 'returnsFields'. Each entry contains a
parameter index, a colon, and the field name as hexadecimal UTF-8 bytes;
multiple entries use semicolons. 'freesFields' names first-level pointer fields
of pointer parameters whose contents the function releases. 'resetsFields'
names those fields when the function also leaves a live replacement in the field
on return; copies made before that replacement still refer to the released value.
'writesFields' lists first-level pointer fields a function may change. A generated
'writesFieldsComplete: true' means the list covers every possible write visible to
the compiler; callers can preserve provenance through bodyless API calls for fields
absent from the list. A partial or unavailable summary leaves every unlisted field
conservative. This write list is not a guarantee about the order of a write and a
release, and does not make a post-call field valid.

# Native Interoperability

```swag
#[Swag.Foreign(
    module: "native_module",
    function: "external_symbol",
    link: "native_import_library",
    callconv: .C)]
func localName(value: u32)->u32
```

'function' defaults to the local declaration name, 'link' defaults to the
module name, and 'callconv' defaults to the Swag ABI, so a native library
names 'Swag.CallConv.C' itself.

'Swag.CallingConvention(value: CallConv)' sets the ABI of a function declaration
or function type. Apply it to a callback function, function type alias, native
vtable struct, or enclosing scope when the target uses the C ABI. A foreign
declaration inherits it unless 'Foreign(callconv: ...)' states another ABI.

# Documentation

| Attribute | Purpose |
|---|---|
| 'NoDoc()' | Exclude an otherwise public declaration from generated API documentation |

Use 'Swag.NoDoc' only for declarations that are intentionally public but
unsuitable for the generated API reference, such as a non-generic function that a
public generic body calls once it expands in another module. It does not change
visibility or module API export. A type that only non-public fields name needs
neither 'public' nor 'Swag.NoDoc': it travels with the struct that embeds it.

See [Native documentation](#_002_011_native_documentation_swg) for ordinary '//'
contracts, '//!' file overviews, Markdown guides, and generation modes.
*/
