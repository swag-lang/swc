#pragma once
#include "Compiler/Sema/Symbol/SymbolMap.h"
#include "Support/Core/Flags.h"
#include "Support/Core/RefTypes.h"
#include "Support/Core/Result.h"
#include "Support/Core/SmallVector.h"

SWC_BEGIN_NAMESPACE();

class SymbolStruct;
class SymbolEnum;
class SymbolInterface;
class Sema;
class TaskContext;
struct CastFailure;

enum class SymbolImplFlagsE : uint8_t
{
    Zero                        = 0,
    ForStruct                   = 1 << 0,
    ForEnum                     = 1 << 1,
    ForInterface                = 1 << 2,
    InterfaceConstraintsValid   = 1 << 3,
    PendingRegistrationResolved = 1 << 7,
};
using SymbolImplFlags = EnumFlags<SymbolImplFlagsE>;

class SymbolImpl : public SymbolMapT<SymbolKind::Impl, SymbolImplFlagsE>
{
public:
    static constexpr auto K = SymbolKind::Impl;

    explicit SymbolImpl(const AstNode* decl, TokenRef tokRef, IdentifierRef idRef, const SymbolFlags& flags) :
        SymbolMapT(decl, tokRef, idRef, flags)
    {
    }

    bool isForStruct() const noexcept { return hasExtraFlag(SymbolImplFlagsE::ForStruct); }
    bool isForEnum() const noexcept { return hasExtraFlag(SymbolImplFlagsE::ForEnum); }
    bool isForInterface() const noexcept { return hasExtraFlag(SymbolImplFlagsE::ForInterface); }

    bool          isPendingRegistrationResolved() const noexcept { return hasExtraFlag(SymbolImplFlagsE::PendingRegistrationResolved); }
    void          setPendingRegistrationResolved() noexcept { addExtraFlag(SymbolImplFlagsE::PendingRegistrationResolved); }
    IdentifierRef pendingRegistrationTargetIdRef() const noexcept { return pendingRegistrationTargetIdRef_; }
    void          setPendingRegistrationTargetIdRef(IdentifierRef idRef) noexcept { pendingRegistrationTargetIdRef_ = idRef; }

    // Declarations a mixin expands in the impl are registered by jobs of their own, which can start
    // after the impl completes. A lookup that needs every member waits for this count.
    bool hasPendingMemberDeclarations() const noexcept { return pendingMemberDeclarations_.load(std::memory_order_acquire) != 0; }
    void beginMemberDeclaration() const noexcept { pendingMemberDeclarations_.fetch_add(1, std::memory_order_relaxed); }
    bool endMemberDeclaration() const noexcept { return pendingMemberDeclarations_.fetch_sub(1, std::memory_order_acq_rel) == 1; }

    AstNodeRef genericBlockRef() const noexcept { return genericBlockRef_; }
    void       setGenericBlockRef(AstNodeRef nodeRef) noexcept { genericBlockRef_ = nodeRef; }

    SymbolStruct*    symStruct() const;
    void             setSymStruct(SymbolStruct* sym);
    SymbolEnum*      symEnum() const;
    void             setSymEnum(SymbolEnum* sym);
    TypeRef          ownerTypeRef() const;
    const SymbolMap* targetSymbolMap() const;

    SymbolInterface* symInterface() const noexcept { return interfaceSym_; }
    void             setSymInterface(SymbolInterface* sym) noexcept { interfaceSym_ = sym; }

    void                  addFunction(const TaskContext& ctx, SymbolFunction* sym);
    const SymbolFunction* findFunction(IdentifierRef functionIdRef) const;
    const SymbolFunction* findFunctionForInterfaceMethod(const TaskContext& ctx, const SymbolFunction& interfaceMethod) const;
    const SymbolFunction* resolveInterfaceMethodTarget(const TaskContext& ctx, const SymbolFunction& interfaceMethod) const;

    SmallVector<SymbolFunction*, 8> specOps() const;

    Result ensureInterfaceMethodTable(Sema& sema, ConstantRef& outRef) const;
    Result validateInterfaceConstraints(Sema& sema, CastFailure& failure) const;

private:
    std::vector<SymbolFunction*> specOps_;

    mutable std::shared_mutex     interfaceMethodTableMutex_;
    mutable ConstantRef           interfaceMethodTableRef_          = ConstantRef::invalid();
    mutable std::atomic<uint32_t> interfaceMethodTablePublishedRef_ = ConstantRef::invalid().get();

    mutable std::atomic<bool> missingMethodReported_ = false;

    mutable std::atomic<uint32_t> pendingMemberDeclarations_ = 0;

    union
    {
        SymbolStruct* ownerStruct_ = nullptr;
        SymbolEnum*   ownerEnum_;
    };

    SymbolInterface* interfaceSym_ = nullptr;

    IdentifierRef pendingRegistrationTargetIdRef_ = IdentifierRef::invalid();

    AstNodeRef genericBlockRef_ = AstNodeRef::invalid();
};

SWC_END_NAMESPACE();
