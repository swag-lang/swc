#global #[Swag.StrictSafety]

namespace Swag
{
    // #########################################################
    // Type reflection
    // #########################################################

    // How two types are compared.
    #[EnumFlags]
    enum TypeCmpFlags
    {
        // Compare concrete types by their full scoped name.
        Strict   = 0
        // Also accept a const reference to a value represented by `any`.
        CastAny  = 1
        // Compare unscoped names instead of full scoped names.
        Unscoped = 2
    }

    // The kind of the typeinfo.
    enum TypeInfoKind: u8
    {
        // No valid type descriptor.
        Invalid
        Native            // The typeinfo is a [[TypeInfoNative]]. See [[TypeInfoNativeKind]] for the underlying type.
        Namespace         // The typeinfo is a [[TypeInfoNamespace]]
        Enum              // The typeinfo is a [[TypeInfoEnum]]
        Func              // The typeinfo is a [[TypeInfoFunc]]
        Lambda            // The typeinfo is a [[TypeInfoFunc]], but this is a lambda or a func
        Pointer           // The typeinfo is a [[TypeInfoPointer]]
        Array             // The typeinfo is a [[TypeInfoArray]]
        Slice             // The typeinfo is a [[TypeInfoSlice]]
        TypeListTuple     // The typeinfo is a [[TypeInfoStruct]]
        TypeListArray     // The typeinfo is a [[TypeInfoArray]]
        Variadic          // The typeinfo is a [[TypeInfoVariadic]]
        TypedVariadic     // The typeinfo is a [[TypeInfoVariadic]]
        CVariadic         // Reserved ABI value; no Swag type currently produces this kind.
        Struct            // The typeinfo is a [[TypeInfoStruct]]
        Generic           // The typeinfo is a [[TypeInfoGeneric]]
        Alias             // The typeinfo is a [[TypeInfoAlias]]
        CodeBlock         // The typeinfo is a [[TypeInfoCodeBlock]]
        Interface         // The typeinfo is a [[TypeInfoStruct]], but this is an interface
        Attribute         // The typeinfo is a [[TypeInfoFunc]], but this is an attribute
        Simd              // The typeinfo is a [[TypeInfoSimd]]
    }

    // The native type described by a [[TypeInfoNative]], whose 'kind' is 'TypeInfoKind.Native'.
    enum TypeInfoNativeKind: u8
    {
        // `void`.
        Void
        // Signed 8-bit integer.
        S8
        // Signed 16-bit integer.
        S16
        // Signed 32-bit integer.
        S32
        // Signed 64-bit integer.
        S64
        // Unsigned 8-bit integer.
        U8
        // Unsigned 16-bit integer.
        U16
        // Unsigned 32-bit integer.
        U32
        // Unsigned 64-bit integer.
        U64
        // 32-bit floating-point number.
        F32
        // 64-bit floating-point number.
        F64
        // Boolean.
        Bool
        // Unicode code point.
        Rune
        // UTF-8 string.
        String
        // Erased value with runtime type information.
        Any
        // Zero-terminated UTF-8 string pointer.
        CString
    }

    // Properties of a type, stored in each [[TypeInfo]].
    #[Swag.EnumFlags]
    enum TypeInfoFlags: u32
    {
        // No properties are set.
        Zero                 = 0x00000000
        PointerTypeInfo      = 0x00000001     // This is a pointer to a [[TypeInfo]] struct
        Integer              = 0x00000002     // This is a native integer
        Float                = 0x00000004     // This is a native float
        Unsigned             = 0x00000008     // This is a native unsigned integer
        HasPostCopy          = 0x00000010     // This is a struct with a 'opPostCopy'
        HasPostMove          = 0x00000020     // This is a struct with a 'opPostMove'
        HasDrop              = 0x00000040     // This is a struct with a 'opDrop'
        Strict               = 0x00000080     // This is an alias with the Swag.Strict attribute
        CanCopy              = 0x00000100     // This is a struct that can be copied
        Tuple                = 0x00000200     // This is a positional tuple
        CString              = 0x00000400     // This is a 'cstring'
        Generic              = 0x00000800     // This is a generic type
        PointerRef           = 0x00001000     // This is a reference
        PointerMoveRef       = 0x00002000     // This is a move reference
        PointerArithmetic    = 0x00004000     // This is a pointer to multiple values
        Character            = 0x00008000     // This is a 32 bits character
        Const                = 0x00010000     // This is const
        Nullable             = 0x00020000     // This is a nullable type
        RequiresExplicitInit = 0x00080000     // This type must be explicitly initialized
        HasDynamicStorage    = 0x00100000     // This value contains compiler-managed dynamic identity slots
        Record               = 0x00200000     // This is an anonymous record with named fields
        ReadOnlyStorage      = 0x00400000     // An 'any' value uses immutable backing storage
        TaggedUnion          = 0x00800000     // This descriptor provides a tag and its payload cases
        CompleteUnionCases   = 0x01000000     // Every payload of the tagged union appears in reflection
    }

    // Runtime representation of an interface value.
    //
    // A null method table means the interface is absent. A present interface may have a
    // null instance pointer when its methods do not access instance storage.
    struct Interface
    {
        public
        {
            obj: maybe *void     // Pointer to the associated struct instance
            #[Swag.View]
            itable: maybe [*] const maybe [*] void     // Pointer to the table: [0] type descriptor, then method pointers
        }
    }

    const ClosureCaptureBufferSize = 64     // Bytes a closure can capture inline

    // Runtime representation of a closure: its entry point and its captured values.
    struct ClosureValue
    {
        public
        {
            invoke:  maybe *void     // Function entry point.
            capture: [ClosureCaptureBufferSize] u8     // Inline storage for captured values.
        }
    }

    // One parameter of an attribute instance, as reflected at runtime.
    struct AttributeParam
    {
        public
        {
            name:  maybe string     // Name of the attribute parameter
            value: maybe any        // Optional default value
        }
    }

    // One attribute instance attached to a declaration, as reflected at runtime.
    struct Attribute
    {
        public
        {
            type:   maybe *const TypeInfo     // Descriptor of the attribute type.
            params: maybe [..] const AttributeParam     // Attribute parameters
        }
    }

    // Properties of a [[TypeValue]].
    #[EnumFlags]
    enum TypeValueFlags
    {
        // No declaration properties are set.
        Zero = 0
        // The compiler assigned the member's name automatically.
        AutoName
        // The field forwards member access with `using`.
        HasUsing
        LateInit     // 'late' field: starts null, receives its value later
        ReadOnly     // 'readonly' field: read anywhere, written only by the declaring type
        Internal     // 'internal' field: reached only inside the declaring module
        Private      // 'private' field: reached only by the declaring type
    }

    // Describes a named value of a type: a struct field, a function parameter, or an enum value.
    struct TypeValue
    {
        public
        {
            name:        maybe string                   // Name of the value
            pointedType: maybe *const TypeInfo          // Type of the value
            value:       maybe *const void              // Pointer to the constant value
            attributes:  maybe [..] const Attribute     // Associated attributes
            offset:      u32                            // Offset, in bytes
            crc:         u32                            // Unique CRC
            flags:       TypeValueFlags                 // Associated flags
            padding:     u32     // Reserved for descriptor layout.
        }
    }

    // A parameter reflected from a function type. Its name and attributes borrow the descriptor.
    struct TypeParameter
    {
        public
        {
            name:        maybe string     // Parameter name, when present.
            pointedType: maybe *const TypeInfo     // Parameter type.
            attributes:  maybe [..] const Attribute     // Attributes in declaration order.
        }
    }

    impl TypeParameter
    {
        // Copies the parameter into the common representation for reflected values.
        #[Swag.Inline, Swag.ConstExpr]
        public mtd const toValue()->TypeValue
            where never locks
        {
            return {name: .name, pointedType: .pointedType, attributes: .attributes}
        }
    }

    // A named member of an enum. Its name, value and attributes borrow the descriptor.
    struct TypeEnumValue
    {
        public
        {
            name:       maybe string     // Member name.
            value:      maybe *const void     // Address of the constant member value.
            attributes: maybe [..] const Attribute     // Attributes in declaration order.
            crc:        u32     // CRC of the member name.
        }

        private padding: u32     // Reserved for descriptor layout.
    }

    impl TypeEnumValue
    {
        // Copies the member into the common representation with its declaring enum type.
        #[Swag.Inline, Swag.ConstExpr]
        public mtd const toValue(owner: *const TypeInfoEnum)->TypeValue
            where never locks
        {
            return {name: .name, pointedType: cast(*const TypeInfo, owner), value: .value, attributes: .attributes, crc: .crc}
        }
    }

    struct TypeFieldDetails
    {
        #[Swag.View]
        name:        maybe [*] const u8
        pointedType: maybe *const TypeInfo
        attributes:  maybe [..] const Attribute
    }

    // A field borrowed from an immutable runtime type descriptor. Use `toValue` to copy it.
    #[Swag.NoCopy]
    struct TypeField
    {
        private
        {
            nameReference: s32
            typeReference: s32
            nameLength:    u32
        }

        public
        {
            offset: u32     // Offset of the field in its declaring structure, in bytes.
            crc:    u32     // CRC of the field name.
            flags:  TypeValueFlags     // Declaration properties of the field.
        }

        #[Swag.View]
        private details: maybe *const TypeFieldDetails
    }

    impl TypeField
    {
        #[Swag.Inline, Swag.ConstExpr]
        private func resolveReference(reference: *const s32)->[*] const u8
            where never locks
        {
            return cast([*] const u8, cast(*const void, reference)) + #sizeof(s32) + cast(s64, deref reference)
        }

        // Returns the borrowed name of the field.
        #[Swag.Inline, Swag.ConstExpr]
        public mtd const name()->maybe string
            where never locks
        {
            let address = .nameReference ? resolveReference(ref .nameReference) : .details?.name
            #[Swag.Trusted("The compiler wrote the name and its length in the type descriptor")]
            {
                return Swag.makeString(address, .nameLength)
            }
        }

        // Reports whether the field has the given name.
        #[Swag.Inline, Swag.ConstExpr]
        public mtd const hasName(value: maybe string)->bool
            where never locks
        {
            return .nameLength == value.count and .name() == value
        }

        // Returns the type of the field.
        #[Swag.Inline, Swag.ConstExpr]
        public mtd const pointedType()->maybe *const TypeInfo
            where never locks
        {
            if .typeReference
            {
                let address = resolveReference(ref .typeReference)
                #[Swag.Trusted("The compiler wrote a reference that leads to a type descriptor")]
                {
                    return cast(*const TypeInfo, cast(*const void, address))
                }
            }

            return .details?.pointedType
        }

        // Returns the field's borrowed attributes in declaration order.
        #[Swag.Inline, Swag.ConstExpr]
        public mtd const attributes()->maybe [..] const Attribute
            where never locks => .details?.attributes

        // Copies the field into a standalone value. The name and attributes still borrow the type descriptor.
        #[Swag.Inline, Swag.ConstExpr]
        public mtd const toValue()->TypeValue
            where never locks
        {
            return {name: .name(), pointedType: .pointedType(), attributes: .attributes(), offset: .offset, crc: .crc, flags: .flags}
        }
    }

    // Describes a type at runtime; the base of every concrete type descriptor.
    //
    // The concrete descriptor can be borrowed with 'try cast', or extracted with 'assume cast'
    // when its type is known. Changing 'kind' does not change its dynamic identity.
    #[Swag.DynCast]
    struct TypeInfo
    {
        public
        {
            fullname:    maybe string        // The full scoped name of the type
            name:        maybe string        // The unscoped name
            sizeof:      u32                 // Size in bytes
            crc:         u32                 // Stable type hash; collisions are possible
            flags = TypeInfoFlags.Zero       // Some additional flags
            kind  = TypeInfoKind.Invalid     // The kind of the type
            padding:     [3] u8     // Reserved for descriptor layout.
            unqualified: maybe *const TypeInfo     // Compiler descriptor without outer const/nullability; null for user descriptions
        }
    }

    impl TypeInfo
    {
        // The hidden identity seals the address of a compiler-emitted descriptor.
        #[Swag.Inline, Swag.ConstExpr]
        internal mtd const isCompilerDescriptor()->bool
            where never locks
        {
            #[Swag.Trusted("Every TypeInfo value has a compiler-managed identity slot")]
            {
                const IdentityOffset = #sizeof(TypeInfo) - #sizeof(*void)
                let address  = cast([*] const u8, cast(*const void, me)) + IdentityOffset
                let identity = deref cast(*const (*const DynamicStructInfo), address)
                return cast(maybe *const void, identity.runtimeType) == cast(*const void, me)
            }
        }
    }

    struct TypeInfoNative
    {
        public
        {
            using base: TypeInfo     // Common type name, size, flags and kind.
            nativeKind: TypeInfoNativeKind = TypeInfoNativeKind.Void     // Concrete native type.
        }
    }

    struct TypeInfoPointer
    {
        public
        {
            using base:  TypeInfo     // Common type name, size, flags and kind.
            pointedType: *const TypeInfo     // The pointed type
        }
    }

    struct TypeInfoAlias
    {
        public
        {
            using base: TypeInfo     // Common type name, size, flags and kind.
            rawType:    *const TypeInfo     // The underlying type
        }
    }

    struct TypeInfoCodeBlock
    {
        public
        {
            using base: TypeInfo     // Common type name, size, flags and kind.
            rawType:    *const TypeInfo     // The underlying type
        }
    }

    // Describes one compiler-managed dynamic identity slot in a complete object.
    struct DynamicStructInfo
    {
        public
        {
            type:        *const TypeInfo           // Type of the complete object
            offset:      u64     // Byte offset of the slot from the complete object
            runtimeType: maybe *const TypeInfo     // Sealed self reference for a compiler-emitted type descriptor; otherwise null
        }
    }

    struct TypeInfoStruct
    {
        public
        {
            using base:   TypeInfo     // Common type name, size, flags and kind.
            opInit:       maybe func(maybe *void)                // Initialization hook; null when zero-initialization suffices or explicit initialization is required
            opDrop:       maybe func(maybe *void)                // Pointer to the function to drop an instance of that struct
            opPostCopy:   maybe func(maybe *void)                // Pointer to the function to call after a copy
            opPostMove:   maybe func(maybe *void)                // Pointer to the function to call after a move
            structName:   maybe string     // User name of the struct
            fromGeneric:  maybe *const TypeInfo                  // If it comes from a generic instantiation, this is the original generic struct
            generics:     maybe [..] const TypeValue             // Generic parameters
            fields:       maybe [..] const TypeField             // All the fields
            usingFields:  maybe [..] const TypeField             // All the fields marked with 'using'
            methods:      maybe [..] const TypeValue             // All the methods, if exported
            interfaces:   maybe [..] const TypeValue             // All the interfaces
            attributes:   maybe [..] const Attribute             // All the attributes
            dynamicSlots: maybe [..] const DynamicStructInfo     // Dynamic identity slots; empty for ordinary structs
        }
    }

    // Associates one tag value with the payload it selects.
    struct TypeUnionCase
    {
        public
        {
            bits:       u64     // Tag storage bits, zero-extended to 64 bits.
            fieldIndex: u32     // Zero-based index in the enclosing [[TypeInfoStruct.fields]] slice.
        }
    }

    // Describes a tagged union's discriminator and reflected payload cases.
    struct TypeUnionInfo
    {
        public
        {
            tag:   *const TypeInfoEnum       // The enum stored at byte offset zero of a value of the union.
            cases: [..] const TypeUnionCase  // One entry per distinct tag value with a reflected payload.
        }
    }

    impl TypeInfoStruct
    {
        // Borrows the tagged-union metadata. Returns null when this descriptor has no tagged-union metadata.
        #[Swag.Inline, Swag.ConstExpr]
        public mtd const unionInfo()->maybe *const TypeUnionInfo
            where never locks
            where result from me
        {
            if not (.flags & .TaggedUnion) or not .isCompilerDescriptor()
            {
                return null
            }

            #[Swag.Trusted("The compiler appends the metadata when it sets the TaggedUnion flag")]
            {
                let bytes = cast([*] const u8, cast(*const void, me))
                return cast(*const TypeUnionInfo, bytes + #sizeof(TypeInfoStruct))
            }
        }
    }

    struct TypeInfoFunc
    {
        public
        {
            using base: TypeInfo     // Common type name, size, flags and kind.
            generics:   maybe [..] const TypeValue         // Generic parameters
            parameters: maybe [..] const TypeParameter     // Parameters
            returnType: maybe *const TypeInfo              // The return type, or 'null'
            attributes: maybe [..] const Attribute         // All the attributes
        }
    }

    struct TypeInfoEnum
    {
        public
        {
            using base: TypeInfo     // Common type name, size, flags and kind.
            values:     maybe [..] const TypeEnumValue     // All the values
            rawType:    maybe *const TypeInfo              // The underlying enum type
            attributes: maybe [..] const Attribute         // All the attributes
        }
    }

    struct TypeInfoArray
    {
        public
        {
            using base: TypeInfo     // Common type name, size, flags and kind.
            pointedType: *const TypeInfo     // The underlying type
            finalType:   *const TypeInfo     // If this is an array with multiple dimensions, this will be the final type
            count:       u64                 // Number of elements in the array
            totalCount:  u64                 // The total number of elements in case this has multiple dimensions
        }
    }

    struct TypeInfoSlice
    {
        public
        {
            using base: TypeInfo     // Common type name, size, flags and kind.
            pointedType: *const TypeInfo     // The underlying type
        }
    }

    struct TypeInfoSimd
    {
        public
        {
            using base: TypeInfo     // Common type name, size, flags and kind.
            laneType:   *const TypeInfo     // The native type of one lane
            count:      u64     // Number of lanes in the vector
        }
    }

    struct TypeInfoVariadic
    {
        public
        {
            using base: TypeInfo     // Common type name, size, flags and kind.
            rawType:    *const TypeInfo     // The underlying type
        }
    }

    struct TypeInfoGeneric
    {
        public
        {
            using base: TypeInfo     // Common type name, size, flags and kind.
            rawType:    *const TypeInfo     // Generic type before specialization.
        }
    }

    struct TypeInfoNamespace
    {
        public using base: TypeInfo     // Common type name, size, flags and kind.
    }
}
