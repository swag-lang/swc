#global internal
#global namespace Vulkan.Shader.Glsl

using Core, Math

// A type: a [[Ref]] of kind [[RefType]].
alias TypeId = u32

// The number type of a scalar and of the components of a vector or matrix.
enum Scalar: u8
{
    Void
    Bool
    Int
    UInt
    Float
    Double
    Int8
    UInt8
    Int16
    UInt16
    Float16
    Int64
    UInt64
}

enum TypeKind: u8
{
    Void
    Scalar
    Vector     // `rows` components.
    Matrix     // `columns` columns of `rows` components.
    Array      // `length` elements.
    RuntimeArray
    Struct           // `length` members from `first` in the member table.
    Pointer          // To `element`, in `storage`.
    Function         // Returns `element`; `length` parameter types from `first` in the parameter table.
    Image            // `image` describes it.
    Sampler          // `sampler`, or `samplerShadow` when `image.shadow`: one SPIR-V type.
    SampledImage     // Of image type `element`; `image.shadow` for a shadow sampler.
    AccelerationStructure
    RayQuery
}

// The memory layout rules a type follows. Types that live in blocks carry offsets and strides
// and are not the same SPIR-V types as those of plain variables.
enum LayoutRules: u8
{
    None
    Std140
    Std430
    Scalar
}

// Describes an image as `OpTypeImage` does. `sampled` is 1 for a texture, 2 for a storage image.
struct ImageShape
{
    dim:          SpvDim
    format:       SpvImageFormat
    sampled:      u8
    arrayed:      bool
    multisampled: bool
    shadow:       bool
}

// One type of a [[TypeTable]].
//
// The fields up to `source` tell two types apart; the rest follows from them. The parameters of a
// function count too, and a struct of the shader equals no other.
struct Type
{
    kind:      TypeKind
    scalar:    Scalar     // Scalar type of a scalar, a vector, a matrix, or the texels of an image.
    rows:      u8 = 1     // Components of a scalar (one), a vector, or a matrix column.
    columns:   u8 = 1
    rules:     LayoutRules     // Explicit layout of an array or struct.
    isBlock:   bool            // An interface block, decorated `Block`.
    rowMajor:  bool            // The default matrix order of the members of a laid out struct.
    distinct:  bool            // A struct the shader names.
    storage:   SpvStorage      // Storage class of a pointer.
    image:     ImageShape
    element:   TypeId     // Component, column, element, pointed or returned type, or image of a sampled image.
    length:    u32
    lengthRef: Ref        // Specialization constant that sizes an array, else zero.
    stride:    u32        // Array stride under explicit rules.
    name:      NameId     // Name of a struct.
    source:    TypeId     // The struct without layout that a laid out struct comes from.
    first:     u32
    size:      u32     // Bytes and alignment of an array or struct under explicit rules.
    alignment: u32
    nesting:   u32     // How many arrays and structs are one in the other, this one included. Not in the key.
}

// Qualifiers of a struct or block member that reach the SPIR-V.
#[Swag.EnumFlags]
enum MemberFlags: u16
{
    RowMajor
    ReadOnly
    WriteOnly
    Coherent
    Volatile
    Restrict
    Flat
    NoPerspective
    Centroid
    Sample
    Invariant
    PerPrimitive
    Patch
    ColumnMajor     // Stated by the member, against a default that is row major.
}

// One member of a struct.
struct TypeMember
{
    name:         NameId
    type:         TypeId
    offset:       u32 = Swag.U32.Max     // `layout(offset)` of a block member, then its place under explicit rules.
    alignment:    u32     // `layout(align)` of a block member.
    matrixStride: u32     // Of a matrix, or of an array of matrices, under explicit rules.
    flags:        MemberFlags
    location:     u32 = Swag.U32.Max
    component:    u32 = Swag.U32.Max
    builtIn:      u32 = Swag.U32.Max     // `SpvBuiltIn` of a member of `gl_PerVertex` and its peers.
}

// The types every module starts with, at fixed places. Vectors follow their scalar.
//
// `scalarType`, `vectorType` and `matrixType` compute the id of any numeric type without a lookup.
const TypeVoid  = RefType
const TypeBool  = RefType + 1
const TypeInt   = RefType + 5
const TypeUInt  = RefType + 9
const TypeFloat = RefType + 13

// The types of a module, each interned once, so equal types have equal ids.
//
// A function body adds types to an overlay whose `parent` is the frozen table of the module.
struct TypeTable
{
    types:      Array!{Type}
    members:    Array!{TypeMember}
    parameters: Array!{TypeId}
    slots:      InternSlots
    words:      [OpaqueWordCount] TypeId     // The type of each opaque type word already asked for.
    pointers:   [32] RecentPointer           // The latest answers of [[TypeTable.pointer]].
    parent:     maybe *const TypeTable
}

// A pointer type by what [[TypeTable.pointer]] takes. Access chains ask for the same few all the time.
struct RecentPointer
{
    storage: SpvStorage
    type:    TypeId
    pointer: TypeId
}

// The bytes, alignment and matrix stride of a type under layout rules.
struct Extent
{
    size:         u32
    alignment:    u32
    matrixStride: u32
}

// Every value of [[Scalar]], in order.
private const NumericScalars: [..] const Scalar = [
    .Void, .Bool, .Int, .UInt, .Float, .Double, .Int8, .UInt8,
    .Int16, .UInt16, .Float16, .Int64, .UInt64]

private const FirstNumericWord = cast(u32, Word.T_void)
private const FirstOpaqueWord  = cast(u32, Word.T_sampler1D)
private const OpaqueWordCount  = cast(u32, Word.T_atomic_uint) - FirstOpaqueWord + 1

// The [[TypeId]] of the words from `T_void` to `T_f64mat4x4`.
private const NumericWordTypes = #run
{
    var result: [FirstOpaqueWord - FirstNumericWord] TypeId
    var at = 0_u32
    for scalar in NumericScalars
    {
        result[at] = TypeTable.scalarType(scalar)
        at         += 1
    }

    for type in [TypeInt, TypeUInt, TypeFloat, TypeTable.scalarType(.Double)]
    {
        result[at] = type
        at         += 1
    }

    // Vectors of 2 to 4 components, scalar by scalar.
    let vectorScalars = [
        Scalar.Bool, .Int, .UInt, .Float, .Double, .Int8, .UInt8, .Int16,
        .UInt16, .Float16, .Int64, .UInt64, .Int, .UInt, .Float, .Double]
    for scalar in vectorScalars
    {
        for rows in 2_u32 to 4
        {
            result[at] = TypeTable.vectorType(scalar, rows)
            at         += 1
        }
    }

    // Square matrices, then every shape, columns first.
    for scalar in [Scalar.Float, .Double, .Float16, .Float, .Double]
    {
        for size in 2_u32 to 4
        {
            result[at] = TypeTable.matrixType(scalar, size, size)
            at         += 1
        }

        for columns in 2_u32 to 4
        {
            for rows in 2_u32 to 4
            {
                result[at] = TypeTable.matrixType(scalar, columns, rows)
                at         += 1
            }
        }
    }

    return result
}

impl TypeTable
{
    #[Swag.Inline]
    {
        func scalarType(scalar: Scalar)->TypeId => scalar == .Void ? TypeVoid : RefType + 1 + (cast(u32, scalar) - 1) * 4

        // Returns the vector of `rows` components, or the scalar for one.
        func vectorType(scalar: Scalar, rows: u32)->TypeId => scalarType(scalar) + rows - 1

        // Returns a matrix of 2 to 4 columns and rows of `Float`, `Double` or `Float16`.
        func matrixType(scalar: Scalar, columns, rows: u32)->TypeId
        {
            return RefType + FirstMatrix + (scalar == .Double ? 9 : scalar == .Float16 ? 18 : 0) + (columns - 2) * 3 + rows - 2
        }

        // Returns the type `id` names, in this table or its parent.
        mtd const get(id: TypeId)->*const Type
        {
            if (id & RefOverlay) == 0 and .parent
            {
                return ref .parent.types[refIndex(id)]
            }

            return ref .types[refIndex(id)]
        }

        // Returns member `index` of the struct `id`.
        mtd const member(id: TypeId, index: u32)->*const TypeMember
        {
            let place = .get(id).first + index
            if (id & RefOverlay) == 0 and .parent
            {
                return ref .parent.members[place]
            }

            return ref .members[place]
        }

        // Returns the type of parameter `index` of the function type `id`.
        mtd const parameter(id: TypeId, index: u32)->TypeId
        {
            let place = .get(id).first + index
            if (id & RefOverlay) == 0 and .parent
            {
                return .parent.parameters[place]
            }

            return .parameters[place]
        }
    }

    const FirstMatrix = 49_u32
}

impl TypeTable
{
    // Empties the table, then adds the types at fixed places.
    mtd reset()
        where ends .types
    {
        .clear()
        .parent = null

        discard .add(Type{kind: .Void})
        for scalar in NumericScalars where scalar != .Void
        {
            let scalarId = .add(Type{kind: .Scalar, scalar: scalar})
            for rows in 2_u8 to 4
            {
                discard .add(Type{kind: .Vector, scalar: scalar, rows: rows, element: scalarId})
            }
        }

        for scalar in [Scalar.Float, .Double, .Float16]
        {
            for columns in 2_u32 to 4
            {
                for rows in 2_u32 to 4
                {
                    discard .matrix(scalar, columns, rows)
                }
            }
        }
    }

    // Empties the table and makes it an overlay of `parent`, which must not change while it serves.
    mtd resetOverlay(parent: *const TypeTable)
        where .parent keeps parent
    {
        .clear()
        .parent = parent
    }

    private mtd clear()
    {
        .types.clear()
        .members.clear()
        .parameters.clear()
        .slots.clear()
        Memory.clear(ref .words[0], #sizeof(.words))
        Memory.clear(ref .pointers[0], #sizeof(.pointers))
    }

    // Returns the array of `length` elements. `lengthRef` is the specialization constant that sizes it.
    mtd array(element: TypeId, length: u32, lengthRef: Ref = NoRef)->TypeId
        where ends .types
    {
        let nesting = .get(element).nesting + 1
        return .add(Type{kind: .Array, element: element, length: length, lengthRef: lengthRef, nesting: nesting})
    }

    mtd runtimeArray(element: TypeId)->TypeId
        where ends .types
    {
        return .add(Type{kind: .RuntimeArray, element: element, nesting: .get(element).nesting + 1})
    }

    mtd pointer(storage: SpvStorage, type: TypeId)->TypeId
        where ends .types
    {
        let recent = ref .pointers[(type ^ cast(u32, storage)) % 32]
        if recent.type != type or recent.storage != storage
        {
            recent.type    = type
            recent.storage = storage
            recent.pointer = .add(Type{kind: .Pointer, storage: storage, element: type})
        }

        return recent.pointer
    }

    private mtd matrix(scalar: Scalar, columns, rows: u32)->TypeId
    {
        var type: Type
        type.kind    = .Matrix
        type.scalar  = scalar
        type.rows    = cast(u8, rows)
        type.columns = cast(u8, columns)
        type.element = vectorType(scalar, rows)
        return .add(type)
    }

    mtd image(texel: Scalar, shape: ImageShape)->TypeId
        where ends .types
    {
        return .add(Type{kind: .Image, scalar: texel, image: shape})
    }

    // Returns the combined sampler of the texture type `image`.
    mtd sampledImage(image: TypeId, shadow: bool = false)->TypeId
        where ends .types
    {
        var texture = deref .get(image)
        var element = image
        if texture.image.shadow != shadow
        {
            texture.image.shadow = shadow
            element = .add(texture)
        }

        return .add(Type{kind: .SampledImage, scalar: texture.scalar, image: texture.image, element: element})
    }

    mtd sampler(shadow: bool = false)->TypeId
        where ends .types => .add(Type{kind: .Sampler, image: {shadow: shadow}})

    // Returns the image type `image` with texels stored as `format`.
    mtd withFormat(image: TypeId, format: SpvImageFormat)->TypeId
        where ends .types
    {
        var type = deref .get(image)
        type.image.format = format
        return .add(type)
    }

    // Returns the type of the functions that take `parameters`.
    mtd function(returnType: TypeId, parameters: [..] const TypeId)->TypeId
        where ends .parameters
        where ends .types
    {
        func same(table: *const TypeTable, index: u32, type: *const Type, parameters: [..] const TypeId)->bool
        {
            let candidate = ref table.types[index]
            let first     = table.parameters.storage() + candidate.first
            return sameKey(candidate, type) and
                   Memory.compare(first, parameters.buffer, parameters.count * #sizeof(TypeId)) == 0
        }

        var type = Type{kind: .Function, element: returnType, length: cast(u32, parameters.count)}
        var hash = hashKey(ref type)
        for parameter in parameters
        {
            hash = mixHash(hash, parameter)
        }

        if let parent = .parent
        {
            for index in parent.slots.probe(hash) where same(parent, index, ref type, parameters)
            {
                return RefType | index
            }
        }

        for index in .slots.probe(hash) where same(me, index, ref type, parameters)
        {
            return .own(index)
        }

        type.first = cast(u32, .parameters.count)
        .parameters.add(parameters)
        return .append(type, hash)
    }

    // Returns the struct a built-in such as `modf` gives: it has no name, and equal members make
    // equal structs.
    mtd resultStruct(first, second: TypeId)->TypeId
        where ends .members
        where ends .types
    {
        func same(table: *const TypeTable, index: u32, first, second: TypeId)->bool
        {
            let candidate = ref table.types[index]
            if candidate.kind != .Struct or candidate.source or candidate.length != 2
            {
                return false
            }

            let members = table.members.storage() + candidate.first
            return members[0].type == first and members[1].type == second
        }

        var type = Type{kind: .Struct, length: 2}
        let hash = mixHash(mixHash(hashKey(ref type), first), second)
        if let parent = .parent
        {
            for index in parent.slots.probe(hash) where same(parent, index, first, second)
            {
                return RefType | index
            }
        }

        for index in .slots.probe(hash) where same(me, index, first, second)
        {
            return .own(index)
        }

        type.first = cast(u32, .members.count)
        .members.add(TypeMember{type: first})
        .members.add(TypeMember{type: second})
        return .append(type, hash)
    }

    // Adds a struct of the shader, distinct from every other. `members` are copied.
    mtd structType(name: NameId, members: [..] const TypeMember, isBlock: bool = false)->TypeId
        where ends .members
        where ends .types
    {
        var type: Type
        type.kind     = .Struct
        type.distinct = true
        type.isBlock  = isBlock
        type.name     = name
        type.length   = cast(u32, members.count)
        type.first    = cast(u32, .members.count)
        for member in members
        {
            type.nesting = Math.max(type.nesting, .get(member.type).nesting)
        }

        type.nesting += 1
        .members.add(members)
        .types.add(type)
        return .own(cast(u32, .types.count) - 1)
    }

    // Returns the type a `T_` [[Word]] names, an image without a format. Zero for one Vulkan has not.
    mtd wordType(word: u32)->TypeId
        where ends .types
    {
        if word < FirstOpaqueWord
        {
            return NumericWordTypes[word - FirstNumericWord]
        }

        let place = word - FirstOpaqueWord
        if .parent and .parent.words[place]
        {
            return .parent.words[place]
        }

        if not .words[place]
        {
            .words[place] = .opaqueType(word)
        }

        return .words[place]
    }

    private mtd opaqueType(word: u32)->TypeId
    {
        // The shapes of a family of textures or images, in the order of its words.
        const Shapes: [11] ImageShape = [
            {dim: .D1},
            {dim: .D2},
            {dim: .D3},
            {dim: .Cube},
            {dim: .Rect},
            {dim: .D1, arrayed: true},
            {dim: .D2, arrayed: true},
            {dim: .Cube, arrayed: true},
            {dim: .Buffer},
            {dim: .D2, multisampled: true},
            {dim: .D2, arrayed: true, multisampled: true}]
        const ShadowShapes: [7] ImageShape = [
            {dim: .D1},
            {dim: .D2},
            {dim: .Rect},
            {dim: .D1, arrayed: true},
            {dim: .D2, arrayed: true},
            {dim: .Cube},
            {dim: .Cube, arrayed: true}]
        const Texels: [3] Scalar = [.Float, .Int, .UInt]
        const FirstImage64       = cast(u32, Word.T_i64image1D)
        const FirstShadow        = cast(u32, Word.T_sampler1DShadow)
        const TexelWords         = cast(u32, Word.T_isampler1D) - FirstOpaqueWord

        switch word
        {
        case cast(u32, Word.T_sampler):       return .sampler()
        case cast(u32, Word.T_samplerShadow): return .sampler(shadow: true)
        case cast(u32, Word.T_accelerationStructureEXT): return .add(Type{kind: .AccelerationStructure})
        case cast(u32, Word.T_rayQueryEXT):   return .add(Type{kind: .RayQuery})
        case cast(u32, Word.T_atomic_uint):   return 0
        default: break
        }

        if word >= FirstShadow
        {
            var shape = ShadowShapes[word - FirstShadow]
            shape.sampled = 1
            return .sampledImage(.image(.Float, shape), shadow: true)
        }

        if word >= FirstImage64
        {
            let place = word - FirstImage64
            var shape = Shapes[place % 11]
            shape.sampled = 2
            return .image(place < 11 ? .Int64 : .UInt64, shape)
        }

        // Combined samplers, textures, images, then the two subpass inputs.
        let texel  = Texels[(word - FirstOpaqueWord) / TexelWords]
        let place  = (word - FirstOpaqueWord) % TexelWords
        let family = place / 11
        if family == 3
        {
            return .image(texel, {dim: .SubpassData, sampled: 2, multisampled: place % 11 == 1})
        }

        // SPIR-V 1.6 has no combined sampler of a texel buffer: `samplerBuffer` is `textureBuffer`.
        var shape = Shapes[place % 11]
        shape.sampled = family == 2 ? 2 : 1
        let image = .image(texel, shape)
        return family == 0 and shape.dim != .Buffer ? .sampledImage(image) : image
    }

    // Returns `type` with its explicit layout under `rules`: offsets, strides, and `uint` for `bool`.
    //
    // Matrices whose members do not state an order take `rowMajor`.
    mtd laidOut(type: TypeId, rules: LayoutRules, rowMajor: bool)->TypeId
        where ends .members
        where ends .types
    {
        var result = deref .get(type)
        switch result.kind
        {
        case .Scalar, .Vector:
            return result.scalar == .Bool ? vectorType(.UInt, result.rows) : type

        case .Array, .RuntimeArray:
            result.element = .laidOut(result.element, rules, rowMajor)
            result.rules   = rules
            let element = .extent(result.element, rules, rowMajor)
            result.alignment = rules == .Std140 ? Math.max(element.alignment, 16_u32) : element.alignment
            result.stride    = alignUp(element.size, result.alignment)
            result.size      = result.stride * result.length
            if rules == .Scalar and result.length
            {
                result.size -= result.stride - element.size
            }

            return .add(result)

        case .Struct:
            result.rules    = rules
            result.rowMajor = rowMajor
            result.distinct = false
            result.source   = type
            let hash = hashKey(ref result)
            for index in .slots.probe(hash) where sameKey(ref .types[index], ref result)
            {
                return .own(index)
            }

            .layOutMembers(type, ref result)
            return .append(result, hash)

        default:
            return type
        }
    }

    // Adds the members of the struct `source` with their layout, and completes `result` with their
    // place, its size and its alignment.
    private mtd layOutMembers(source: TypeId, result: *Type)
    {
        // Nested structs first, so the members added below are contiguous.
        let rules = result.rules
        for index in result.length
        {
            let member = .member(source, index)
            let flags  = member.flags
            discard .laidOut(member.type, rules, isRowMajor(flags, result.rowMajor))
        }

        result.first     = cast(u32, .members.count)
        result.alignment = rules == .Std140 ? 16 : 1
        var place = 0_u32
        for index in result.length
        {
            var member   = deref .member(source, index)
            let rowMajor = isRowMajor(member.flags, result.rowMajor)
            member.type = .laidOut(member.type, rules, rowMajor)
            let extent = .extent(member.type, rules, rowMajor)
            if member.offset != Swag.U32.Max
            {
                place = member.offset
            }

            place               = alignUp(place, Math.max(extent.alignment, member.alignment))
            member.offset       = place
            member.matrixStride = extent.matrixStride
            member.flags        = member.flags & ~(MemberFlags.RowMajor | .ColumnMajor)
            if rowMajor and extent.matrixStride
            {
                member.flags |= .RowMajor
            }

            .members.add(member)
            place += extent.size
            result.alignment = Math.max(result.alignment, extent.alignment)
        }

        result.size = rules == .Scalar ? place : alignUp(place, result.alignment)
    }

    // Lays out again the members of the struct `type`, after a change of a member of its source.
    mtd layOutAgain(type: TypeId)
        where ends .members
        where ends .types
    {
        var result = deref .get(type)
        .layOutMembers(result.source, ref result)
        .types[refIndex(type)] = result
    }

    // Returns the extent of `type`, which has its layout already.
    mtd const extent(type: TypeId, rules: LayoutRules, rowMajor: bool)->Extent
    {
        // Scalars align to themselves under every rule, vectors as 2 or 4 components except under
        // the scalar rules.
        func vectorAlignment(rules: LayoutRules, scalar: Scalar, rows: u32)->u32
        {
            return scalarBytes(scalar) * (rules == .Scalar ? 1 : rows == 3 ? 4 : rows)
        }

        let described = .get(type)
        switch described.kind
        {
        case .Scalar, .Vector:
            let size = scalarBytes(described.scalar) * described.rows
            return {size, vectorAlignment(rules, described.scalar, described.rows), 0}

        case .Matrix:

            // An array of `count` vectors of `rows` components.
            let rows      = rowMajor ? described.columns : described.rows
            let count     = rowMajor ? described.rows : described.columns
            var alignment = vectorAlignment(rules, described.scalar, rows)
            if rules == .Std140
            {
                alignment = Math.max(alignment, 16_u32)
            }

            let stride = alignUp(scalarBytes(described.scalar) * rows, alignment)
            return {stride * count, alignment, stride}

        case .Array, .RuntimeArray:
            return {described.size, described.alignment, .extent(described.element, rules, rowMajor).matrixStride}

        case .Struct:
            return {described.size, described.alignment, 0}

        default:
            return {0, 1, 0}
        }
    }

    // Returns the type without explicit layout that `type` was laid out from. A `uint` that stands
    // for a `bool` stays a `uint`: only the plain struct remembers it.
    mtd plain(type: TypeId)->TypeId
        where ends .types
    {
        let described = deref .get(type)
        switch described.kind
        {
        case .Struct:       return described.source ? described.source : type
        case .Array:        return .array(.plain(described.element), described.length, described.lengthRef)
        case .RuntimeArray: return .runtimeArray(.plain(described.element))
        default:            return type
        }
    }

    // Returns whether a value of `type` holds an image, a sampler or another opaque object.
    mtd const isOpaque(type: TypeId)->bool
    {
        let described = .get(type)
        switch described.kind
        {
        case .Image, .Sampler, .SampledImage, .AccelerationStructure, .RayQuery:
            return true

        case .Array, .RuntimeArray:
            return .isOpaque(described.element)

        case .Struct:
            for index in described.length where .isOpaque(.member(type, index).type)
            {
                return true
            }

            return false

        default:
            return false
        }
    }

    // Returns how many locations a stage input or output of `type` takes.
    mtd const locationCount(type: TypeId)->u32
    {
        let described = .get(type)
        switch described.kind
        {
        case .Vector:
            return described.scalar == .Double and described.rows > 2 ? 2 : 1

        case .Matrix:
            return described.columns * .locationCount(described.element)

        case .Array:
            return described.length * .locationCount(described.element)

        case .RuntimeArray:
            return .locationCount(described.element)

        case .Struct:
            var count = 0_u32
            for index in described.length
            {
                count += .locationCount(.member(type, index).type)
            }

            return count

        default:
            return 1
        }
    }

    // Returns the type equal to `type`, adding it when no table holds it. Functions and structs
    // have methods of their own.
    mtd add(type: Type)->TypeId
        where ends .types
    {
        let hash = hashKey(ref type)
        if let parent = .parent
        {
            for index in parent.slots.probe(hash) where sameKey(ref parent.types[index], ref type)
            {
                return RefType | index
            }
        }

        for index in .slots.probe(hash) where sameKey(ref .types[index], ref type)
        {
            return .own(index)
        }

        return .append(type, hash)
    }

    private mtd append(type: Type, hash: u32)->TypeId
    {
        let index = cast(u32, .types.count)
        .types.add(type)
        .slots.insert(hash, index)
        return .own(index)
    }

    #[Swag.Inline]
    private mtd const own(index: u32)->TypeId => index | (.parent ? RefOverlay | RefType : RefType)
}

private impl TypeTable
{
    #[Swag.Inline]
    {
        func alignUp(value, alignment: u32)->u32 => (value + alignment - 1) & ~(alignment - 1)

        func isRowMajor(flags: MemberFlags, inherited: bool)->bool
        {
            return flags & .RowMajor != 0 or (inherited and flags & .ColumnMajor == 0)
        }

        // Compares the 48 bytes that end with `source`.
        func sameKey(left, right: *const Type)->bool
        {
            let a     = cast([*] const Simd.U32x4, cast([*] const void, left))
            let b     = cast([*] const Simd.U32x4, cast([*] const void, right))
            let delta = (a[0] ^ b[0]) | (a[1] ^ b[1]) | (a[2] ^ b[2])
            return Simd.bitwiseOr(delta) == 0
        }

        // Hashes the same 48 bytes: each word is multiplied by an odd factor of its own.
        func hashKey(type: *const Type)->u32
        {
            const Factors0: Simd.U32x4 = [0x9E37_79B1, 0x85EB_CA77, 0xC2B2_AE3D, 0x27D4_EB2F]
            const Factors1: Simd.U32x4 = [0x1656_67B1, 0xD6E8_FEB9, 0xA5A3_5625, 0x8CB9_2BA7]
            const Factors2: Simd.U32x4 = [0xF135_7AEB, 0x7A2D_5D4F, 0x5851_F42D, 0xB492_B66F]
            let words = cast([*] const Simd.U32x4, cast([*] const void, type))
            let sum   = Simd.sum(words[0] * Factors0 + words[1] * Factors1 + words[2] * Factors2)
            return mixHash(sum, sum >> 15)
        }
    }
}

#assert(#offsetof(Type.first) == 48)

// Mixes `value` into `hash`.
#[Swag.Inline]
func mixHash(hash, value: u32)->u32
{
    let product = (hash ^ value) * #wrap 0x9E37_79B1_u32
    return product ^ (product >> 15)
}

// Returns the bytes one component of `scalar` takes in memory.
func scalarBytes(scalar: Scalar)->u32
{
    switch scalar
    {
    case .Void:                     return 0
    case .Int8, .UInt8:             return 1
    case .Int16, .UInt16, .Float16: return 2
    case .Double, .Int64, .UInt64:  return 8
    default:                        return 4
    }
}
