#pragma once
#include "Compiler/Lexer/SourceCodeRange.h"
#include "Support/Core/PagedStore.h"
#include "Support/Core/RefTypes.h"

SWC_BEGIN_NAMESPACE();

class TaskContext;

struct Identifier
{
    std::string_view name;
};

class IdentifierManager
{
public:
    enum class RuntimeFunctionKind : uint8_t
    {
        Exit,
        EnsureRuntimeAllocator,
        SetupRuntime,
        SetupUnixArguments,
        ReleaseRuntime,
        CloseRuntime,

        HasErr,
        IsErrContext,
        SetErrRaw,
        PushErr,
        PopErr,
        CatchErr,
        EndErr,
        BindErr,
        ClearErr,
        StoreErr,

        FailedExpect,
        FailedCast,
        Panic,
        SafetyPanic,
        IndexPanic,
        SliceBoundsPanic,
        LoopCountPanic,

        ValueBorrowWrite,
        ValueBorrowLeave,
        ValueBorrowEnter,

        As,
        DynamicCast,
        RuntimeTypeCast,
        RuntimeValueCast,
        Is,
        TypeCmp,

        TlsAlloc,
        TlsSetValue,
        TlsGetPtr,
        TlsGetValue,
        TlsVarPtr,
        HostProcessStorage,
        HostCurrentThreadId,

        RaiseException,

        StringCmp,
        SliceCmp,

        RunTest,
        TestsDone,

        ParallelRange,
        ParallelRangeFallible,

        Count,
    };

    enum class PredefinedName : uint8_t
    {
        Swag,
        AttributeUsage,
        AttrUsage,
        AttrMulti,
        TestTag,
        ConstExpr,
        ReadOnly,
        PrintMicro,
        PrintAst,
        Compiler,
        Inline,
        NoInline,
        Optimize,
        PlaceHolder,
        Macro,
        Mixin,
        Implicit,
        EnumFlags,
        Incomplete,
        Named,
        ReservedEnumAttribute,
        NoDuplicate,
        FullInit,
        Commutative,
        Operators,
        OperatorIgnore,
        Owns,
        CalleeReturn,
        NoReturn,
        Foreign,
        Discardable,
        Propagate,
        NoCopy,
        DynCast,
        Signal,
        Opaque,
        NoDoc,
        Strict,

        Me,

        TargetOs,
        TargetArch,
        CompilerCommand,

        Operator,
        OpBinary,
        OpBinaryRight,
        OpUnary,
        OpAssign,
        OpIndexAssign,
        OpCast,
        OpEquals,
        OpCompare,
        OpPostCopy,
        OpPostMove,
        OpDrop,
        OpCount,
        OpData,
        OpSet,
        OpSetLiteral,
        OpSlice,
        OpIndex,
        OpIndexSet,
        OpIndexPtr,
        OpVisit,

        TypeInfo,
        TypeInfoNative,
        TypeInfoPointer,
        TypeInfoStruct,
        TypeInfoFunc,
        TypeInfoEnum,
        TypeInfoArray,
        TypeInfoSlice,
        TypeInfoAlias,
        TypeInfoVariadic,
        TypeInfoGeneric,
        TypeInfoNamespace,
        TypeInfoCodeBlock,
        TypeInfoSimd,
        TypeInfoKind,
        TypeInfoNativeKind,
        TypeInfoFlags,

        TypeValue,
        TypeValueFlags,

        Attribute,
        AttributeParam,
        Interface,

        SourceCodeLocation,
        ErrorValue,
        ScratchAllocator,
        Context,
        ContextFlags,
        Module,
        ProcessInfo,
        GlobalToDrop,
        BuildCfg,

        RuntimeExit,
        RuntimeEnsureRuntimeAllocator,
        RuntimeSetupRuntime,
        RuntimeSetupUnixArguments,
        RuntimeReleaseRuntime,
        RuntimeCloseRuntime,

        RuntimeHasErr,
        RuntimeIsErrContext,
        RuntimeSetErrRaw,
        RuntimePushErr,
        RuntimePopErr,
        RuntimeCatchErr,
        RuntimeEndErr,
        RuntimeBindErr,
        RuntimeClearErr,
        RuntimeStoreErr,

        RuntimeFailedExpect,
        RuntimeFailedCast,
        RuntimePanic,
        RuntimeSafetyPanic,
        RuntimeIndexPanic,
        RuntimeSliceBoundsPanic,
        RuntimeLoopCountPanic,

        RuntimeValueBorrowWrite,
        RuntimeValueBorrowLeave,
        RuntimeValueBorrowEnter,

        RuntimeAs,
        RuntimeDynamicCast,
        RuntimeTypeCast,
        RuntimeValueCast,
        RuntimeIs,
        RuntimeTypeCmp,

        RuntimeStringCmp,
        RuntimeSliceCmp,

        RuntimeTlsAlloc,
        RuntimeTlsSetValue,
        RuntimeTlsGetPtr,
        RuntimeTlsGetValue,
        RuntimeTlsVarPtr,
        RuntimeHostProcessStorage,
        RuntimeHostCurrentThreadId,

        RuntimeRaiseException,

        RuntimeRunTest,
        RuntimeTestsDone,

        RuntimeParallelRange,
        RuntimeParallelRangeFallible,

        ClosureAdapter,

        Count,
    };

    void setup(const TaskContext& ctx);

    IdentifierRef addIdentifier(const TaskContext& ctx, const SourceCodeRef& codeRef);
    IdentifierRef addIdentifier(std::string_view name);
    IdentifierRef addIdentifier(std::string_view name, uint32_t hash);
    IdentifierRef addIdentifierOwned(std::string_view name);
    IdentifierRef addIdentifierOwned(std::string_view name, uint32_t hash);

    const Identifier& get(IdentifierRef idRef) const;

    IdentifierRef       predefined(PredefinedName name) const { return predefined_[static_cast<size_t>(name)]; }
    IdentifierRef       runtimeFunction(RuntimeFunctionKind kind) const { return runtimeFunctions_[static_cast<size_t>(kind)]; }
    RuntimeFunctionKind runtimeFunctionKind(IdentifierRef idRef) const;

private:
    IdentifierRef addIdentifierInternal(std::string_view name, uint32_t hash, bool copyName);

    static constexpr uint32_t INTERN_STRIPE_BITS  = 4;
    static constexpr uint32_t INTERN_STRIPE_COUNT = 1u << INTERN_STRIPE_BITS;

    // Open-addressed and append-only. A slot packs the name hash with the reference plus one in
    // a single word, so a reader that sees a slot sees all of it. Readers probe it without a
    // lock; writers fill it under the stripe mutex once the identifier is stored.
    struct InternTable
    {
        std::unique_ptr<std::atomic<uint64_t>[]> slots;

        uint32_t capacity = 0; // power of two
        uint32_t size     = 0; // writer-only
    };

    // Cache-line isolation keeps writers on different stripes independent.
    // Retain every table generation for readers still probing an older table.
    struct alignas(64) InternStripe
    {
        std::atomic<InternTable*>                 table = nullptr;
        std::vector<std::unique_ptr<InternTable>> tables;

        std::mutex mutex; // writers only
    };

    struct Shard
    {
        PagedStore store{PagedStore::K_DEFAULT_PAGE_SIZE, PagedStore::ReverseLookup::Disabled};
        PagedStore stringStore{PagedStore::K_DEFAULT_PAGE_SIZE, PagedStore::ReverseLookup::Disabled};

        std::array<InternStripe, INTERN_STRIPE_COUNT> internStripes;

        mutable std::mutex storeMutex;
    };

    static constexpr uint32_t SHARD_BITS  = 3;
    static constexpr uint32_t SHARD_COUNT = 1u << SHARD_BITS;
    static constexpr uint32_t LOCAL_BITS  = 32 - SHARD_BITS;
    static constexpr uint32_t LOCAL_MASK  = (1u << LOCAL_BITS) - 1;

    Shard shards_[SHARD_COUNT];

    IdentifierRef   findInterned(const InternTable* table, std::string_view name, uint32_t hash) const noexcept;
    static void     publishInterned(InternStripe& stripe, IdentifierRef idRef, uint32_t hash);
    static uint32_t internSlot(uint32_t hash, uint32_t capacity) noexcept;

    std::array<IdentifierRef, static_cast<size_t>(PredefinedName::Count)>      predefined_       = {};
    std::array<IdentifierRef, static_cast<size_t>(RuntimeFunctionKind::Count)> runtimeFunctions_ = {};
};

SWC_END_NAMESPACE();
