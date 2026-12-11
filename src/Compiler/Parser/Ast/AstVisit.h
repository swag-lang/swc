#pragma once
#include "Compiler/Parser/Ast/AstNode.h"
#include "Support/Core/RefTypes.h"
#include "Support/Core/Result.h"
#include "Support/Core/SmallVector.h"

SWC_BEGIN_NAMESPACE();

class Ast;
struct AstNode;

enum class AstVisitResult
{
    Continue,
    Pause,
    Error,
    Stop,
};

enum class AstVisitMode : uint8_t
{
    Default,
    ResolveBeforeCallbacks,
};

class AstVisit
{
public:
    void start(Ast& ast, AstNodeRef root);
    void restartCurrentNode(AstNodeRef nodeRef);
    void setMode(AstVisitMode mode) { mode_ = mode; }
    void setNodeRefResolver(const std::function<AstNodeRef(AstNodeRef)>& resolver) { nodeRefResolver_ = resolver; }

    void setPreNodeVisitor(const std::function<Result(AstNode&)>& visitor) { preNodeVisitor_ = visitor; }
    void setPostNodeVisitor(const std::function<Result(AstNode&)>& visitor) { postNodeVisitor_ = visitor; }
    void setPreChildVisitor(const std::function<Result(AstNode&, AstNodeRef&)>& visitor) { preChildVisitor_ = visitor; }
    void setPostChildVisitor(const std::function<Result(AstNode&, AstNodeRef&)>& visitor) { postChildVisitor_ = visitor; }

    AstVisitResult step(const TaskContext& ctx);

    AstNode*       parentNode(size_t up = 0) { return parentNodeInternal(up); }
    const AstNode* parentNode(size_t up = 0) const { return parentNodeInternal(up); }
    AstNodeRef     parentNodeRef(size_t up = 0) const { return parentNodeRefInternal(up); }

    AstNode*       currentNode() { return stack_.back().node; }
    const AstNode* currentNode() const { return stack_.back().node; }
    AstNodeRef     currentNodeRef() const { return stack_.back().nodeRef; }
    bool           hasCurrentNode() const { return !stack_.empty(); }
    bool           enteringState() const { return stack_.back().firstPass; }

    // The view remains valid only until traversal advances or the current node restarts.
    std::span<const AstNodeRef> currentChildren() const { return children_.span().subspan(stack_.back().firstChildIx, stack_.back().numChildren); }

    uint32_t preChildIndex() const
    {
        const Frame& frame = stack_.back();
        SWC_ASSERT(frame.stage == Frame::Stage::Children && !frame.pendingPostChild && frame.nextChildIx < frame.numChildren);

        return frame.nextChildIx;
    }

    AstNodeRef root() const { return rootRef_; }
    const Ast& ast() const { return *(ast_); }
    Ast&       ast() { return *(ast_); }

#if SWC_HAS_VISIT_DEBUG_INFO
    const SourceFile* dbgSrcFile = nullptr;
    const AstNode*    dbgNode    = nullptr;
    const Token*      dbgTok     = nullptr;
    std::string_view  dbgTokView;
    TokenRef          dbgTokRef = TokenRef::invalid();
    SourceCodeRange   dbgLoc;
#endif

private:
    struct Frame
    {
        explicit Frame(AstNodeRef ref) :
            nodeRef(ref)
        {
        }

        enum class Stage : uint8_t
        {
            Pre,
            Children,
            Post
        };

        AstNode* node = nullptr;

        uint32_t nextChildIx  = 0; // index within this frame's child range
        uint32_t firstChildIx = 0; // offset into AstVisit::children_
        uint32_t numChildren  = 0; // number of children in that range

        AstNodeRef nodeRef;
        Stage      stage = Stage::Pre;

        enum class CallState : uint8_t
        {
            NotCalled,
            Paused,
            Done
        };

        CallState preNodeState   = CallState::NotCalled;
        CallState postNodeState  = CallState::NotCalled;
        CallState preChildState  = CallState::NotCalled;
        CallState postChildState = CallState::NotCalled;

        bool pendingPostChild = false;
        bool firstPass        = true;
    };

#if !SWC_HAS_REF_DEBUG_INFO
    static_assert(sizeof(void*) != 8 || sizeof(Frame) == 32);
#endif

    Ast*       ast_     = nullptr;
    AstNodeRef rootRef_ = AstNodeRef::invalid();
#if SWC_HAS_VISIT_DEBUG_INFO
    SourceCodeRef dbgCodeRef_      = SourceCodeRef::invalid();
    bool          dbgCodeRefKnown_ = false;
#endif

    std::function<Result(AstNode&)>              preNodeVisitor_;
    std::function<Result(AstNode&)>              postNodeVisitor_;
    std::function<Result(AstNode&, AstNodeRef&)> preChildVisitor_;
    std::function<Result(AstNode&, AstNodeRef&)> postChildVisitor_;

    AstVisitMode mode_ = AstVisitMode::Default;

    std::function<AstNodeRef(AstNodeRef)> nodeRefResolver_;

    SmallVector<Frame, 64>  stack_;
    SmallVector<AstNodeRef> children_;

    AstVisitResult stepPreStage(Frame& frame);
    AstVisitResult stepChildrenStage(Frame& frame);
    AstVisitResult stepPostStage(Frame& frame);
    void           collectChildren(Frame& frame);
    AstNode*       parentNodeInternal(size_t up) const;
    AstNodeRef     parentNodeRefInternal(size_t up) const;
};

SWC_END_NAMESPACE();
