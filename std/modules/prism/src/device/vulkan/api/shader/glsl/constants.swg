#global internal
#global namespace Vulkan.Shader.Glsl

using Core, Math

enum ConstantKind: u32
{
    Scalar        // The bits of a bool, integer or float are `low` and `high`.
    Composite     // `count` constituents from `first`: a vector, matrix, array or struct.
    Null
    Undefined
    Specialization     // A scalar that `layout(constant_id = specId)` lets the pipeline change.
    SpecComposite      // A composite with a constituent that can change.
    SpecOperation      // `OpSpecConstantOp`: `opcode` applied to `count` operands from `first`.
}

// One constant of a [[ConstantTable]].
//
// A float of any size keeps the bits of its `f64` value, as glslang does, so folding does not
// round. [[ConstantTable.roundFloats]] gives it the bits of its type once the front end is done.
struct Constant
{
    kind:   ConstantKind
    type:   TypeId
    low:    u32     // Narrow integers keep the bits OpConstant takes: sign extended for signed ones.
    high:   u32
    count:  u32
    opcode: u32
    specId: u32
    first:  u32
}

// The constants of a module, each interned once, so equal constants have equal refs.
//
// The `int` values below `SmallCount` come first, so the most frequent constants need no lookup. A
// function body adds constants to an overlay whose `parent` is the frozen table of the module.
struct ConstantTable
{
    constants: Array!{Constant}
    parts:     Array!{Ref}     // Constituents and operands.
    slots:     InternSlots
    parent:    maybe *const ConstantTable
}

impl ConstantTable
{
    const SmallCount = 16_u32

    #[Swag.Inline]
    {
        mtd const get(id: Ref)->*const Constant
        {
            if (id & RefOverlay) == 0 and .parent
            {
                return ref .parent.constants[refIndex(id)]
            }

            return ref .constants[refIndex(id)]
        }

        mtd const part(id: Ref, index: u32)->Ref
        {
            let place = .get(id).first + index
            if (id & RefOverlay) == 0 and .parent
            {
                return .parent.parts[place]
            }

            return .parts[place]
        }

        mtd s32Constant(value: s32)->Ref
            where ends .constants
            where ends .parts
        {
            let bits = cast #bit(u32, value)
            return bits < SmallCount ? RefConstant | bits : .scalar(TypeInt, bits)
        }

        mtd boolean(value: bool)->Ref
            where ends .constants
            where ends .parts    => .scalar(TypeBool, value ? 1 : 0)
        mtd u32Constant(value: u32)->Ref
            where ends .constants
            where ends .parts => .scalar(TypeUInt, value)
        mtd f32Constant(value: f32)->Ref
            where ends .constants
            where ends .parts => .f64Constant(value)

        // Returns a constant of a `Float`, `Double` or `Float16` type.
        mtd f64Constant(value: f64, type: TypeId = TypeFloat)->Ref
            where ends .constants
            where ends .parts
        {
            let bits = cast #bit(u64, value)
            return .scalar(type, cast(u32, bits & Swag.U32.Max), cast(u32, bits >> 32))
        }

        // Returns the value of a float constant before [[roundFloats]].
        func f64Of(constant: *const Constant)->f64
        {
            return cast #bit(f64, (cast(u64, constant.high) << 32) | constant.low)
        }

        // Returns whether the pipeline can change the constant.
        mtd const isSpecialization(id: Ref)->bool => .get(id).kind >= .Specialization
    }

    // Empties the table, then adds the small integers.
    mtd reset()
        where ends .constants
        where ends .parts
    {
        .clear()
        .parent = null
        for value in SmallCount
        {
            discard .scalar(TypeInt, value)
        }
    }

    // Empties the table and makes it an overlay of `parent`, which must not change while it serves.
    mtd resetOverlay(parent: *const ConstantTable)
        where .parent keeps parent
    {
        .clear()
        .parent = parent
    }

    private mtd clear()
    {
        .constants.clear()
        .parts.clear()
        .slots.clear()
    }

    // Returns the constant of a scalar `type` with the bits `low` and `high`.
    mtd scalar(type: TypeId, low: u32, high: u32 = 0)->Ref
        where ends .constants
        where ends .parts
    {
        return .add(Constant{kind: .Scalar, type: type, low: low, high: high}, [])
    }

    // Returns the zero of any type that holds no opaque object.
    mtd zero(type: TypeId)->Ref
        where ends .constants
        where ends .parts      => .add(Constant{kind: .Null, type: type}, [])
    mtd undefined(type: TypeId)->Ref
        where ends .constants
        where ends .parts => .add(Constant{kind: .Undefined, type: type}, [])

    // Returns the scalar `layout(constant_id = specId)` declares, with its default bits.
    mtd specialization(type: TypeId, specId, low: u32, high: u32 = 0)->Ref
        where ends .constants
        where ends .parts
    {
        return .add(Constant{kind: .Specialization, type: type, low: low, high: high, specId: specId}, [])
    }

    // Returns the vector, matrix, array or struct made of `parts`.
    mtd composite(type: TypeId, parts: [..] const Ref)->Ref
        where ends .constants
        where ends .parts
    {
        var kind = ConstantKind.Composite
        for part in parts where .isSpecialization(part)
        {
            kind = .SpecComposite
        }

        return .add(Constant{kind: kind, type: type, count: cast(u32, parts.count)}, parts)
    }

    // Returns `opcode` applied to `operands`, of which one at least can change with the pipeline.
    mtd operation(type: TypeId, opcode: SpvOp, operands: [..] const u32)->Ref
        where ends .constants
        where ends .parts
    {
        let count = cast(u32, operands.count)
        return .add(Constant{kind: .SpecOperation, type: type, opcode: cast(u32, opcode), count: count}, operands)
    }

    // Returns the constant equal to `constant`, adding it when no table holds it.
    mtd add(constant: Constant, parts: [..] const Ref)->Ref
        where ends .constants
        where ends .parts
    {
        let hash = hashOf(ref constant, parts)
        if let parent = .parent
        {
            for index in parent.slots.probe(hash) where parent.isSame(index, ref constant, parts)
            {
                return RefConstant | index
            }
        }

        let flags = .parent ? RefOverlay | RefConstant : RefConstant
        for index in .slots.probe(hash) where .isSame(index, ref constant, parts)
        {
            return flags | index
        }

        let index = cast(u32, .constants.count)
        var added = constant
        added.first = cast(u32, .parts.count)
        .parts.add(parts)
        .constants.add(added)
        .slots.insert(hash, index)
        return flags | index
    }
}

impl ConstantTable
{
    // Returns whether the constant at `index` of this very table equals `constant` made of `parts`.
    mtd const isSame(index: u32, constant: *const Constant, parts: [..] const Ref)->bool
    {
        let candidate = ref .constants[index]
        if not sameKey(candidate, constant)
        {
            return false
        }

        let first = .parts.storage() + candidate.first
        return parts.count == 0 or Memory.compare(first, parts.buffer, parts.count * #sizeof(Ref)) == 0
    }

    // Returns the hash of `constant` made of `parts`.
    func hashOf(constant: *const Constant, parts: [..] const Ref)->u32
    {
        var hash = hashKey(constant)
        for part in parts
        {
            hash = mixHash(hash, part)
        }

        return hash
    }

    #[Swag.Inline]
    {
        // Compares the fields before `first`.
        func sameKey(left, right: *const Constant)->bool
        {
            const Mask: Simd.U32x4 = [Swag.U32.Max, Swag.U32.Max, Swag.U32.Max, 0]
            let a = cast([*] const Simd.U32x4, cast([*] const void, left))
            let b = cast([*] const Simd.U32x4, cast([*] const void, right))
            return Simd.bitwiseOr((a[0] ^ b[0]) | ((a[1] ^ b[1]) & Mask)) == 0
        }

        func hashKey(constant: *const Constant)->u32
        {
            const Factors0: Simd.U32x4 = [0x9E37_79B1, 0x85EB_CA77, 0xC2B2_AE3D, 0x27D4_EB2F]
            const Factors1: Simd.U32x4 = [0x1656_67B1, 0xD6E8_FEB9, 0xA5A3_5625, 0]
            let words = cast([*] const Simd.U32x4, cast([*] const void, constant))
            let sum   = Simd.sum(words[0] * Factors0 + words[1] * Factors1)
            return mixHash(sum, sum >> 15)
        }
    }
}

#assert(#offsetof(Constant.first) == 28)
