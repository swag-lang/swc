#pragma once
#include "Compiler/Sema/Symbol/Symbol.h"
#include "Support/Core/DataSegment.h"
#include "Support/Core/Flags.h"
#include "Support/Core/RefTypes.h"

SWC_BEGIN_NAMESPACE();

class SymbolFunction;

enum class SymbolVariableFlagsE : uint16_t
{
    Zero                    = 0,
    Let                     = 1 << 0,
    Initialized             = 1 << 1,
    DefaultInitElided       = 1 << 2,
    Parameter               = 1 << 3,
    CodeGenLocalStack       = 1 << 4,
    FunctionLocal           = 1 << 5,
    RetVal                  = 1 << 6,
    NeedsAddressableStorage = 1 << 7,
    CallerLocationDefault   = 1 << 8,
    NeedsDefiniteInit       = 1 << 9,
    RuntimeStorage          = 1 << 10,
    ClosureCaptureByRef     = 1 << 11,
    GlobalStorage           = 1 << 12,
    FwdCopy                 = 1 << 13, // copy variant of a '#fwd' parameter: requires a copyable type at match time
    ClosureCapture          = 1 << 14,
    LateInit                = 1 << 15, // 'late' field: non-null type, null storage until first assignment
};
using SymbolVariableFlags = EnumFlags<SymbolVariableFlagsE>;

class SymbolVariable : public SymbolT<SymbolKind::Variable, SymbolVariableFlagsE>
{
public:
    static constexpr auto     K                         = SymbolKind::Variable;
    static constexpr uint32_t K_INVALID_PARAMETER_INDEX = 0xFFFFFFFFu;

    explicit SymbolVariable(const AstNode* decl, TokenRef tokRef, IdentifierRef idRef, const SymbolFlags& flags) :
        SymbolT(decl, tokRef, idRef, flags)
    {
    }

    uint32_t offset() const { return offset_; }
    void     setOffset(uint32_t offset) { offset_ = offset; }

    uint32_t parameterIndex() const { return parameterIndex_; }
    bool     hasParameterIndex() const { return parameterIndex_ != K_INVALID_PARAMETER_INDEX; }
    void     setParameterIndex(uint32_t index) { parameterIndex_ = index; }

    ConstantRef cstRef() const { return cstRef_; }
    void        setCstRef(ConstantRef ref) { cstRef_ = ref; }
    ConstantRef defaultValueRef() const { return defaultValueRef_; }
    void        setDefaultValueRef(ConstantRef ref) { defaultValueRef_ = ref; }

    uint32_t codeGenLocalSize() const { return codeGenLocalSize_; }
    void     setCodeGenLocalSize(uint32_t size) { codeGenLocalSize_ = size; }
    uint32_t debugStackSlotOffset() const { return debugStackSlotOffset_; }
    void     setDebugStackSlotOffset(uint32_t offset) { debugStackSlotOffset_ = offset; }
    uint32_t debugStackSlotSize() const { return debugStackSlotSize_; }
    void     setDebugStackSlotSize(uint32_t size) { debugStackSlotSize_ = size; }

    bool isClosureCapture() const noexcept { return hasExtraFlag(SymbolVariableFlagsE::ClosureCapture); }

    // A parameter, a function local or a closure capture: storage a function frame owns.
    bool isFrameVariable() const noexcept { return hasExtraFlag(SymbolVariableFlagsE::Parameter) || hasExtraFlag(SymbolVariableFlagsE::FunctionLocal) || isClosureCapture(); }

    SymbolVariable* closureCapturedSource() const noexcept { return cold() ? cold()->closureCapturedSource : nullptr; }
    void            setClosureCapturedSource(TaskContext& ctx, SymbolVariable* source) noexcept;
    uint32_t        closureCaptureOffset() const noexcept { return cold() ? cold()->closureCaptureOffset : 0; }
    void            setClosureCaptureOffset(TaskContext& ctx, uint32_t offset) noexcept { ensureCold(ctx).closureCaptureOffset = offset; }
    bool            closureCaptureByRef() const noexcept { return hasExtraFlag(SymbolVariableFlagsE::ClosureCaptureByRef); }
    void            setClosureCaptureByRef(bool value) noexcept;

    bool hasGlobalStorage() const { return hasExtraFlag(SymbolVariableFlagsE::GlobalStorage); }

    // A use that binds the variable's address: '&x', a reference parameter, a by-address
    // receiver, an intrinsic operand. A global's address then exists outside its direct accesses.
    bool markAddressableIfLocalOrParameter()
    {
        if (hasGlobalStorage())
            markGlobalAddressEscapes();
        return markLocalStorageAddressable();
    }

    // An assignment writes the variable where it lives. A local still needs a home for that, but
    // a global's address does not escape through it.
    bool markLocalStorageAddressable()
    {
        if (hasExtraFlag(SymbolVariableFlagsE::Parameter) || hasExtraFlag(SymbolVariableFlagsE::FunctionLocal))
        {
            addExtraFlag(SymbolVariableFlagsE::NeedsAddressableStorage);
            return true;
        }

        return false;
    }

    void markGlobalAddressEscapes() noexcept { setState(StateE::GlobalAddressEscapes, std::memory_order_relaxed); }
    // Final once the module's semantic analysis is complete.
    bool globalAddressEscapes() const noexcept { return hasState(StateE::GlobalAddressEscapes, std::memory_order_relaxed); }

    // Set by every name that resolves to the variable, read when its function is complete to
    // report a local, a parameter, or a capture that nothing refers to.
    void markReferenced() const noexcept { setState(StateE::Referenced, std::memory_order_relaxed); }
    bool isReferenced() const noexcept { return hasState(StateE::Referenced, std::memory_order_relaxed); }

    // Set on a parameter before the first inline payload that binds it is published: only then
    // can a reference to it find a binding in an inline payload of its visit path.
    void markInlineBound() const noexcept { setState(StateE::InlineBound, std::memory_order_release); }
    bool isInlineBound() const noexcept { return hasState(StateE::InlineBound, std::memory_order_acquire); }

    // A '?' parameter: it holds a hidden name for the symbol tables, and no name anywhere else.
    bool isUnnamed() const noexcept { return hasState(StateE::Unnamed, std::memory_order_relaxed); }
    void setUnnamed() noexcept { setState(StateE::Unnamed, std::memory_order_relaxed); }

    // Lowered expressions can own a local slot without introducing a source variable.
    bool isCompilerTemporary() const noexcept { return hasState(StateE::CompilerTemporary, std::memory_order_relaxed); }
    void markCompilerTemporary() noexcept { setState(StateE::CompilerTemporary, std::memory_order_relaxed); }

    // The unused check covers inline locals named in caller code or through call-site
    // aliases. callerNameRef records #code aliases and opVisit iterator names.
    bool          isInlineExpansion() const noexcept { return hasState(StateE::InlineExpansion, std::memory_order_relaxed); }
    void          setInlineExpansion() noexcept { setState(StateE::InlineExpansion, std::memory_order_relaxed); }
    SourceCodeRef callerNameRef() const noexcept { return cold() ? cold()->callerNameRef : SourceCodeRef{}; }
    void          setCallerNameRef(TaskContext& ctx, const SourceCodeRef& ref) noexcept { ensureCold(ctx).callerNameRef = ref; }

    bool            isDeclaredGlobal() const noexcept { return hasState(StateE::DeclaredGlobal, std::memory_order_relaxed); }
    void            setDeclaredGlobal(bool value) noexcept { assignState(StateE::DeclaredGlobal, value); }
    bool            isDeclaredThreadLocal() const noexcept { return hasState(StateE::DeclaredThreadLocal, std::memory_order_relaxed); }
    void            setDeclaredThreadLocal(bool value) noexcept { assignState(StateE::DeclaredThreadLocal, value); }
    SymbolFunction* globalFunctionInit() const noexcept { return cold() ? cold()->globalFunctionInit : nullptr; }
    void            setGlobalFunctionInit(TaskContext& ctx, SymbolFunction* symbol) noexcept { ensureCold(ctx).globalFunctionInit = symbol; }

    const SymbolFunction* ownerFunction() const noexcept;
    bool                  isFunctionLocalVariable() const noexcept { return ownerFunction() != nullptr; }
    bool                  isFunctionLocalVariable(const SymbolFunction& function) const noexcept { return ownerFunction() == &function; }

    bool                isUsingField() const noexcept;
    const SymbolStruct* usingTargetStruct(const TaskContext& ctx) const;
    const SymbolStruct* usingTargetStruct(const TaskContext& ctx, bool& outIsPointer) const;

    void            setGlobalStorage(DataSegmentKind kind, uint32_t offset);
    DataSegmentKind globalStorageKind() const { return globalStorageKind_; }

    // TLS storage holds the initial value, while each use addresses the calling thread's copy.
    // Materialize that address with a call; it cannot be a link-time constant.
    bool     isThreadLocal() const noexcept { return hasState(StateE::ThreadLocalStorage, std::memory_order_acquire); }
    uint32_t threadLocalSize() const noexcept { return cold() ? cold()->threadLocalSize : 0; }
    uint32_t threadLocalIdOffset() const noexcept { return cold() ? cold()->threadLocalIdOffset : 0; }
    void     setThreadLocalStorage(TaskContext& ctx, uint32_t idOffset, uint32_t size) noexcept
    {
        ColdData& data           = ensureCold(ctx);
        data.threadLocalIdOffset = idOffset;
        data.threadLocalSize     = size;
        setState(StateE::ThreadLocalStorage, std::memory_order_release);
    }

    MemberAccess memberAccess() const noexcept { return memberAccess_; }
    void         setMemberAccess(MemberAccess access) noexcept { memberAccess_ = access; }

    // Readonly preserves read access while restricting writes to the declaring type.
    bool isMemberReadOnly() const noexcept { return hasState(StateE::MemberReadOnly, std::memory_order_relaxed); }
    void setMemberReadOnly(bool value) noexcept { assignState(StateE::MemberReadOnly, value); }

private:
    // State that only globals, closure captures or call-site aliases carry. Installed on first
    // use from the symbol's task arena, so most variables pay one pointer for it.
    struct ColdData
    {
        SymbolFunction* globalFunctionInit    = nullptr;
        SymbolVariable* closureCapturedSource = nullptr;
        uint32_t        closureCaptureOffset  = 0;
        uint32_t        threadLocalIdOffset   = 0;
        uint32_t        threadLocalSize       = 0;
        SourceCodeRef   callerNameRef;
    };

    // One-bit states share one atomic word, so a writer never races a neighbouring flag.
    enum class StateE : uint16_t
    {
        ThreadLocalStorage   = 1 << 0,
        DeclaredGlobal       = 1 << 1,
        DeclaredThreadLocal  = 1 << 2,
        GlobalAddressEscapes = 1 << 3,
        Referenced           = 1 << 4,
        Unnamed              = 1 << 5,
        InlineExpansion      = 1 << 6,
        MemberReadOnly       = 1 << 7,
        InlineBound          = 1 << 8,
        CompilerTemporary    = 1 << 9,
    };

    bool hasState(StateE state, std::memory_order order) const noexcept { return (state_.load(order) & static_cast<uint16_t>(state)) != 0; }
    // Most marks repeat (every reference marks its variable): skip the locked write once set.
    void setState(StateE state, std::memory_order order) const noexcept
    {
        const auto bit = static_cast<uint16_t>(state);
        if (!(state_.load(std::memory_order_relaxed) & bit))
            state_.fetch_or(bit, order);
    }
    void assignState(StateE state, bool value) noexcept
    {
        if (value)
            state_.fetch_or(static_cast<uint16_t>(state), std::memory_order_relaxed);
        else
            state_.fetch_and(static_cast<uint16_t>(~static_cast<uint16_t>(state)), std::memory_order_relaxed);
    }

    const ColdData* cold() const noexcept { return cold_.load(std::memory_order_acquire); }
    ColdData&       ensureCold(TaskContext& ctx) noexcept;

    uint32_t offset_         = 0;
    uint32_t parameterIndex_ = K_INVALID_PARAMETER_INDEX;

    ConstantRef cstRef_          = ConstantRef::invalid();
    ConstantRef defaultValueRef_ = ConstantRef::invalid();

    uint32_t codeGenLocalSize_     = 0;
    uint32_t debugStackSlotOffset_ = 0;
    uint32_t debugStackSlotSize_   = 0;

    DataSegmentKind               globalStorageKind_ = DataSegmentKind::Zero;
    MemberAccess                  memberAccess_      = MemberAccess::Internal;
    mutable std::atomic<uint16_t> state_             = 0;
    std::atomic<ColdData*>        cold_              = nullptr;
};

SWC_END_NAMESPACE();
