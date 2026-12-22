#include "pch.h"
#include "Compiler/Sema/Type/TypeGen.h"
#include "Compiler/Sema/Type/TypeGen.Internal.h"

#include "Backend/Runtime.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Constant/ConstantLower.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Generic/SemaGeneric.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Symbol/Symbol.Alias.h"
#include "Compiler/Sema/Symbol/Symbol.Enum.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Impl.h"
#include "Compiler/Sema/Symbol/Symbol.Interface.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Type/TypeGenGenericArg.h"
#include "Compiler/Sema/Type/TypeInfo.h"
#include "Compiler/SourceFile.h"
#include "Main/CompilerInstance.h"
#include "Main/TaskContext.h"
#include "Support/Core/DataSegment.h"
#include "Support/Core/PointerSet.h"
#include "Support/Math/Hash.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

// Only reflection follows this subset. Layout, initialization and lifetime hooks
// still use every field, and dynamic casts need every using edge regardless of access.
std::span<SymbolVariable* const> TypeGenInternal::reflectedFields(SmallVector<SymbolVariable*>& filtered, const TaskContext& ctx, const SymbolStruct& owner)
{
    for (const AttributeInstance& attribute : owner.attributes().attributes)
    {
        if (!attribute.symbol || !attribute.symbol->inSwagNamespace(ctx) || attribute.symbol->name(ctx) != "ReflectPublic")
            continue;

        for (SymbolVariable* field : owner.fields())
        {
            if (field->memberAccess() == MemberAccess::Public || field->isUsingField())
                filtered.push_back(field);
        }
        return filtered.span();
    }
    return owner.fields();
}

namespace
{
    template<typename T>
    constexpr T enumOr(T a, T b)
    {
        using U = std::underlying_type_t<T>;
        return static_cast<T>(static_cast<U>(a) | static_cast<U>(b));
    }

    void addFlag(Runtime::TypeInfo& rt, Runtime::TypeInfoFlags f)
    {
        rt.flags = enumOr(rt.flags, f);
    }

    bool isGenericRuntimeType(const TypeInfo& type)
    {
        if (type.isStruct())
        {
            const auto& symStruct = type.payloadSymStruct();
            return symStruct.isGenericRoot() || symStruct.isGenericInstance();
        }

        if (type.isFunction())
        {
            const auto& symFunc = type.payloadSymFunction();
            return symFunc.isGenericRoot() || symFunc.isGenericInstance();
        }

        return false;
    }

    void addTypeRelocation(DataSegment& storage, uint32_t baseOffset, uint32_t fieldOffset, uint32_t targetOffset)
    {
        // Runtime payloads are read both before and after the linker applies
        // relocations. Store the relocation record and a provisional in-segment
        // pointer so in-process JIT/reflection paths see the same graph shape.
        storage.addRelocation(baseOffset + fieldOffset, targetOffset);

        const auto** ptrField = storage.ptr<const Runtime::TypeInfo*>(baseOffset + fieldOffset);
        *ptrField             = storage.ptr<Runtime::TypeInfo>(targetOffset);
    }

    std::pair<uint32_t, Runtime::TypeFieldDetails*> typeFieldDetails(DataSegment& storage, uint32_t fieldOffset)
    {
        auto* field = storage.ptr<Runtime::TypeField>(fieldOffset);
        if (field->details)
            return {storage.findRef(field->details), const_cast<Runtime::TypeFieldDetails*>(field->details)};

        const auto [detailsOffset, details] = storage.reserve<Runtime::TypeFieldDetails>(DataSegmentAllocationKind::TypeMetadata);
        field->details                      = details;
        storage.addRelocation(fieldOffset + offsetof(Runtime::TypeField, details), detailsOffset);
        return {detailsOffset, details};
    }

    void setTypeFieldName(DataSegment& storage, uint32_t fieldOffset, std::string_view name)
    {
        const auto [stored, targetOffset] = storage.addString(name);
        auto* field                       = storage.ptr<Runtime::TypeField>(fieldOffset);
        field->nameLength                 = static_cast<uint32_t>(stored.size());
        field->crc                        = Math::crc32(name);
        if (storage.tryAddRelativeRelocation(fieldOffset + offsetof(Runtime::TypeField, nameReference), targetOffset))
            return;

        const auto [detailsOffset, details] = typeFieldDetails(storage, fieldOffset);
        details->name                       = stored.data();
        storage.addRelocation(detailsOffset + offsetof(Runtime::TypeFieldDetails, name), targetOffset);
    }

    void materializeGenericArgRuntimeValue(Sema& sema, DataSegment& storage, uint32_t elemOffset, const GenericInstanceKey& arg, TypeRef valueTypeRef, Runtime::TypeValue& tv)
    {
        if (!arg.cstRef.isValid() || !valueTypeRef.isValid())
            return;

        // Value generic arguments need a stable address in runtime metadata. Lower
        // the constant to bytes, materialize it in the data segment, then store a
        // relocation from Runtime::TypeValue::value to that static payload.
        TaskContext&    ctx       = sema.ctx();
        const TypeInfo& valueType = ctx.typeMgr().get(valueTypeRef);
        const uint64_t  valueSize = valueType.sizeOf(ctx);
        if (!valueSize)
            return;

        std::vector valueBytes(valueSize, std::byte{0});
        ConstantLower::lowerToBytes(sema, valueBytes, arg.cstRef, valueType);

        uint32_t     valueOffset    = INVALID_REF;
        const Result materializeRes = ConstantLower::materializeStaticPayload(sema, valueOffset, storage, valueType, valueBytes);
        SWC_ASSERT(materializeRes == Result::Continue);
        SWC_ASSERT(valueOffset != INVALID_REF);

        storage.addRelocation(elemOffset + offsetof(Runtime::TypeValue, value), valueOffset);
        tv.value = storage.ptr<std::byte>(valueOffset);
    }

    template<typename T>
    void exportGenericRuntimeTypeValues(Sema&                                          sema,
                                        DataSegment&                                   storage,
                                        uint32_t                                       ownerOffset,
                                        uint32_t                                       genericsPtrFieldOffset,
                                        T&                                             rtType,
                                        std::span<const SemaGeneric::GenericParamDesc> genericParams,
                                        std::span<const GenericInstanceKey>            genericArgs,
                                        uint32_t&                                      entryGenericsOffset,
                                        uint32_t&                                      entryGenericsCount,
                                        SmallVector<TypeRef>&                          entryGenericTypes)
    {
        if (genericArgs.empty())
            return;

        TaskContext& ctx = sema.ctx();

        entryGenericsCount = static_cast<uint32_t>(genericArgs.size());

        const auto [genericsOffset, genericsPtr] = storage.reserveSpan<Runtime::TypeValue>(entryGenericsCount, DataSegmentAllocationKind::TypeMetadata);

        entryGenericsOffset   = genericsOffset;
        rtType.generics.ptr   = genericsPtr;
        rtType.generics.count = entryGenericsCount;
        storage.addRelocation(ownerOffset + genericsPtrFieldOffset, genericsOffset);

        entryGenericTypes.reserve(entryGenericsCount);
        for (uint32_t i = 0; i < entryGenericsCount; ++i)
        {
            // Runtime generics carry two independent facts: the reflected type of
            // the argument and, for value generics, the materialized constant bytes.
            const GenericInstanceKey& arg        = genericArgs[i];
            Runtime::TypeValue&       tv         = genericsPtr[i];
            const uint32_t            elemOffset = genericsOffset + static_cast<uint32_t>(i * sizeof(Runtime::TypeValue));

            if (i < genericParams.size() && genericParams[i].idRef.isValid())
            {
                const auto& id = ctx.idMgr().get(genericParams[i].idRef);
                tv.name.length = storage.addString(elemOffset, offsetof(Runtime::TypeValue, name.ptr), id.name);
                tv.crc         = Math::crc32(id.name);
            }

            const TypeRef valueTypeRef = TypeGenGenericArg::genericArgValueTypeRef(ctx, arg);
            materializeGenericArgRuntimeValue(sema, storage, elemOffset, arg, valueTypeRef, tv);
            entryGenericTypes.push_back(valueTypeRef);
        }
    }

    // Whether a struct offers a copy of its own storage. Two rules deny one: the explicit
    // '#[Swag.NoCopy]', and ownership - a struct that declares 'opDrop' owns what it releases,
    // so a bitwise duplicate would release the same resource twice. Declaring 'opPostCopy'
    // states what a duplicate owns and opts the copy back in.
    bool structDeclaresCopy(const SymbolStruct& symStruct)
    {
        if (symStruct.attributes().hasRtFlag(RtAttributeFlagsE::NoCopy))
            return false;

        return symStruct.opDrop() == nullptr || symStruct.opPostCopy() != nullptr;
    }

    void mergeFieldLifecycle(TypeGen::LifecycleFlags& ioFlags, const TypeGen::LifecycleFlags& fieldFlags)
    {
        ioFlags.hasPostCopy = ioFlags.hasPostCopy || fieldFlags.hasPostCopy;
        ioFlags.hasPostMove = ioFlags.hasPostMove || fieldFlags.hasPostMove;
        ioFlags.hasDrop     = ioFlags.hasDrop || fieldFlags.hasDrop;
        ioFlags.canCopy     = ioFlags.canCopy && fieldFlags.canCopy;
    }

    TypeGen::LifecycleFlags lifecycleFlagsOfTypeRec(TaskContext& ctx, const TypeInfo& type, WalkPath<TypeRef>& visiting);

    TypeGen::LifecycleFlags lifecycleFlagsOfTypeRefRec(TaskContext& ctx, TypeRef typeRef, WalkPath<TypeRef>& visiting)
    {
        if (typeRef.isInvalid())
            return {};

        // Terminal types cannot lead back to a type already being visited.
        const TypeInfo& type = ctx.typeMgr().get(typeRef);
        switch (type.kind())
        {
            case TypeInfoKind::Void:
            case TypeInfoKind::Null:
                return {.canCopy = false};
            case TypeInfoKind::Alias:
            case TypeInfoKind::Array:
            case TypeInfoKind::AggregateStruct:
            case TypeInfoKind::AggregateArray:
            case TypeInfoKind::Struct:
                break;
            default:
                return {};
        }

        if (!visiting.insert(typeRef))
            return {};

        const TypeGen::LifecycleFlags flags = lifecycleFlagsOfTypeRec(ctx, type, visiting);
        visiting.erase(typeRef);

        return flags;
    }

    TypeGen::LifecycleFlags lifecycleFlagsOfFields(TaskContext& ctx, std::span<const TypeRef> fieldTypes, WalkPath<TypeRef>& visiting)
    {
        TypeGen::LifecycleFlags flags;
        for (const TypeRef fieldTypeRef : fieldTypes)
            mergeFieldLifecycle(flags, lifecycleFlagsOfTypeRefRec(ctx, fieldTypeRef, visiting));

        return flags;
    }

    TypeRef copyDenialTypeRefRec(TaskContext& ctx, TypeRef typeRef, TypeGen::CopyDenial denial, RefSet<TypeRef>& visited)
    {
        if (typeRef.isInvalid())
            return TypeRef::invalid();

        const TypeInfo& type = ctx.typeMgr().get(typeRef);
        switch (type.kind())
        {
            case TypeInfoKind::Alias:
            case TypeInfoKind::Array:
            case TypeInfoKind::AggregateStruct:
            case TypeInfoKind::AggregateArray:
            case TypeInfoKind::Struct:
                break;
            default:
                return TypeRef::invalid();
        }

        if (!visited.insert(typeRef))
            return TypeRef::invalid();

        if (type.isAlias())
            return copyDenialTypeRefRec(ctx, type.payloadSymAlias().underlyingTypeRef(), denial, visited);

        if (type.isArray())
            return copyDenialTypeRefRec(ctx, type.payloadArrayElemTypeRef(), denial, visited);

        if (type.isAggregate())
        {
            for (const TypeRef fieldTypeRef : type.payloadAggregate().types)
            {
                const TypeRef deniedTypeRef = copyDenialTypeRefRec(ctx, fieldTypeRef, denial, visited);
                if (deniedTypeRef.isValid())
                    return deniedTypeRef;
            }

            return TypeRef::invalid();
        }

        if (!type.isStruct())
            return TypeRef::invalid();

        const SymbolStruct& symStruct = type.payloadSymStruct();
        const bool          noCopy    = symStruct.attributes().hasRtFlag(RtAttributeFlagsE::NoCopy);
        if (denial == TypeGen::CopyDenial::NoCopy ? noCopy : (!noCopy && !structDeclaresCopy(symStruct)))
            return typeRef;

        if (!symStruct.isSemaCompleted())
            return TypeRef::invalid();

        for (const SymbolVariable* field : symStruct.fields())
        {
            if (!field)
                continue;

            const TypeRef deniedTypeRef = copyDenialTypeRefRec(ctx, field->typeRef(), denial, visited);
            if (deniedTypeRef.isValid())
                return deniedTypeRef;
        }

        return TypeRef::invalid();
    }

    // The signature of a conditional method is analyzed only once its branch is selected, and the
    // method is ignored once the branch is discarded. Before either, it is still undecided.
    const SymbolFunction* undecidedPostCopyRec(TaskContext& ctx, TypeRef typeRef, RefSet<TypeRef>& visited)
    {
        if (typeRef.isInvalid())
            return nullptr;

        const TypeInfo& type = ctx.typeMgr().get(typeRef);
        switch (type.kind())
        {
            case TypeInfoKind::Alias:
            case TypeInfoKind::Array:
            case TypeInfoKind::AggregateStruct:
            case TypeInfoKind::AggregateArray:
            case TypeInfoKind::Struct:
                break;
            default:
                return nullptr;
        }

        if (!visited.insert(typeRef))
            return nullptr;

        if (type.isAlias())
            return undecidedPostCopyRec(ctx, type.payloadSymAlias().underlyingTypeRef(), visited);

        if (type.isArray())
            return undecidedPostCopyRec(ctx, type.payloadArrayElemTypeRef(), visited);

        if (type.isAggregate())
        {
            for (const TypeRef fieldTypeRef : type.payloadAggregate().types)
            {
                if (const SymbolFunction* undecided = undecidedPostCopyRec(ctx, fieldTypeRef, visited))
                    return undecided;
            }

            return nullptr;
        }

        const SymbolStruct&   symStruct = type.payloadSymStruct();
        const SymbolFunction* postCopy  = symStruct.opPostCopy();
        if (postCopy && !postCopy->isTyped())
            return postCopy;

        if (!symStruct.isSemaCompleted())
            return nullptr;

        for (const SymbolVariable* field : symStruct.fields())
        {
            if (!field)
                continue;
            if (const SymbolFunction* undecided = undecidedPostCopyRec(ctx, field->typeRef(), visited))
                return undecided;
        }

        return nullptr;
    }

    TypeGen::LifecycleFlags lifecycleFlagsOfTypeRec(TaskContext& ctx, const TypeInfo& type, WalkPath<TypeRef>& visiting)
    {
        if (type.isVoid() || type.isNull())
            return {.canCopy = false};

        if (type.isAlias())
            return lifecycleFlagsOfTypeRefRec(ctx, type.payloadSymAlias().underlyingTypeRef(), visiting);

        if (type.isArray())
            return lifecycleFlagsOfTypeRefRec(ctx, type.payloadArrayElemTypeRef(), visiting);

        if (type.isAggregate())
            return lifecycleFlagsOfFields(ctx, type.payloadAggregate().types, visiting);

        if (!type.isStruct())
            return {};

        const SymbolStruct&     symStruct = type.payloadSymStruct();
        TypeGen::LifecycleFlags flags;

        // A struct still being analyzed can grow its field vector concurrently:
        // iterating it would race. Answer from the direct facts only - conservative,
        // and callers on the sema side only reach here for types complete enough to
        // be used by value.
        if (!symStruct.isSemaCompleted())
        {
            flags.hasDrop     = symStruct.opDrop() != nullptr;
            flags.hasPostCopy = symStruct.opPostCopy() != nullptr;
            flags.hasPostMove = symStruct.opPostMove() != nullptr;
            flags.canCopy     = structDeclaresCopy(symStruct);

            return flags;
        }

        for (const SymbolVariable* field : symStruct.fields())
        {
            if (field)
                mergeFieldLifecycle(flags, lifecycleFlagsOfTypeRefRec(ctx, field->typeRef(), visiting));
        }

        const bool hasDirectDrop     = symStruct.opDrop() != nullptr;
        const bool hasDirectPostCopy = symStruct.opPostCopy() != nullptr;
        const bool hasDirectPostMove = symStruct.opPostMove() != nullptr;

        flags.hasDrop     = flags.hasDrop || hasDirectDrop;
        flags.hasPostCopy = flags.hasPostCopy || hasDirectPostCopy;
        flags.hasPostMove = flags.hasPostMove || hasDirectPostMove;
        flags.canCopy     = structDeclaresCopy(symStruct) && flags.canCopy;

        return flags;
    }

    // Every module that reflects a type emits its own descriptor of it, from its own view: an
    // importer sees neither the private fields nor every implementation. The key says which type
    // a descriptor describes, with what the runtime itself compares, and the rank says how
    // complete the view is, so a link can keep one descriptor per type and choose the best.
    DataSegmentAllocationIdentity descriptorIdentity(const TaskContext& ctx, const DataSegment& storage, const TypeGen::TypeGenCache::Entry& entry, const TypeInfo& type)
    {
        const auto&           payload = *storage.ptr<Runtime::TypeInfo>(entry.offset);
        DataSegmentAllocation allocation;
        SWC_INTERNAL_CHECK(storage.findAllocation(allocation, entry.offset));

        const std::array<uint32_t, 5> shape = {static_cast<uint32_t>(payload.kind), static_cast<uint32_t>(payload.flags), payload.sizeofType, payload.crc, allocation.size};
        const std::string_view        name{payload.fullname.ptr, payload.fullname.length};
        const uint32_t                low  = Math::hashCombine(Math::hash(std::as_bytes(std::span{shape})), Math::hash(name));
        const uint32_t                high = Math::hashCombine(Math::hash(name, 0x9e3779b97f4a7c15ull), Math::hash(std::as_bytes(std::span{shape}), 0xc2b2ae3d27d4eb4full));

        DataSegmentAllocationIdentity identity;
        identity.key = uint64_t{high} << 32 | low;
        if (!identity.key)
            identity.key = 1;

        const Symbol* symbol = nullptr;
        if (type.isStruct())
            symbol = &type.payloadSymStruct();
        else if (type.isEnum())
            symbol = &type.payloadSymEnum();
        else if (type.isInterface())
            symbol = &type.payloadSymInterface();
        else if (type.isAlias())
            symbol = &type.payloadSymAlias();

        // The module that declares a type sees all of it. Among importers, the one that lists the
        // most implementations, then fields, then methods, comes first.
        constexpr uint32_t maxCount = (1u << 10) - 1;
        const auto         count    = [](const uint32_t value) {
            return value < maxCount ? value : maxCount;
        };
        identity.rank = count(entry.structInterfacesCount) << 20 | count(entry.structFieldsCount) << 10 | count(entry.structMethodsCount);
        if (symbol && symbol->decl())
        {
            const SourceFile* file = ctx.compiler().srcView(symbol->srcViewRef()).file();
            if (file && !file->isImportedApi())
                identity.rank |= 1u << 31;
        }

        return identity;
    }

    template<typename T>
    std::pair<uint32_t, Runtime::TypeInfo*> reservePayload(DataSegment& storage, Runtime::TypeInfoKind kind)
    {
        const auto res = storage.reserve<T>(DataSegmentAllocationKind::TypeMetadata);
        const auto off = res.first;
        T*         ptr = res.second;

        ptr->base.kind = kind;

        return {off, &ptr->base};
    }

    void initCommon(Sema& sema, DataSegment& storage, Runtime::TypeInfo& rtType, uint32_t offset, const TypeRef typeRef, const TypeInfo& type)
    {
        TaskContext& ctx = sema.ctx();

        rtType.sizeofType = static_cast<uint32_t>(type.sizeOf(ctx));

        // Runtime metadata must stay stable across identical builds, so do not reuse the
        // allocator-dependent interning hash here.
        rtType.crc = type.runtimeHash(ctx);

        if (type.isConst())
            addFlag(rtType, Runtime::TypeInfoFlags::Const);
        if (type.isNullable())
            addFlag(rtType, Runtime::TypeInfoFlags::Nullable);
        if (type.hasFlag(TypeInfoFlagsE::ReadOnlyStorage))
            addFlag(rtType, Runtime::TypeInfoFlags::ReadOnlyStorage);
        if (type.isAlias() && type.payloadSymAlias().isStrict())
            addFlag(rtType, Runtime::TypeInfoFlags::Strict);
        if (type.isPositionalTuple())
            addFlag(rtType, Runtime::TypeInfoFlags::Tuple);
        else if (type.isAggregateStruct() || (type.isStruct() && type.payloadSymStruct().hasExtraFlag(SymbolStructFlagsE::Anonymous)))
            addFlag(rtType, Runtime::TypeInfoFlags::Record);
        if (SymbolStruct::typeRequiresExplicitInitialization(sema, typeRef))
            addFlag(rtType, Runtime::TypeInfoFlags::RequiresExplicitInit);
        if (SymbolStruct::typeHasDynamicStorage(ctx, type))
            addFlag(rtType, Runtime::TypeInfoFlags::HasDynamicStorage);
        if (type.isTypeInfo())
            addFlag(rtType, Runtime::TypeInfoFlags::PointerTypeInfo);
        if (isGenericRuntimeType(type))
            addFlag(rtType, Runtime::TypeInfoFlags::Generic);

        const TypeGen::LifecycleFlags lifecycle = TypeGen::lifecycleFlagsOfType(ctx, type);
        if (lifecycle.hasPostCopy)
            addFlag(rtType, Runtime::TypeInfoFlags::HasPostCopy);
        if (lifecycle.hasPostMove)
            addFlag(rtType, Runtime::TypeInfoFlags::HasPostMove);
        if (lifecycle.hasDrop)
            addFlag(rtType, Runtime::TypeInfoFlags::HasDrop);
        if (lifecycle.canCopy)
            addFlag(rtType, Runtime::TypeInfoFlags::CanCopy);

        if (type.isFunction())
        {
            const SymbolFunction& symFunc = type.payloadSymFunction();
            if (symFunc.isAttribute())
            {
                const Utf8 fullName = symFunc.getFullScopedName(ctx);

                rtType.fullname.length = storage.addString(offset, offsetof(Runtime::TypeInfo, fullname.ptr), fullName);
                rtType.name.length     = storage.addString(offset, offsetof(Runtime::TypeInfo, name.ptr), symFunc.name(ctx));
                return;
            }
        }

        const Utf8 fullName = type.toFullName(ctx);
        const Utf8 name     = type.toName(ctx);

        rtType.fullname.length = storage.addString(offset, offsetof(Runtime::TypeInfo, fullname.ptr), fullName);
        rtType.name.length     = storage.addString(offset, offsetof(Runtime::TypeInfo, name.ptr), name);
    }

    void initNative(Runtime::TypeInfoNative& rtType, const TypeInfo& type)
    {
        rtType.nativeKind = Runtime::TypeInfoNativeKind::Void;

        if (type.isBool())
        {
            rtType.nativeKind = Runtime::TypeInfoNativeKind::Bool;
            return;
        }

        if (type.isInt())
        {
            addFlag(rtType.base, Runtime::TypeInfoFlags::Integer);

            if (type.isIntUnsigned())
                addFlag(rtType.base, Runtime::TypeInfoFlags::Unsigned);

            switch (type.payloadIntBits())
            {
                case 8: rtType.nativeKind = type.isIntUnsigned() ? Runtime::TypeInfoNativeKind::U8 : Runtime::TypeInfoNativeKind::S8; return;
                case 16: rtType.nativeKind = type.isIntUnsigned() ? Runtime::TypeInfoNativeKind::U16 : Runtime::TypeInfoNativeKind::S16; return;
                case 32: rtType.nativeKind = type.isIntUnsigned() ? Runtime::TypeInfoNativeKind::U32 : Runtime::TypeInfoNativeKind::S32; return;
                case 64: rtType.nativeKind = type.isIntUnsigned() ? Runtime::TypeInfoNativeKind::U64 : Runtime::TypeInfoNativeKind::S64; return;
                default: return;
            }
        }

        if (type.isFloat())
        {
            addFlag(rtType.base, Runtime::TypeInfoFlags::Float);

            rtType.nativeKind = (type.payloadFloatBits() == 32) ? Runtime::TypeInfoNativeKind::F32 : Runtime::TypeInfoNativeKind::F64;
            return;
        }

        if (type.isString())
        {
            rtType.nativeKind = Runtime::TypeInfoNativeKind::String;
            return;
        }

        if (type.isCString())
        {
            rtType.nativeKind = Runtime::TypeInfoNativeKind::CString;
            return;
        }

        if (type.isRune())
        {
            rtType.nativeKind = Runtime::TypeInfoNativeKind::Rune;
            return;
        }

        if (type.isAny())
        {
            rtType.nativeKind = Runtime::TypeInfoNativeKind::Any;
            return;
        }

        if (type.isVoid())
        {
            rtType.nativeKind = Runtime::TypeInfoNativeKind::Void;
            return;
        }
    }

    void initArray(Runtime::TypeInfoArray& rtType, const TypeInfo& type)
    {
        const auto& dims = type.payloadArrayDims();
        if (dims.empty())
            return;

        rtType.count      = dims[0];
        rtType.totalCount = type.arrayTotalElementCount();
    }

    SmallVector<const SymbolEnumValue*, 4> collectEnumValues(const SymbolEnum& symEnum)
    {
        // All enum members share one source view, and getAllSymbols already orders them by token.
        SmallVector<const Symbol*, 4> symbols;
        symEnum.getAllSymbols(symbols);

        SmallVector<const SymbolEnumValue*, 4> result;
        result.reserve(symbols.size());
        for (const Symbol* symbol : symbols)
        {
            const auto* enumValue = symbol ? symbol->safeCast<SymbolEnumValue>() : nullptr;
            if (enumValue)
                result.push_back(enumValue);
        }

        return result;
    }

    const TypeGen::TypeGenCache::Entry& requireCacheEntry(const TypeGen::TypeGenCache& cache, TypeRef depKey)
    {
        const auto it = cache.entries.find(depKey);
        SWC_ASSERT(it != cache.entries.end() && "Missing TypeInfo dependency in cache");

        return it->second;
    }

    const TypeGen::TypeGenCache::Entry& payloadDepEntry(const TypeGen::TypeGenCache& cache, const TypeInfo& type)
    {
        return requireCacheEntry(cache, type.payloadTypeRef());
    }

    void wireTypeValueArrayPointedRelocations(const TypeGen::TypeGenCache& cache, DataSegment& storage, const SmallVector<TypeRef>& types, uint32_t baseOffset)
    {
        for (uint32_t i = 0; i < types.size(); ++i)
        {
            const auto&    dep        = requireCacheEntry(cache, types[i]);
            const uint32_t elemOffset = baseOffset + static_cast<uint32_t>(i * sizeof(Runtime::TypeValue));

            addTypeRelocation(storage, elemOffset, offsetof(Runtime::TypeValue, pointedType), dep.offset);
        }
    }

    void wireTypeFieldReferences(const TypeGen::TypeGenCache& cache, DataSegment& storage, const SmallVector<TypeRef>& types, uint32_t baseOffset)
    {
        for (uint32_t i = 0; i < types.size(); ++i)
        {
            const auto& dep         = requireCacheEntry(cache, types[i]);
            const auto  fieldOffset = baseOffset + static_cast<uint32_t>(i * sizeof(Runtime::TypeField));
            if (storage.tryAddRelativeRelocation(fieldOffset + offsetof(Runtime::TypeField, typeReference), dep.offset))
                continue;

            const auto [detailsOffset, details] = typeFieldDetails(storage, fieldOffset);
            addTypeRelocation(storage, detailsOffset, offsetof(Runtime::TypeFieldDetails, pointedType), dep.offset);
        }
    }

    bool canReflectMethodValue(const SymbolFunction& symFunc, bool interfaceTable = false)
    {
        if (symFunc.hasExtraFlag(SymbolFunctionFlagsE::WhereConstraintFailed))
            return false;

        const auto* decl = symFunc.declAs<AstFunctionDecl>();
        if (decl && decl->spanConstraintsRef.isValid())
            return interfaceTable && symFunc.areConstraintsResolved();

        return true;
    }

    void materializeInlineAny(Sema& sema, const TypeGen::TypeGenCache& cache, DataSegment& storage, uint32_t baseOffset, uint32_t fieldOffset, ConstantRef valueCstRef)
    {
        Runtime::Any* dstAny = storage.ptr<Runtime::Any>(baseOffset + fieldOffset);

        // The caller's fresh parameter span already contains an empty Runtime::Any.
        // Non-empty values point at reflected types and static payload storage, so
        // the attribute remains valid after compilation.
        const ConstantValue& cst = sema.ctx().cstMgr().get(valueCstRef);
        if (cst.isNull())
            return;

        const TypeRef valueTypeRef = cst.typeRef();
        SWC_ASSERT(valueTypeRef.isValid());

        const TypeRef boxedValueTypeRef = SemaHelpers::preciseAnyBoxedValueTypeRef(sema, valueTypeRef, valueCstRef, AstNodeRef::invalid());
        SWC_ASSERT(boxedValueTypeRef.isValid());

        const auto& typeEntry = requireCacheEntry(cache, boxedValueTypeRef);
        storage.addRelocation(baseOffset + fieldOffset + offsetof(Runtime::Any, type), typeEntry.offset);
        dstAny->type = storage.ptr<Runtime::TypeInfo>(typeEntry.offset);

        const TypeInfo& boxedValueType = sema.typeMgr().get(boxedValueTypeRef);
        const uint64_t  valueSize      = boxedValueType.sizeOf(sema.ctx());
        if (!valueSize)
            return;

        std::vector valueBytes(valueSize, std::byte{0});
        SWC_INTERNAL_CHECK(ConstantLower::lowerToBytes(sema, valueBytes, valueCstRef, boxedValueType) == Result::Continue);

        uint32_t valueOffset = INVALID_REF;
        SWC_INTERNAL_CHECK(ConstantLower::materializeStaticPayload(sema, valueOffset, storage, boxedValueType, std::span{valueBytes.data(), valueBytes.size()}) == Result::Continue);
        SWC_ASSERT(valueOffset != INVALID_REF);

        storage.addRelocation(baseOffset + fieldOffset + offsetof(Runtime::Any, value), valueOffset);
        dstAny->value = storage.ptr<std::byte>(valueOffset);
    }

    void exportAttributeParams(Sema& sema, const TypeGen::TypeGenCache& cache, DataSegment& storage, uint32_t attributeOffset, Runtime::Attribute& rtAttribute, const AttributeInstance& attribute)
    {
        rtAttribute.params.count = attribute.params.size();
        if (attribute.params.empty())
            return;

        const auto [paramsOffset, paramsPtr] = storage.reserveSpan<Runtime::AttributeParam>(static_cast<uint32_t>(attribute.params.size()), DataSegmentAllocationKind::TypeMetadata);

        rtAttribute.params.ptr = paramsPtr;
        storage.addRelocation(attributeOffset + offsetof(Runtime::Attribute, params.ptr), paramsOffset);

        const TaskContext& ctx = sema.ctx();
        for (uint32_t i = 0; i < attribute.params.size(); ++i)
        {
            const AttributeParamInstance& srcParam    = attribute.params[i];
            Runtime::AttributeParam&      dstParam    = paramsPtr[i];
            const uint32_t                paramOffset = paramsOffset + static_cast<uint32_t>(i * sizeof(Runtime::AttributeParam));

            if (srcParam.nameIdRef.isValid())
            {
                const auto& id = ctx.idMgr().get(srcParam.nameIdRef);

                dstParam.name.length = storage.addString(paramOffset, offsetof(Runtime::AttributeParam, name.ptr), id.name);
            }

            if (srcParam.valueCstRef.isValid())
                materializeInlineAny(sema, cache, storage, paramOffset, offsetof(Runtime::AttributeParam, value), srcParam.valueCstRef);
        }
    }

    void exportAttributes(Sema& sema, const TypeGen::TypeGenCache& cache, DataSegment& storage, uint32_t ownerOffset, uint32_t attributesFieldOffset, const AttributeList& attributes)
    {
        // Each owner is fresh zeroed storage, so an empty slice needs no writes.
        if (attributes.attributes.empty())
            return;

        auto* attrsSlice  = storage.ptr<Runtime::Slice<Runtime::Attribute>>(ownerOffset + attributesFieldOffset);
        attrsSlice->count = attributes.attributes.size();

        const auto [attrsOffset, attrsPtr] = storage.reserveSpan<Runtime::Attribute>(static_cast<uint32_t>(attributes.attributes.size()), DataSegmentAllocationKind::TypeMetadata);

        attrsSlice->ptr = attrsPtr;
        storage.addRelocation(ownerOffset + attributesFieldOffset + offsetof(Runtime::Slice<Runtime::Attribute>, ptr), attrsOffset);

        for (uint32_t i = 0; i < attributes.attributes.size(); ++i)
        {
            const AttributeInstance& attribute  = attributes.attributes[i];
            Runtime::Attribute&      rtAttr     = attrsPtr[i];
            const uint32_t           attrOffset = attrsOffset + static_cast<uint32_t>(i * sizeof(Runtime::Attribute));

            if (attribute.symbol)
            {
                const TypeRef attributeTypeRef = attribute.symbol->typeRef();
                SWC_ASSERT(attributeTypeRef.isValid());

                const auto& typeEntry = requireCacheEntry(cache, attributeTypeRef);
                storage.addRelocation(attrOffset + offsetof(Runtime::Attribute, type), typeEntry.offset);
                rtAttr.type = storage.ptr<Runtime::TypeInfo>(typeEntry.offset);
            }

            exportAttributeParams(sema, cache, storage, attrOffset, rtAttr, attribute);
        }
    }

    void initEnum(Sema& sema, DataSegment& storage, Runtime::TypeInfoEnum& rtType, uint32_t offset, const TypeInfo& type, TypeGen::TypeGenCache::Entry& entry)
    {
        TaskContext&      ctx        = sema.ctx();
        const SymbolEnum& symEnum    = type.payloadSymEnum();
        const TypeRef     rawTypeRef = symEnum.underlyingTypeRef();
        const auto        values     = collectEnumValues(symEnum);

        rtType.values.count   = values.size();
        entry.enumValuesCount = static_cast<uint32_t>(values.size());

        if (values.empty())
            return;

        const auto [valuesOffset, valuesPtr] = storage.reserveSpan<Runtime::TypeEnumValue>(static_cast<uint32_t>(values.size()), DataSegmentAllocationKind::TypeMetadata);

        rtType.values.ptr      = valuesPtr;
        entry.enumValuesOffset = valuesOffset;
        storage.addRelocation(offset + offsetof(Runtime::TypeInfoEnum, values.ptr), valuesOffset);

        const TypeInfo& rawType   = ctx.typeMgr().get(rawTypeRef);
        const uint64_t  valueSize = rawType.sizeOf(ctx);

        // All values share their underlying layout. Refill one temporary after each payload
        // has been materialized, preserving zero padding and omitted aggregate elements.
        SmallVector<std::byte, 16> valueBytes;
        for (uint32_t i = 0; i < values.size(); ++i)
        {
            const SymbolEnumValue* symValue = values[i];
            SWC_ASSERT(symValue);

            Runtime::TypeEnumValue& value      = valuesPtr[i];
            const uint32_t          elemOffset = valuesOffset + static_cast<uint32_t>(i * sizeof(Runtime::TypeEnumValue));
            const std::string_view  name       = symValue->name(ctx);

            value.name.length = storage.addString(elemOffset, offsetof(Runtime::TypeEnumValue, name.ptr), name);
            value.crc         = Math::crc32(name);

            if (!valueSize)
                continue;

            const ConstantValue& enumCst     = ctx.cstMgr().get(symValue->cstRef());
            const ConstantRef    rawValueRef = enumCst.isEnumValue() ? enumCst.getEnumValue() : symValue->cstRef();

            valueBytes.clear();
            valueBytes.resize(valueSize, std::byte{0});
            ConstantLower::lowerToBytes(sema, valueBytes, rawValueRef, rawType);

            uint32_t     valueOffset    = INVALID_REF;
            const Result materializeRes = ConstantLower::materializeStaticPayload(sema, valueOffset, storage, rawType, valueBytes);
            SWC_ASSERT(materializeRes == Result::Continue);
            SWC_ASSERT(valueOffset != INVALID_REF);

            storage.addRelocation(elemOffset + offsetof(Runtime::TypeEnumValue, value), valueOffset);
            value.value = storage.ptr<std::byte>(valueOffset);
        }
    }

    void initStruct(Sema& sema, DataSegment& storage, Runtime::TypeInfoStruct& rtType, uint32_t offset, const TypeInfo& type, TypeGen::TypeGenCache::Entry& entry)
    {
        TaskContext& ctx = sema.ctx();

        const Utf8 name = type.toName(ctx);

        rtType.structName.length = storage.addString(offset, offsetof(Runtime::TypeInfoStruct, structName.ptr), name);

        if (type.isStruct())
        {
            const SymbolStruct& symStruct = type.payloadSymStruct();
            const auto          slots     = symStruct.dynamicSlotOffsets();
            if (!slots.empty())
            {
                const auto [slotsOffset, slotsPtr] = storage.reserveSpan<Runtime::DynamicStructInfo>(static_cast<uint32_t>(slots.size()), DataSegmentAllocationKind::TypeMetadata);

                rtType.dynamicSlots.ptr   = slotsPtr;
                rtType.dynamicSlots.count = slots.size();
                storage.addRelocation(offset + offsetof(Runtime::TypeInfoStruct, dynamicSlots.ptr), slotsOffset);

                for (size_t i = 0; i < slots.size(); ++i)
                {
                    slotsPtr[i].type   = &rtType.base;
                    slotsPtr[i].offset = slots[i];
                    storage.addRelocation(slotsOffset + static_cast<uint32_t>(i * sizeof(Runtime::DynamicStructInfo)) + offsetof(Runtime::DynamicStructInfo, type), offset);
                }
            }

            if (!SymbolStruct::typeRequiresExplicitInitialization(sema, symStruct.typeRef()))
            {
                if (const auto* opInit = symStruct.effectiveOpInit(ctx))
                    storage.addFunctionRelocation(offset + offsetof(Runtime::TypeInfoStruct, opInit), opInit, true);
            }

            if (const auto* opDrop = symStruct.effectiveOpDrop(ctx))
                storage.addFunctionRelocation(offset + offsetof(Runtime::TypeInfoStruct, opDrop), opDrop, true);
            if (const auto* opPostCopy = symStruct.effectiveOpPostCopy(ctx))
                storage.addFunctionRelocation(offset + offsetof(Runtime::TypeInfoStruct, opPostCopy), opPostCopy, true);
            if (const auto* opPostMove = symStruct.effectiveOpPostMove(ctx))
                storage.addFunctionRelocation(offset + offsetof(Runtime::TypeInfoStruct, opPostMove), opPostMove, true);

            if (symStruct.isGenericInstance())
            {
                const SymbolStruct* genericRoot = symStruct.genericRootSym();
                if (genericRoot)
                {
                    entry.structFromGenericTypeRef = genericRoot->typeRef();

                    SmallVector<SemaGeneric::GenericParamDesc> genericParams;
                    SmallVector<GenericInstanceKey>            genericArgs;
                    if (SemaGeneric::Internal::loadStructInstanceGenericArgs(sema, symStruct, genericParams, genericArgs))
                        exportGenericRuntimeTypeValues(sema, storage, offset, offsetof(Runtime::TypeInfoStruct, generics.ptr), rtType, genericParams.span(), genericArgs.span(), entry.structGenericsOffset, entry.structGenericsCount, entry.structGenericTypes);
                }
            }
        }

        if (type.isAggregateStruct())
        {
            const auto& aggregate = type.payloadAggregate();

            rtType.fields.count = aggregate.types.size();

            entry.structFieldsCount = static_cast<uint32_t>(aggregate.types.size());
            entry.structFieldTypes.clear();

            entry.usingFieldsCount = 0;
            entry.usingFieldTypes.clear();
            entry.usingFieldsOffset = 0;

            if (aggregate.types.empty())
            {
                entry.structFieldsOffset = 0;
                return;
            }

            const auto [fieldsOffset, fieldsPtr] = storage.reserveSpan<Runtime::TypeField>(entry.structFieldsCount, DataSegmentAllocationKind::TypeMetadata);

            entry.structFieldsOffset = fieldsOffset;
            rtType.fields.ptr        = fieldsPtr;
            storage.addRelocation(offset + offsetof(Runtime::TypeInfoStruct, fields.ptr), fieldsOffset);

            uint64_t curOffset = 0;
            for (uint32_t i = 0; i < entry.structFieldsCount; ++i)
            {
                const TypeRef fieldTypeRef = aggregate.types[i];
                entry.structFieldTypes.push_back(fieldTypeRef);

                Runtime::TypeField& tv         = fieldsPtr[i];
                const uint32_t      elemOffset = fieldsOffset + static_cast<uint32_t>(i * sizeof(Runtime::TypeField));

                if (aggregate.names.size() > i && aggregate.names[i].isValid())
                {
                    const auto& id = ctx.idMgr().get(aggregate.names[i]);

                    setTypeFieldName(storage, elemOffset, id.name);
                }

                const TypeInfo& fieldType = ctx.typeMgr().get(fieldTypeRef);
                const uint32_t  align     = std::max<uint32_t>(fieldType.alignOf(ctx), 1);

                curOffset = ((curOffset + align - 1) / align) * align;
                tv.offset = static_cast<uint32_t>(curOffset);
                curOffset += fieldType.sizeOf(ctx);
            }

            return;
        }

        const SymbolStruct&          symStruct = type.payloadSymStruct();
        SmallVector<SymbolVariable*> filtered;
        const auto                   fields     = TypeGenInternal::reflectedFields(filtered, ctx, symStruct);
        auto                         interfaces = symStruct.interfaces();
        // Interface implementations can finish concurrently. Reflection order must describe
        // declaration identity, not the order in which their semantic jobs completed.
        std::ranges::sort(interfaces, {}, [&](const SymbolImpl* impl) { return impl->symInterface()->getFullScopedName(ctx); });

        std::vector<const SymbolFunction*> methods;
        SmallVector<TypeRef>               methodTypes;
        if (symStruct.exportsRuntimeMethods(ctx))
        {
            for (const SymbolFunction* symMethod : symStruct.methods())
            {
                if (!symMethod)
                    continue;

                const TypeRef methodTypeRef = TypeGen::reflectedMethodTypeRef(ctx, *symMethod);
                if (!methodTypeRef.isValid())
                    continue;

                methods.push_back(symMethod);
                methodTypes.push_back(methodTypeRef);
            }
        }

        uint32_t usingCount = 0;
        for (const SymbolVariable* symField : fields)
        {
            if (symField && symField->isUsingField())
                ++usingCount;
        }

        rtType.fields.count      = fields.size();
        rtType.usingFields.count = usingCount;
        rtType.methods.count     = methods.size();
        rtType.interfaces.count  = interfaces.size();

        entry.structFieldsCount = static_cast<uint32_t>(fields.size());
        entry.structFieldTypes.clear();

        entry.usingFieldsCount = usingCount;
        entry.usingFieldTypes.clear();

        entry.structMethodsCount = static_cast<uint32_t>(methods.size());
        entry.structMethodTypes.clear();
        entry.structMethodTypes.append(methodTypes.data(), methodTypes.size());
        entry.structMethods.assign(methods.begin(), methods.end());

        entry.structInterfacesCount = static_cast<uint32_t>(interfaces.size());
        entry.structInterfaceTypes.clear();
        entry.structInterfaces.assign(interfaces.begin(), interfaces.end());

        if (fields.empty())
        {
            entry.structFieldsOffset = 0;
            entry.usingFieldsOffset  = 0;
        }
        else
        {
            const auto [fieldsOffset, fieldsPtr] = storage.reserveSpan<Runtime::TypeField>(static_cast<uint32_t>(fields.size()), DataSegmentAllocationKind::TypeMetadata);

            entry.structFieldsOffset = fieldsOffset;
            rtType.fields.ptr        = fieldsPtr;
            storage.addRelocation(offset + offsetof(Runtime::TypeInfoStruct, fields.ptr), fieldsOffset);

            Runtime::TypeField* usingFieldsPtr    = nullptr;
            uint32_t            usingFieldsOffset = 0;
            if (usingCount)
            {
                const auto usingStorage = storage.reserveSpan<Runtime::TypeField>(usingCount, DataSegmentAllocationKind::TypeMetadata);

                usingFieldsOffset       = usingStorage.first;
                usingFieldsPtr          = usingStorage.second;
                entry.usingFieldsOffset = usingFieldsOffset;
                rtType.usingFields.ptr  = usingFieldsPtr;
                storage.addRelocation(offset + offsetof(Runtime::TypeInfoStruct, usingFields.ptr), usingFieldsOffset);
            }
            else
            {
                entry.usingFieldsOffset = 0;
            }

            uint32_t usingIndex = 0;
            for (uint32_t i = 0; i < fields.size(); ++i)
            {
                const SymbolVariable* symField = fields[i];
                SWC_ASSERT(symField);

                Runtime::TypeField&    tv         = fieldsPtr[i];
                const auto&            id         = ctx.idMgr().get(symField->idRef());
                const std::string_view fieldName  = id.name;
                const uint32_t         elemOffset = fieldsOffset + static_cast<uint32_t>(i * sizeof(Runtime::TypeField));

                setTypeFieldName(storage, elemOffset, fieldName);
                tv.offset = symField->offset();

                if (symField->isUsingField())
                    tv.flags = enumOr(tv.flags, Runtime::TypeValueFlags::HasUsing);
                if (symField->hasExtraFlag(SymbolVariableFlagsE::LateInit))
                    tv.flags = enumOr(tv.flags, Runtime::TypeValueFlags::LateInit);

                // Reflection reports the declared access so generic walkers (serialization, the
                // property grid) can leave implementation state alone.
                switch (symField->memberAccess())
                {
                    case MemberAccess::Internal:
                        tv.flags = enumOr(tv.flags, Runtime::TypeValueFlags::Internal);
                        break;
                    case MemberAccess::Private:
                        tv.flags = enumOr(tv.flags, Runtime::TypeValueFlags::Private);
                        break;
                    case MemberAccess::Public:
                        break;
                }

                if (symField->isMemberReadOnly())
                    tv.flags = enumOr(tv.flags, Runtime::TypeValueFlags::ReadOnly);

                entry.structFieldTypes.push_back(symField->typeRef());

                if (!symField->isUsingField())
                    continue;

                SWC_ASSERT(usingFieldsPtr != nullptr);
                SWC_ASSERT(usingIndex < usingCount);

                Runtime::TypeField& usingTv         = usingFieldsPtr[usingIndex];
                const uint32_t      usingElemOffset = usingFieldsOffset + static_cast<uint32_t>(usingIndex * sizeof(Runtime::TypeField));

                setTypeFieldName(storage, usingElemOffset, fieldName);
                usingTv.offset = symField->offset();
                usingTv.flags  = enumOr(usingTv.flags, Runtime::TypeValueFlags::HasUsing);

                entry.usingFieldTypes.push_back(symField->typeRef());
                ++usingIndex;
            }
        }

        if (methods.empty())
        {
            entry.structMethodsOffset = 0;
        }
        else
        {
            const auto [methodsOffset, methodsPtr] = storage.reserveSpan<Runtime::TypeValue>(entry.structMethodsCount, DataSegmentAllocationKind::TypeMetadata);

            entry.structMethodsOffset = methodsOffset;
            rtType.methods.ptr        = methodsPtr;
            storage.addRelocation(offset + offsetof(Runtime::TypeInfoStruct, methods.ptr), methodsOffset);

            for (uint32_t i = 0; i < entry.structMethodsCount; ++i)
            {
                const SymbolFunction* symMethod = methods[i];
                SWC_ASSERT(symMethod);

                Runtime::TypeValue&    tv         = methodsPtr[i];
                const uint32_t         elemOffset = methodsOffset + static_cast<uint32_t>(i * sizeof(Runtime::TypeValue));
                const std::string_view methodName = symMethod->name(ctx);

                tv.name.length = storage.addString(elemOffset, offsetof(Runtime::TypeValue, name.ptr), methodName);
                tv.crc         = Math::crc32(methodName);

                if (canReflectMethodValue(*symMethod))
                    storage.addFunctionRelocation(elemOffset + offsetof(Runtime::TypeValue, value), symMethod, true);
            }
        }

        if (interfaces.empty())
        {
            entry.structInterfacesOffset = 0;
        }
        else
        {
            const auto [interfacesOffset, interfacesPtr] = storage.reserveSpan<Runtime::TypeValue>(entry.structInterfacesCount, DataSegmentAllocationKind::TypeMetadata);

            entry.structInterfacesOffset = interfacesOffset;
            rtType.interfaces.ptr        = interfacesPtr;
            storage.addRelocation(offset + offsetof(Runtime::TypeInfoStruct, interfaces.ptr), interfacesOffset);

            for (uint32_t i = 0; i < entry.structInterfacesCount; ++i)
            {
                const SymbolImpl*      symImpl      = interfaces[i];
                const SymbolInterface* symInterface = symImpl ? symImpl->symInterface() : nullptr;
                SWC_ASSERT(symInterface != nullptr);

                Runtime::TypeValue& tv         = interfacesPtr[i];
                const uint32_t      elemOffset = interfacesOffset + static_cast<uint32_t>(i * sizeof(Runtime::TypeValue));

                tv.name.length = storage.addString(elemOffset, offsetof(Runtime::TypeValue, name.ptr), Utf8{symInterface->getFullScopedName(ctx)});
                entry.structInterfaceTypes.push_back(symInterface->typeRef());

                // Runtime interface construction needs the implementation table when the
                // implementing struct is outside the call site's static candidates. Match
                // SymbolImpl::ensureInterfaceMethodTable: the owning typeinfo comes first,
                // followed by resolved method pointers. Generic roots have no concrete
                // method code to relocate.
                const auto&                        itfMethods = symInterface->functions();
                SmallVector<const SymbolFunction*> implMethods;
                implMethods.reserve(itfMethods.size());

                bool itableComplete = !symStruct.isGenericRoot() || symStruct.isGenericInstance();
                for (const SymbolFunction* itfMethod : itfMethods)
                {
                    if (!itableComplete)
                        break;

                    const SymbolFunction* implMethod = itfMethod ? symImpl->resolveInterfaceMethodTarget(ctx, *itfMethod) : nullptr;
                    if (!implMethod || !canReflectMethodValue(*implMethod, true) || implMethod->isGenericRoot())
                    {
                        itableComplete = false;
                        break;
                    }

                    implMethods.push_back(implMethod);
                }

                if (itableComplete)
                {
                    const uint32_t slotCount           = static_cast<uint32_t>(implMethods.size()) + 1;
                    const auto [tableOffset, tablePtr] = storage.reserveSpan<const void*>(slotCount, DataSegmentAllocationKind::TypeMetadata);

                    // The first slot points back to the owning struct's typeinfo.
                    tablePtr[0] = storage.ptr<Runtime::TypeInfo>(offset);
                    storage.addRelocation(tableOffset, offset);

                    for (uint32_t m = 0; m < implMethods.size(); ++m)
                        storage.addFunctionRelocation(tableOffset + static_cast<uint32_t>((m + 1) * sizeof(void*)), implMethods[m], true);

                    storage.addRelocation(elemOffset + offsetof(Runtime::TypeValue, value), tableOffset);
                    tv.value = storage.ptr<std::byte>(tableOffset);
                }
            }
        }
    }

    void initFunc(Sema& sema, DataSegment& storage, Runtime::TypeInfoFunc& rtType, uint32_t offset, const TypeInfo& type, TypeGen::TypeGenCache::Entry& entry)
    {
        TaskContext&          ctx        = sema.ctx();
        const SymbolFunction& symFunc    = type.payloadSymFunction();
        const auto&           parameters = symFunc.parameters();

        entry.funcParamsOffset = 0;
        entry.funcParamsCount  = static_cast<uint32_t>(parameters.size());
        entry.funcParamTypes.clear();

        entry.funcGenericsOffset = 0;
        entry.funcGenericsCount  = 0;
        entry.funcGenericTypes.clear();

        entry.funcReturnTypeRef = TypeRef::invalid();

        if (symFunc.isGenericInstance())
        {
            SmallVector<SemaGeneric::GenericParamDesc> genericParams;
            SmallVector<GenericInstanceKey>            genericArgs;
            if (SemaGeneric::Internal::loadFunctionInstanceGenericArgs(sema, symFunc, genericParams, genericArgs))
                exportGenericRuntimeTypeValues(sema, storage, offset, offsetof(Runtime::TypeInfoFunc, generics.ptr), rtType, genericParams.span(), genericArgs.span(), entry.funcGenericsOffset, entry.funcGenericsCount, entry.funcGenericTypes);
        }

        if (!parameters.empty())
        {
            const auto [paramsOffset, paramsPtr] = storage.reserveSpan<Runtime::TypeParameter>(entry.funcParamsCount, DataSegmentAllocationKind::TypeMetadata);

            entry.funcParamsOffset  = paramsOffset;
            rtType.parameters.ptr   = paramsPtr;
            rtType.parameters.count = entry.funcParamsCount;
            storage.addRelocation(offset + offsetof(Runtime::TypeInfoFunc, parameters.ptr), paramsOffset);

            for (uint32_t i = 0; i < entry.funcParamsCount; ++i)
            {
                const SymbolVariable* symParam = parameters[i];
                SWC_ASSERT(symParam);

                Runtime::TypeParameter& parameter = paramsPtr[i];
                std::string_view        paramName;
                if (symParam->idRef().isValid() && !symParam->isUnnamed())
                {
                    const auto& id = ctx.idMgr().get(symParam->idRef());
                    paramName      = id.name;
                }

                const uint32_t elemOffset = paramsOffset + static_cast<uint32_t>(i * sizeof(Runtime::TypeParameter));

                parameter.name.length = storage.addString(elemOffset, offsetof(Runtime::TypeParameter, name.ptr), paramName);

                entry.funcParamTypes.push_back(symParam->typeRef());
            }
        }

        if (symFunc.returnTypeRef().isValid())
        {
            const TypeRef returnTypeRef = symFunc.returnTypeRef();
            if (!ctx.typeMgr().get(returnTypeRef).isVoid())
                entry.funcReturnTypeRef = returnTypeRef;
        }
    }
}

TypeGen::LifecycleFlags TypeGen::lifecycleFlagsOfType(TaskContext& ctx, const TypeInfo& type)
{
    WalkPath<TypeRef> visiting;
    return lifecycleFlagsOfTypeRec(ctx, type, visiting);
}

TypeGen::LifecycleFlags TypeGen::lifecycleFlagsOfTypeRef(TaskContext& ctx, const TypeRef typeRef)
{
    WalkPath<TypeRef> visiting;
    return lifecycleFlagsOfTypeRefRec(ctx, typeRef, visiting);
}

// The first struct reached from 'typeRef' that denies a copy for 'denial': one that declares
// 'opDrop' without an 'opPostCopy', or one marked '#[Swag.NoCopy]'. Invalid when the copy is
// denied for the other reason, or not denied at all.
TypeRef TypeGen::copyDenialTypeRef(TaskContext& ctx, const TypeRef typeRef, const CopyDenial denial)
{
    RefSet<TypeRef> visited;
    return copyDenialTypeRefRec(ctx, typeRef, denial, visited);
}

const SymbolFunction* TypeGen::undecidedPostCopy(TaskContext& ctx, const TypeRef typeRef)
{
    RefSet<TypeRef> visited;
    return undecidedPostCopyRec(ctx, typeRef, visited);
}

void TypeGen::initTypeInfoPayload(Sema& sema, DataSegment& storage, Runtime::TypeInfo& rtType, uint32_t offset, LayoutKind kind, const TypeRef typeRef, const TypeInfo& type, TypeGenCache::Entry& entry)
{
    // The cache miss supplies a fresh Entry and zeroed storage for every layout.
    initCommon(sema, storage, rtType, offset, typeRef, type);

    switch (kind)
    {
        case LayoutKind::Native:
            initNative(*reinterpret_cast<Runtime::TypeInfoNative*>(&rtType), type);
            break;

        case LayoutKind::Enum:
            initEnum(sema, storage, *reinterpret_cast<Runtime::TypeInfoEnum*>(&rtType), offset, type, entry);
            break;

        case LayoutKind::Array:
            initArray(*reinterpret_cast<Runtime::TypeInfoArray*>(&rtType), type);
            break;

        case LayoutKind::Simd:
            reinterpret_cast<Runtime::TypeInfoSimd*>(&rtType)->count = type.payloadSimdLaneCount();
            break;

        case LayoutKind::Struct:
            initStruct(sema, storage, *reinterpret_cast<Runtime::TypeInfoStruct*>(&rtType), offset, type, entry);
            break;

        case LayoutKind::Func:
            initFunc(sema, storage, *reinterpret_cast<Runtime::TypeInfoFunc*>(&rtType), offset, type, entry);
            break;

        default:
            break;
    }
}

std::pair<uint32_t, Runtime::TypeInfo*> TypeGen::allocateTypeInfoPayload(DataSegment& storage, LayoutKind kind)
{
    switch (kind)
    {
        case LayoutKind::Native:
            return reservePayload<Runtime::TypeInfoNative>(storage, kind);

        case LayoutKind::Enum:
            return reservePayload<Runtime::TypeInfoEnum>(storage, kind);

        case LayoutKind::Array:
            return reservePayload<Runtime::TypeInfoArray>(storage, kind);

        case LayoutKind::Slice:
            return reservePayload<Runtime::TypeInfoSlice>(storage, kind);

        case LayoutKind::Pointer:
            return reservePayload<Runtime::TypeInfoPointer>(storage, kind);

        case LayoutKind::Struct:
            return reservePayload<Runtime::TypeInfoStruct>(storage, kind);

        case LayoutKind::Alias:
            return reservePayload<Runtime::TypeInfoAlias>(storage, kind);

        case LayoutKind::Variadic:
        case LayoutKind::TypedVariadic:
            return reservePayload<Runtime::TypeInfoVariadic>(storage, kind);

        case LayoutKind::CodeBlock:
            return reservePayload<Runtime::TypeInfoCodeBlock>(storage, kind);

        case LayoutKind::Func:
            return reservePayload<Runtime::TypeInfoFunc>(storage, kind);

        case LayoutKind::Simd:
            return reservePayload<Runtime::TypeInfoSimd>(storage, kind);

        case LayoutKind::Interface:
        case LayoutKind::Invalid:
        default:
        {
            const auto res   = storage.reserve<Runtime::TypeInfo>(DataSegmentAllocationKind::TypeMetadata);
            res.second->kind = kind;
            return res;
        }
    }
}

void TypeGen::wireRelocations(Sema& sema, const TypeGenCache& cache, DataSegment& storage, TypeRef key, const TypeGenCache::Entry& entry, LayoutKind kind)
{
    const TaskContext& ctx     = sema.ctx();
    TypeManager&       typeMgr = sema.typeMgr();
    const TypeInfo&    keyType = typeMgr.get(key);

    const auto& metadataEntry = requireCacheEntry(cache, entry.rtTypeRef);
    const auto* metadata      = storage.ptr<Runtime::TypeInfoStruct>(metadataEntry.offset);
    SWC_ASSERT(metadata->dynamicSlots.count == 1);
    SWC_ASSERT(metadata->dynamicSlots.ptr[0].offset == offsetof(Runtime::TypeInfo, dynamicIdentity));

    auto*   payload            = storage.ptr<Runtime::TypeInfo>(entry.offset);
    TypeRef unqualifiedTypeRef = key;
    if (keyType.isConst() || keyType.isNullable() || keyType.hasFlag(TypeInfoFlagsE::ReadOnlyStorage))
    {
        TypeInfo unqualified = keyType;
        unqualified.removeFlag(TypeInfoFlagsE::Const);
        unqualified.removeFlag(TypeInfoFlagsE::Nullable);
        unqualified.removeFlag(TypeInfoFlagsE::ReadOnlyStorage);
        unqualifiedTypeRef = typeMgr.addType(unqualified);
    }

    const auto& unqualifiedEntry = requireCacheEntry(cache, unqualifiedTypeRef);
    addTypeRelocation(storage, entry.offset, offsetof(Runtime::TypeInfo, unqualified), unqualifiedEntry.offset);

    // A copied or user-created descriptor must not acquire a compiler type's identity.
    // Its self reference is sealed in the hidden DynCast slot, outside public fields.
    const auto allocationKind             = static_cast<DataSegmentAllocationKind>(std::to_underlying(DataSegmentAllocationKind::TypeDescriptorIdentity) + std::to_underlying(kind));
    const auto [identityOffset, identity] = storage.reserve<Runtime::DynamicStructInfo>(allocationKind);

    identity->type           = &metadata->base;
    identity->offset         = offsetof(Runtime::TypeInfo, dynamicIdentity);
    identity->runtimeType    = payload;
    payload->dynamicIdentity = identity;
    storage.addRelocation(identityOffset + offsetof(Runtime::DynamicStructInfo, type), metadataEntry.offset);
    storage.addRelocation(identityOffset + offsetof(Runtime::DynamicStructInfo, runtimeType), entry.offset);
    storage.addRelocation(entry.offset + offsetof(Runtime::TypeInfo, dynamicIdentity), identityOffset);
    storage.setAllocationIdentity(entry.offset, descriptorIdentity(ctx, storage, entry, keyType));

    switch (kind)
    {
        case LayoutKind::Enum:
        {
            const SymbolEnum& symEnum = keyType.payloadSymEnum();
            const TypeRef     depKey  = symEnum.underlyingTypeRef();
            const auto&       dep     = requireCacheEntry(cache, depKey);

            addTypeRelocation(storage, entry.offset, offsetof(Runtime::TypeInfoEnum, rawType), dep.offset);

            exportAttributes(sema, cache, storage, entry.offset, offsetof(Runtime::TypeInfoEnum, attributes), symEnum.attributes());

            if (entry.enumValuesCount && entry.enumValuesOffset)
            {
                const auto values = collectEnumValues(symEnum);
                SWC_ASSERT(values.size() == entry.enumValuesCount);

                for (uint32_t i = 0; i < entry.enumValuesCount; ++i)
                {
                    const uint32_t elemOffset = entry.enumValuesOffset + static_cast<uint32_t>(i * sizeof(Runtime::TypeEnumValue));

                    exportAttributes(sema, cache, storage, elemOffset, offsetof(Runtime::TypeEnumValue, attributes), values[i]->attributes());
                }
            }

            break;
        }

        case LayoutKind::Pointer:
        {
            const TypeRef depKey = TypeGenInternal::pointerLayoutDepTypeRef(typeMgr, keyType);
            const auto&   dep    = requireCacheEntry(cache, depKey);

            addTypeRelocation(storage, entry.offset, offsetof(Runtime::TypeInfoPointer, pointedType), dep.offset);
            break;
        }

        case LayoutKind::Slice:
            addTypeRelocation(storage, entry.offset, offsetof(Runtime::TypeInfoSlice, pointedType), payloadDepEntry(cache, keyType).offset);
            break;

        case LayoutKind::Simd:
        {
            const auto& dep = requireCacheEntry(cache, keyType.payloadSimdLaneTypeRef());

            addTypeRelocation(storage, entry.offset, offsetof(Runtime::TypeInfoSimd, laneType), dep.offset);
            break;
        }

        case LayoutKind::Array:
        {
            const TypeRef pointedTypeRef = typeMgr.arrayElementTypeRef(keyType);
            const auto&   dep            = requireCacheEntry(cache, pointedTypeRef);

            addTypeRelocation(storage, entry.offset, offsetof(Runtime::TypeInfoArray, pointedType), dep.offset);

            const TypeRef finalTypeRef = resolveArrayFinalTypeRef(typeMgr, ctx, keyType);
            const auto&   fin          = requireCacheEntry(cache, finalTypeRef);

            addTypeRelocation(storage, entry.offset, offsetof(Runtime::TypeInfoArray, finalType), fin.offset);
            break;
        }

        case LayoutKind::Alias:
            addTypeRelocation(storage, entry.offset, offsetof(Runtime::TypeInfoAlias, rawType), payloadDepEntry(cache, keyType).offset);
            break;

        case LayoutKind::TypedVariadic:
            addTypeRelocation(storage, entry.offset, offsetof(Runtime::TypeInfoVariadic, rawType), payloadDepEntry(cache, keyType).offset);
            break;

        case LayoutKind::CodeBlock:
            addTypeRelocation(storage, entry.offset, offsetof(Runtime::TypeInfoCodeBlock, rawType), payloadDepEntry(cache, keyType).offset);
            break;

        case LayoutKind::Struct:
        {
            SWC_ASSERT(entry.structGenericTypes.size() == entry.structGenericsCount);
            SWC_ASSERT(entry.structFieldTypes.size() == entry.structFieldsCount);
            SWC_ASSERT(entry.structMethodTypes.size() == entry.structMethodsCount);
            SWC_ASSERT(entry.structInterfaceTypes.size() == entry.structInterfacesCount);
            SWC_ASSERT(entry.usingFieldTypes.size() == entry.usingFieldsCount);

            wireTypeValueArrayPointedRelocations(cache, storage, entry.structGenericTypes, entry.structGenericsOffset);
            wireTypeFieldReferences(cache, storage, entry.structFieldTypes, entry.structFieldsOffset);
            wireTypeValueArrayPointedRelocations(cache, storage, entry.structMethodTypes, entry.structMethodsOffset);
            wireTypeValueArrayPointedRelocations(cache, storage, entry.structInterfaceTypes, entry.structInterfacesOffset);
            wireTypeFieldReferences(cache, storage, entry.usingFieldTypes, entry.usingFieldsOffset);

            if (entry.structFromGenericTypeRef.isValid())
            {
                const auto& dep = requireCacheEntry(cache, entry.structFromGenericTypeRef);

                addTypeRelocation(storage, entry.offset, offsetof(Runtime::TypeInfoStruct, fromGeneric), dep.offset);
            }

            if (keyType.isAggregateStruct())
                break;

            const SymbolStruct& symStruct = keyType.payloadSymStruct();
            exportAttributes(sema, cache, storage, entry.offset, offsetof(Runtime::TypeInfoStruct, attributes), symStruct.attributes());

            uint32_t                     usingIndex = 0;
            SmallVector<SymbolVariable*> filtered;
            const auto                   fields = TypeGenInternal::reflectedFields(filtered, ctx, symStruct);
            for (uint32_t i = 0; i < fields.size(); ++i)
            {
                const SymbolVariable* field = fields[i];
                SWC_ASSERT(field);

                if (!field->attributes().attributes.empty())
                {
                    const uint32_t elemOffset           = entry.structFieldsOffset + static_cast<uint32_t>(i * sizeof(Runtime::TypeField));
                    const auto [detailsOffset, details] = typeFieldDetails(storage, elemOffset);
                    exportAttributes(sema, cache, storage, detailsOffset, offsetof(Runtime::TypeFieldDetails, attributes), field->attributes());
                }

                if (!field->isUsingField())
                    continue;

                SWC_ASSERT(usingIndex < entry.usingFieldsCount);
                if (!field->attributes().attributes.empty())
                {
                    const uint32_t usingElemOffset      = entry.usingFieldsOffset + static_cast<uint32_t>(usingIndex * sizeof(Runtime::TypeField));
                    const auto [detailsOffset, details] = typeFieldDetails(storage, usingElemOffset);
                    exportAttributes(sema, cache, storage, detailsOffset, offsetof(Runtime::TypeFieldDetails, attributes), field->attributes());
                }
                ++usingIndex;
            }

            SWC_ASSERT(entry.structMethods.size() == entry.structMethodsCount);
            for (uint32_t i = 0; i < entry.structMethods.size(); ++i)
            {
                const SymbolFunction* method = entry.structMethods[i];
                SWC_ASSERT(method);

                const uint32_t elemOffset = entry.structMethodsOffset + static_cast<uint32_t>(i * sizeof(Runtime::TypeValue));

                exportAttributes(sema, cache, storage, elemOffset, offsetof(Runtime::TypeValue, attributes), method->attributes());
            }

            break;
        }

        case LayoutKind::Func:
        {
            SWC_ASSERT(entry.funcGenericTypes.size() == entry.funcGenericsCount);
            SWC_ASSERT(entry.funcParamTypes.size() == entry.funcParamsCount);

            wireTypeValueArrayPointedRelocations(cache, storage, entry.funcGenericTypes, entry.funcGenericsOffset);

            if (entry.funcReturnTypeRef.isValid())
            {
                const auto& dep = requireCacheEntry(cache, entry.funcReturnTypeRef);

                addTypeRelocation(storage, entry.offset, offsetof(Runtime::TypeInfoFunc, returnType), dep.offset);
            }

            const SymbolFunction& symFunc = keyType.payloadSymFunction();
            if (!symFunc.isAttribute())
                exportAttributes(sema, cache, storage, entry.offset, offsetof(Runtime::TypeInfoFunc, attributes), symFunc.attributes());

            for (uint32_t i = 0; i < symFunc.parameters().size(); ++i)
            {
                const SymbolVariable* param = symFunc.parameters()[i];
                SWC_ASSERT(param);

                const uint32_t elemOffset    = entry.funcParamsOffset + static_cast<uint32_t>(i * sizeof(Runtime::TypeParameter));
                const auto&    parameterType = requireCacheEntry(cache, entry.funcParamTypes[i]);
                addTypeRelocation(storage, elemOffset, offsetof(Runtime::TypeParameter, pointedType), parameterType.offset);
                exportAttributes(sema, cache, storage, elemOffset, offsetof(Runtime::TypeParameter, attributes), param->attributes());
            }

            break;
        }

        default:
            break;
    }
}

SWC_END_NAMESPACE();
