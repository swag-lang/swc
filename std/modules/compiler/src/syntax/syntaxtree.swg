#global public

using Core

// Refers to a node of a [[Compiler.SyntaxTree]]; zero refers to none.
alias NodeId = u32

// Refers to a token by its position in the [[Compiler.TokenList]].
alias TokenId = u32

// Stands for a token that is absent.
const NoToken = Swag.U32.Max

// Holds one node of a [[Compiler.SyntaxTree]].
//
// The meaning of the slots depends on the kind: see [[Compiler.AstLayout]]. Read them with
// [[Compiler.SyntaxTree.slot]], which hides where they are stored.
struct SyntaxNode
{
    public kind:      AstKind     // What the node is
    public flags:     u8          // Bits of [[Compiler.NodeFlag]], whose meaning depends on the kind
    public modifiers: u16         // Bits of [[Compiler.NodeModifier]]
    public token:     TokenId     // Token the node is reported at, usually its first one or its operator
    internal a:       u32         // First slot, or the index in the pool of all of them past two
    internal b:       u32         // Second slot
}

// Names the bits of [[Compiler.SyntaxNode.flags]], prefixed by the kind of node they apply to.
namespace NodeFlag
{
    const BlockTrailing        = 0x02_u8     // EmbeddedBlock: follows a call that may take it as code
    const FuncMethod           = 0x01_u8     // Functions, closures and their types: declared with `mtd`
    const FuncFallible         = 0x02_u8     // Same: declared with `fail`
    const FuncClosure          = 0x04_u8     // Same: has a capture list
    const FuncConst            = 0x08_u8     // FunctionDecl: `mtd const`
    const FuncImpl             = 0x10_u8     // FunctionDecl: `mtd impl`
    const FuncShort            = 0x20_u8     // FunctionDecl: the body is an expression after `=>`
    const FuncParallelBody     = 0x40_u8     // ClosureExpr: made by a `parallel for`
    const ClauseAny            = 0x01_u8     // ClauseDecl: `ends any Type`
    const ClauseTls            = 0x02_u8     // ClauseDecl: `ends tls`, which names no place
    const ClauseNew            = 0x04_u8     // ClauseDecl: `result keeps place`, whose result is a new object
    const MeConst              = 0x01_u8     // FunctionParamMe: `const me`
    const LambdaParamNamed     = 0x01_u8     // LambdaParam: the node token is its name
    const LambdaParamGenerated = 0x02_u8     // LambdaParam: made by a `parallel for`
    const CaptureAddress       = 0x01_u8     // ClosureArgument: `ref name`
    const CaptureVar           = 0x02_u8     // ClosureArgument: `var name`
    const CaptureConst         = 0x04_u8     // ClosureArgument: `const name`
    const CaptureMove          = 0x08_u8     // ClosureArgument: `#move name`
    const CaptureReduce        = 0x10_u8     // ClosureArgument: `reduce name with +`, whose alias is the operator
    const NameInDefined        = 0x01_u8     // Identifier: inside `#defined(...)`
    const NameCallee           = 0x02_u8     // Identifier: called by its parent
    const NameInCapture        = 0x04_u8     // Identifier: inside a capture list
    const MemberCallee         = 0x01_u8     // MemberAccessExpr, AutoMemberAccessExpr: called by its parent
    const MemberOptional       = 0x02_u8     // MemberAccessExpr: `?.`
    const MemberArgument       = 0x02_u8     // AutoMemberAccessExpr: inside a call argument
    const CallAttribute        = 0x01_u8     // CallExpr, IntrinsicCallExpr: applies an attribute
    const ArgumentShorthand    = 0x01_u8     // NamedArgument: `x` written for `x: x`
    const IsBinding            = 0x01_u8     // IsTypeExpr: followed by `as name`
    const CastExplicit         = 0x01_u8     // CastExpr: written in the source
    const TypeConst            = 0x01_u8     // QualifiedType: `const T`
    const TypeMaybe            = 0x02_u8     // QualifiedType: `maybe T`
    const CodeParamVar         = 0x01_u8     // CodeParam: `var name`
    const AccessMember         = 0x01_u8     // AccessModifier: applies to a field
    const AccessReadOnly       = 0x02_u8     // AccessModifier: `readonly`
    const VarVar               = 0x01_u8     // Declarations: `var`
    const VarConst             = 0x02_u8     // Declarations: `const`
    const VarLet               = 0x04_u8     // Declarations: `let`
    const VarParameter         = 0x08_u8     // Declarations: a function parameter
    const VarUsing             = 0x10_u8     // Declarations: a `using` field
    const VarForwardCopy       = 0x20_u8     // Declarations: the copy form of a `#fwd` parameter
    const LoopByAddress        = 0x01_u8     // ForeachStmt: `for ref name`
    const LoopIndexOnly        = 0x02_u8     // ForeachStmt: `for _, index`
    const LoopPartition        = 0x08_u8     // ForStmt: made by a `parallel for`
    const ParallelInclusive    = 0x01_u8     // ParallelForStmt: the high bound is included
    const ParallelFallible     = 0x02_u8     // ParallelForStmt: under `try`, `catch` or their family
    const ParallelCpu          = 0x04_u8     // ParallelForStmt: explicitly placed on the CPU
    const ParallelGpu          = 0x08_u8     // ParallelForStmt: explicitly placed on the GPU
    const RangeInclusive       = 0x01_u8     // RangeExpr: `to` rather than `until`
    const PatternDestructuring = 0x01_u8     // AssignList: destructures one value
    const PatternNamed         = 0x02_u8     // AssignList: `{field: name}`
    const PatternDeclaration   = 0x04_u8     // AssignList: declares the names
}

// Names the bits of [[Compiler.SyntaxNode.modifiers]].
//
// Declarations hold their storage there; every other node holds the `#` modifiers written after
// its token.
namespace NodeModifier
{
    const Bit         = 0x0001_u16     // `#bit`
    const UnConst     = 0x0002_u16     // `#unconst`
    const Fail        = 0x0004_u16     // `#fail`
    const NoFail      = 0x0008_u16     // `#nofail`
    const Promote     = 0x0010_u16     // `#prom`
    const Wrap        = 0x0020_u16     // `#wrap`
    const NoDrop      = 0x0040_u16     // `#nodrop`
    const Complete    = 0x0100_u16     // `#complete`
    const Move        = 0x0400_u16     // `#move`
    const Relocate    = 0x0800_u16     // `#relocate`
    const StoreLate   = 0x0001_u16     // Declarations: `late`
    const StoreTls    = 0x0002_u16     // Declarations: `tls`
    const StoreGlobal = 0x0004_u16     // Declarations: `global`
    const StoreGroup  = 0x0008_u16     // Declarations: `groupshared`
}

// Holds the syntax of one source as a flat array of nodes.
//
// A node costs sixteen bytes and refers to its children by index, so a tree is copied, stored and
// dropped as two arrays. Children come before their parent.
struct SyntaxTree
{
    public nodes:  Array!{SyntaxNode}     // Every node; the first one is [[Compiler.AstKind.Invalid]]
    public root:   NodeId                 // The [[Compiler.AstKind.File]] node
    internal pool: Array!{u32}            // Slots past two, and lists as a count followed by the items
}

impl SyntaxTree
{
    // Forgets every node and keeps the storage.
    mtd clear()
        where ends .nodes
        where ends .pool
    {
        .nodes.clear()
        .pool.clear()
        .root = 0
        .nodes.add(SyntaxNode{.Invalid, 0, 0, NoToken, 0, 0})
        .pool.add(0_u32)
    }

    // Grows the storage for a source of `tokenCount` tokens.
    mtd reserve(tokenCount: u64)
        where ends .nodes
        where ends .pool
    {
        .nodes.reserve(tokenCount + 16)
        .pool.reserve(tokenCount + 16)
    }

    // Gives back the storage that the nodes do not use.
    internal mtd fit()
    {
        fit(ref .nodes)
        fit(ref .pool)
    }

    // Adds a node of a kind that has at most two slots.
    #[Swag.NoInline]
    mtd add(kind: AstKind, token: TokenId, a = 0_u32, b = 0_u32, flags = 0_u8, modifiers = 0_u16)->NodeId
        where ends .nodes
    {
        let id   = cast(u32, .nodes.count)
        let node = ref .nodes.emplaceAddress()[0]
        node.kind      = kind
        node.flags     = flags
        node.modifiers = modifiers
        node.token     = token
        node.a         = a
        node.b         = b
        return id
    }

    // Adds a node of a kind that has more than two slots, all given in `slots`.
    mtd addWide(kind: AstKind, token: TokenId, flags: u8, modifiers: u16, slots: u32...)->NodeId
        where ends .nodes
        where ends .pool
    {
        let first = cast(u32, .pool.count)
        for slot in slots
        {
            .pool.add(slot)
        }

        return .add(kind, token, first, 0, flags, modifiers)
    }

    // Stores a list and returns the value of the slot that refers to it, zero when it is empty.
    mtd addList(items: [..] const u32)->u32
        where ends .pool
    {
        if items.count == 0
        {
            return 0
        }

        let first = cast(u32, .pool.count)
        .pool.add(cast(u32, items.count))
        .pool.add(items)
        return first
    }

    // Returns a node.
    #[Swag.Inline]
    mtd const node(id: NodeId)->*const SyntaxNode => ref .nodes[id]

    // Returns the kind of a node.
    #[Swag.Inline]
    mtd const kindOf(id: NodeId)->AstKind
        where never writes => .nodes[id].kind

    // Returns the slot at `index`, one of the values of the [[Compiler.Slot]] enum of its kind.
    mtd const slot(id: NodeId, index: u32)->u32
        where never writes => .slotAt(id, index)

    // Does what [[Compiler.SyntaxTree.slot]] does, in the code of the caller.
    #[Swag.Inline]
    internal mtd const slotAt(id: NodeId, index: u32)->u32
        where never writes
    {
        let node = ref .nodes[id]
        if node.kind.isWide()
        {
            return .pool[node.a + index]
        }

        return index == 0 ? node.a : node.b
    }

    // Replaces the slot at `index`.
    mtd setSlot(id: NodeId, index, value: u32)
    {
        let node = ref .nodes[id]
        if node.kind.slotCount() > 2
        {
            .pool[node.a + index] = value
        }
        else if index == 0
        {
            node.a = value
        }
        else
        {
            node.b = value
        }
    }

    // Returns the items of the list a slot refers to.
    //
    // The view is valid until the tree changes.
    mtd const list(slot: u32)->[..] const u32
        where never writes
    {
        let storage = .pool.storage()
        return Swag.makeSlice(cast([*] const u32, storage + slot + 1), slot == 0 ? 0_u64 : cast(u64, storage[slot]))
    }

    // Returns the items of the list held by the slot at `index` of a node.
    mtd const listOf(id: NodeId, index: u32)->[..] const u32
        where never writes => .list(.slot(id, index))

    // Appends the children of a node to `result`, in source order, without the absent ones.
    mtd const children(id: NodeId, result: *Array!{NodeId})
        where ends result
    {
        let layout = .nodes[id].kind.layoutPtr()
        for i in cast(u32, layout.count)
        {
            let value = .slotAt(id, i)
            if value == 0
            {
                continue
            }

            if layout.slots[i] == .Node
            {
                result.add(value)
            }
            else if layout.slots[i] == .List
            {
                for child in .list(value) where child != 0
                {
                    result.add(child)
                }
            }
        }
    }

    // Returns the memory the tree holds, in bytes.
    mtd const byteSize()->u64 => .nodes.count * #sizeof(SyntaxNode) + .pool.count * #sizeof(u32)
}
