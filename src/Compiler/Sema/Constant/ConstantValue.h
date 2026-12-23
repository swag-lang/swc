#pragma once
#include "Compiler/Lexer/SourceCodeRange.h"
#include "Compiler/Sema/Type/TypeInfo.h"
#include "Support/Core/DataSegment.h"
#include "Support/Core/RefTypes.h"
#include "Support/Core/Utf8.h"
#include "Support/Math/ApFloat.h"
#include "Support/Math/ApsInt.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

class TaskContext;
class TypeInfo;

enum class ConstantKind : uint8_t
{
    Invalid,

    Bool,
    Char,
    Rune,
    String,
    Int,
    Float,

    ValuePointer,
    BlockPointer,
    Slice,

    Null,

    TypeValue,
    EnumValue,

    Struct,
    AggregateStruct,
    Array,
    AggregateArray,
};

class ConstantValue
{
    friend struct ConstantValueHash;
    friend class ConstantManager;

public:
    enum class PayloadOwnership : uint8_t
    {
        Owned,
        Borrowed,
    };

    ConstantValue();
    ConstantValue(const ConstantValue& other);
    ConstantValue(ConstantValue&& other) noexcept;
    ~ConstantValue();

    ConstantValue& operator=(const ConstantValue& other);
    ConstantValue& operator=(ConstantValue&& other) noexcept;

    bool operator==(const ConstantValue& rhs) const noexcept;

    bool eq(const ConstantValue& rhs) const noexcept;
    bool lt(const ConstantValue& rhs) const noexcept;
    bool le(const ConstantValue& rhs) const noexcept;
    bool gt(const ConstantValue& rhs) const noexcept;

    ConstantKind kind() const { return kind_; }
    TypeRef      typeRef() const { return typeRef_; }
    void         setTypeRef(TypeRef ref) { typeRef_ = ref; }

    DataSegmentRef dataSegmentRef() const noexcept;
    void           setDataSegmentRef(DataSegmentRef ref) noexcept;
    bool           resolveDataSegmentRef(DataSegmentRef& outRef, const void* ptr) const noexcept;

    bool isValid() const { return kind_ != ConstantKind::Invalid; }
    bool isBool() const { return kind_ == ConstantKind::Bool; }
    bool isChar() const { return kind_ == ConstantKind::Char; }
    bool isRune() const { return kind_ == ConstantKind::Rune; }
    bool isString() const { return kind_ == ConstantKind::String; }
    bool isInt() const { return kind_ == ConstantKind::Int; }
    bool isFloat() const { return kind_ == ConstantKind::Float; }

    bool isValuePointer() const { return kind_ == ConstantKind::ValuePointer; }
    bool isBlockPointer() const { return kind_ == ConstantKind::BlockPointer; }
    bool isAnyPointer() const { return isValuePointer() || isBlockPointer(); }
    bool isSlice() const { return kind_ == ConstantKind::Slice; }
    bool isNull() const { return kind_ == ConstantKind::Null; }

    bool isTypeValue() const { return kind_ == ConstantKind::TypeValue; }
    bool isEnumValue() const { return kind_ == ConstantKind::EnumValue; }

    bool isStruct() const { return kind_ == ConstantKind::Struct; }
    bool isStruct(TypeRef typeRef) const { return kind_ == ConstantKind::Struct && typeRef_ == typeRef; }
    bool isArray() const { return kind_ == ConstantKind::Array; }

    bool isAggregate() const { return kind_ == ConstantKind::AggregateArray || kind_ == ConstantKind::AggregateStruct; }
    bool isAggregateStruct() const { return kind_ == ConstantKind::AggregateStruct; }
    bool isAggregateArray() const { return kind_ == ConstantKind::AggregateArray; }

    bool isStructOrArray() const { return isStruct() || isArray(); }
    bool isSpanPayload() const { return isStructOrArray() || isSlice(); }

    // A pointer returned by JIT evaluation may still address the compiler's heap.
    // Keep this distinct from an explicit numeric pointer constant when interning.
    bool isCompilerRunPointer() const noexcept { return compilerRunPointer_; }
    void markCompilerRunPointer() noexcept { compilerRunPointer_ = true; }

    // Tests absence in both literal nulls and compound runtime representations.
    bool isNullValue(const TaskContext& ctx) const noexcept;

    bool isPayloadBorrowed() const
    {
        SWC_ASSERT(isSpanPayload());
        return payloadBorrowed_;
    }

    bool getBool() const
    {
        SWC_ASSERT(isBool());
        return payloadBool_.val;
    }

    char32_t getChar() const
    {
        SWC_ASSERT(isChar());
        return payloadCharRune_.val;
    }

    char32_t getRune() const
    {
        SWC_ASSERT(isRune());
        return payloadCharRune_.val;
    }

    std::string_view getString() const
    {
        SWC_ASSERT(isString());
        return payloadString_.val;
    }

    const ApsInt& getInt() const
    {
        SWC_ASSERT(isInt());
        return payloadInt_.val;
    }

    const ApFloat& getFloat() const
    {
        SWC_ASSERT(isFloat());
        return payloadFloat_.val;
    }

    uint64_t getValuePointer() const
    {
        SWC_ASSERT(isValuePointer());
        return payloadPointer_.val;
    }

    uint64_t getBlockPointer() const
    {
        SWC_ASSERT(isBlockPointer());
        return payloadPointer_.val;
    }

    std::span<const std::byte> getSlice() const
    {
        SWC_ASSERT(isSlice());
        return payloadSlice_.val;
    }

    uint64_t getSliceCount() const
    {
        SWC_ASSERT(isSlice());
        return payloadSlice_.count;
    }

    TypeRef getTypeValue() const
    {
        SWC_ASSERT(isTypeValue());
        return payloadTypeValue_.val;
    }

    ConstantRef getEnumValue() const
    {
        SWC_ASSERT(isEnumValue());
        return payloadEnumValue_.val;
    }

    std::span<const std::byte> getStruct() const
    {
        SWC_ASSERT(isStruct());
        return payloadStruct_.val;
    }

    std::span<const std::byte> getArray() const
    {
        SWC_ASSERT(isArray());
        return payloadArray_.val;
    }

    std::span<const std::byte> getStructOrArray() const { return isStruct() ? getStruct() : getArray(); }

    const std::vector<ConstantRef>& getAggregate() const
    {
        SWC_ASSERT(isAggregate());
        return payloadAggregate_.val;
    }

    const std::vector<ConstantRef>& getAggregateArray() const
    {
        SWC_ASSERT(isAggregateArray());
        return payloadAggregate_.val;
    }

    const std::vector<ConstantRef>& getAggregateStruct() const
    {
        SWC_ASSERT(isAggregateStruct());
        return payloadAggregate_.val;
    }

    template<typename T>
    const T* getStruct(TypeRef typeRef) const
    {
        SWC_ASSERT(isStruct(typeRef));
        return reinterpret_cast<const T*>(payloadStruct_.val.data());
    }

    const TypeInfo& type(const TaskContext& ctx) const;

    static ConstantValue makeBool(const TaskContext& ctx, bool value);
    static ConstantValue makeNull(const TaskContext& ctx);
    static ConstantValue makeString(const TaskContext& ctx, std::string_view value);
    static ConstantValue makeChar(const TaskContext& ctx, char32_t value);
    static ConstantValue makeRune(const TaskContext& ctx, char32_t value);

    static ConstantValue makeTypeValue(TaskContext& ctx, TypeRef value);

    static ConstantValue makeInt(const TaskContext& ctx, const ApsInt& value, uint32_t bitWidth, TypeInfo::Sign sign);
    static ConstantValue makeIntUnsized(const TaskContext& ctx, const ApsInt& value, TypeInfo::Sign sign);
    static ConstantValue makeFloat(const TaskContext& ctx, const ApFloat& value, uint32_t bitWidth);
    static ConstantValue makeFloatUnsized(const TaskContext& ctx, const ApFloat& value);
    static ConstantValue makeFromIntLike(const TaskContext& ctx, const ApsInt& v, const TypeInfo& ty);

    static ConstantValue makeEnumValue(const TaskContext& ctx, ConstantRef valueCst, TypeRef typeRef);

    static ConstantValue makeStruct(const TaskContext& ctx, TypeRef typeRef, std::span<const std::byte> bytes);
    static ConstantValue makeStructBorrowed(const TaskContext& ctx, TypeRef typeRef, std::span<const std::byte> bytes);
    static ConstantValue makeArray(const TaskContext& ctx, TypeRef typeRef, std::span<const std::byte> bytes);
    static ConstantValue makeArrayBorrowed(const TaskContext& ctx, TypeRef typeRef, std::span<const std::byte> bytes);
    static ConstantValue makeAggregateStruct(TaskContext& ctx, const std::span<const IdentifierRef>& names, const std::span<const ConstantRef>& values, const std::span<const SourceCodeRef>& fieldRefs = {});
    static ConstantValue makeAggregateArray(TaskContext& ctx, const std::span<const ConstantRef>& values, const std::span<const SourceCodeRef>& fieldRefs = {});

    static ConstantValue makeValuePointer(TaskContext& ctx, TypeRef typeRef, uint64_t value, TypeInfoFlags flags = TypeInfoFlagsE::Zero);
    static ConstantValue makeBlockPointer(TaskContext& ctx, TypeRef typeRef, uint64_t value, TypeInfoFlags flags = TypeInfoFlagsE::Zero);

    static ConstantValue makeSlice(TaskContext& ctx, TypeRef typeRef, std::span<const std::byte> bytes, TypeInfoFlags flags = TypeInfoFlagsE::Zero);
    static ConstantValue makeSliceBorrowed(TaskContext& ctx, TypeRef typeRef, std::span<const std::byte> bytes, TypeInfoFlags flags = TypeInfoFlagsE::Zero);
    static ConstantValue makeSliceCounted(TaskContext& ctx, TypeRef typeRef, std::span<const std::byte> bytes, uint64_t count, TypeInfoFlags flags = TypeInfoFlagsE::Zero);
    static ConstantValue makeSliceBorrowedCounted(TaskContext& ctx, TypeRef typeRef, std::span<const std::byte> bytes, uint64_t count, TypeInfoFlags flags = TypeInfoFlagsE::Zero);

    static ConstantValue make(TaskContext& ctx, const void* valuePtr, TypeRef typeRef);
    static ConstantValue make(TaskContext& ctx, const void* valuePtr, TypeRef typeRef, PayloadOwnership ownership);

    template<typename T>
    static ConstantValue makeIntSized(const TaskContext& ctx, T value)
    {
        constexpr bool isUnsigned = std::is_unsigned_v<T>;
        const ApsInt   v(static_cast<uint64_t>(value), sizeof(T) * 8, isUnsigned);
        return makeInt(ctx, v, sizeof(T) * 8, isUnsigned ? TypeInfo::Sign::Unsigned : TypeInfo::Sign::Signed);
    }

    uint32_t hash() const noexcept;
    ApsInt   getIntLike() const;
    bool     ge(const ConstantValue& rhs) const noexcept;
    Utf8     toString(const TaskContext& ctx) const;

    void setPayloadSlice(std::span<const std::byte> bytes, uint64_t count)
    {
        payloadSlice_.val   = bytes;
        payloadSlice_.count = count;
    }

    void setPayloadStruct(std::span<const std::byte> bytes) { payloadStruct_.val = normalizePayloadBytes(bytes); }
    void setPayloadArray(std::span<const std::byte> bytes) { payloadArray_.val = normalizePayloadBytes(bytes); }

private:
    // Build the payload for the selected kind. Only the aggregate arm needs distinct
    // copy/move construction; MOVE_AGGREGATE selects it while sharing the other arms.
    template<bool MOVE_AGGREGATE, typename OTHER>
    void constructPayloadFrom(OTHER& other);

    static std::span<const std::byte> normalizePayloadBytes(std::span<const std::byte> bytes) noexcept;

    static uint64_t       packDataSegmentRef(DataSegmentRef ref) noexcept;
    static DataSegmentRef unpackDataSegmentRef(uint64_t packedRef) noexcept;

    // Borrowed Struct/Array/Slice spans require backing storage that outlives this
    // constant, typically a DataSegment allocation. Keep the flag beside the kind
    // instead of adding another aligned word before the payload union.
    ConstantKind kind_               = ConstantKind::Invalid;
    bool         payloadBorrowed_    = false;
    bool         compilerRunPointer_ = false;
    TypeRef      typeRef_            = TypeRef::invalid();

    std::atomic<uint64_t> dataSegmentRef_{packDataSegmentRef({})};

    union
    {
        struct
        {
            std::string_view val;
        } payloadString_;

        struct
        {
            std::span<const std::byte> val;
        } payloadStruct_;

        struct
        {
            std::span<const std::byte> val;
        } payloadArray_;

        struct
        {
            char32_t val;
        } payloadCharRune_;

        struct
        {
            bool val;
        } payloadBool_;

        struct
        {
            ApsInt val;
        } payloadInt_;

        struct
        {
            ApFloat val;
        } payloadFloat_;

        struct
        {
            uint64_t val;
        } payloadPointer_;

        struct
        {
            std::span<const std::byte> val;
            uint64_t                   count;
        } payloadSlice_;

        struct
        {
            TypeRef val;
        } payloadTypeValue_;

        struct
        {
            ConstantRef val;
        } payloadEnumValue_;

        struct
        {
            std::vector<ConstantRef> val;
        } payloadAggregate_;
    };
};

struct ConstantValueHash
{
    size_t operator()(const ConstantValue& v) const noexcept { return v.hash(); }
};

SWC_END_NAMESPACE();
