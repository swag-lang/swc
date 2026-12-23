#pragma once
#include "Support/Core/Flags.h"
#include "Support/Core/RefTypes.h"
#include "Support/Core/SmallVector.h"

SWC_BEGIN_NAMESPACE()
class Symbol;
class SymbolFunction;
class Sema;
class ConstantValue;
class TypeInfo;
struct AstNode;

enum class SemaNodeViewPartE
{
    Zero     = 0,
    Node     = 1 << 0,
    Type     = 1 << 1,
    Constant = 1 << 2,
    Symbol   = 1 << 3,
    All      = Node | Type | Constant | Symbol,
};
using SemaNodeViewPart = EnumFlags<SemaNodeViewPartE>;

enum class SemaNodeViewResolveE : uint8_t
{
    Resolved,
    Stored,
};

struct SemaNodeView
{
    SemaNodeView(Sema& sema, AstNodeRef ref, SemaNodeViewPart part = SemaNodeViewPartE::All, SemaNodeViewResolveE mode = SemaNodeViewResolveE::Resolved);
    void compute(Sema& sema, AstNodeRef ref, SemaNodeViewPart part = SemaNodeViewPartE::All, SemaNodeViewResolveE mode = SemaNodeViewResolveE::Resolved);
    void computeInner(Sema& sema, AstNodeRef ref, SemaNodeViewPart part, SemaNodeViewResolveE mode);
    void recompute(Sema& sema, SemaNodeViewPart part = SemaNodeViewPartE::All);

    void            getSymbols(SmallVector<Symbol*>& symbols) const;
    Symbol*         singleSymbol() const;
    SymbolFunction* singleFunction() const;

    // A singleton span borrows this view's storage; keep the view alive while using it.
    std::span<Symbol* const> symbols() const&;
    std::span<Symbol* const> symbols() const&& = delete;

    const AstNode*  node() const;
    const AstNode*& node();

    const ConstantValue*  cst() const;
    const ConstantValue*& cst();

    const TypeInfo*  type() const;
    const TypeInfo*& type();

    Symbol*                  sym() const;
    Symbol*&                 sym();
    std::span<Symbol* const> symList() const;
    std::span<Symbol*>&      symList();

    AstNodeRef  nodeRef() const;
    AstNodeRef& nodeRef();

    ConstantRef  cstRef() const;
    ConstantRef& cstRef();

    TypeRef  typeRef() const;
    TypeRef& typeRef();

    bool hasType() const;
    bool hasConstant() const;
    bool hasSymbol() const;
    bool hasSymbolList() const;

private:
    void assignSymbolList(std::span<Symbol*> symbols);
    bool loadResolvedSymbols(const Sema& sema, AstNodeRef targetRef, SemaNodeViewResolveE resolveMode);

    // Construction always calls computeInner, which initializes every field before resolution.
    // Primitive defaults would duplicate that initialization.
    const AstNode*       node_;
    const ConstantValue* cst_;
    const TypeInfo*      type_;

    Symbol*            sym_;
    std::span<Symbol*> symList_ = {};
    bool               hasSymbol_;
    bool               hasSymList_;

    AstNodeRef  queryNodeRef_ = AstNodeRef::invalid();
    AstNodeRef  nodeRef_      = AstNodeRef::invalid();
    ConstantRef cstRef_       = ConstantRef::invalid();
    TypeRef     typeRef_      = TypeRef::invalid();

    SemaNodeViewPart     computedPart_ = SemaNodeViewPartE::Zero;
    SemaNodeViewResolveE mode_;
};

// The named shortcuts of a class that resolves node views through its own 'view' and 'curView'.
template<typename SELF>
class SemaNodeViewShortcuts
{
public:
    SemaNodeView viewZero(AstNodeRef nodeRef) { return self().view(nodeRef, SemaNodeViewPartE::Zero); }
    SemaNodeView viewNode(AstNodeRef nodeRef) { return self().view(nodeRef, SemaNodeViewPartE::Node); }
    SemaNodeView viewType(AstNodeRef nodeRef) { return self().view(nodeRef, SemaNodeViewPartE::Type); }
    SemaNodeView viewConstant(AstNodeRef nodeRef) { return self().view(nodeRef, SemaNodeViewPartE::Constant); }
    SemaNodeView viewSymbol(AstNodeRef nodeRef) { return self().view(nodeRef, SemaNodeViewPartE::Symbol); }
    SemaNodeView viewTypeConstant(AstNodeRef nodeRef) { return self().view(nodeRef, SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant); }
    SemaNodeView viewTypeSymbol(AstNodeRef nodeRef) { return self().view(nodeRef, SemaNodeViewPartE::Type | SemaNodeViewPartE::Symbol); }
    SemaNodeView viewNodeType(AstNodeRef nodeRef) { return self().view(nodeRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type); }
    SemaNodeView viewNodeTypeConstant(AstNodeRef nodeRef) { return self().view(nodeRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant); }
    SemaNodeView viewNodeTypeSymbol(AstNodeRef nodeRef) { return self().view(nodeRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Symbol); }
    SemaNodeView viewNodeTypeConstantSymbol(AstNodeRef nodeRef) { return self().view(nodeRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant | SemaNodeViewPartE::Symbol); }
    SemaNodeView viewNodeSymbolList(AstNodeRef nodeRef) { return self().view(nodeRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Symbol); }

    SemaNodeView curViewType() { return self().curView(SemaNodeViewPartE::Type); }
    SemaNodeView curViewConstant() { return self().curView(SemaNodeViewPartE::Constant); }
    SemaNodeView curViewSymbol() { return self().curView(SemaNodeViewPartE::Symbol); }
    SemaNodeView curViewNodeTypeConstant() { return self().curView(SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant); }

private:
    SELF& self() { return static_cast<SELF&>(*this); }
};

SWC_END_NAMESPACE();
