#pragma once
#include "Compiler/Lexer/SourceView.h"
#include "Compiler/Parser/Ast/AstNode.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Support/Core/Flags.h"
#include "Support/Core/PagedStore.h"
#include "Support/Core/PointerSet.h"
#include "Support/Core/RefTypes.h"
#include "Support/Report/Assert.h"
#include "Support/Thread/ThreadIndex.h"

SWC_BEGIN_NAMESPACE();

class SourceView;
class Verify;

class Ast
{
public:
    class NodeSpanView
    {
    public:
        NodeSpanView() = default;

        uint32_t size() const { return first_.total; }
        bool     empty() const { return !first_.total; }

        const AstNodeRef& operator[](size_t index) const;

        // Walks the references in order, one continuation chunk after the other.
        class Iterator
        {
        public:
            explicit Iterator(const PagedStore::SpanView::ChunkIterator& chunk) :
                chunk_(chunk)
            {
            }

            bool              operator==(std::default_sentinel_t end) const { return chunk_ == end; }
            const AstNodeRef& operator*() const { return static_cast<const AstNodeRef*>(chunk_->ptr)[index_]; }

            Iterator& operator++()
            {
                if (++index_ == chunk_->count)
                {
                    ++chunk_;
                    index_ = 0;
                }
                return *this;
            }

        private:
            PagedStore::SpanView::ChunkIterator chunk_;
            uint32_t                            index_ = 0;
        };

        Iterator                begin() const { return Iterator(first_); }
        std::default_sentinel_t end() const { return {}; }

    private:
        friend class Ast;
        explicit NodeSpanView(PagedStore::SpanView::ChunkIterator first) :
            first_(first)
        {
        }

        PagedStore::SpanView::ChunkIterator first_;
    };
    static_assert(sizeof(NodeSpanView) <= sizeof(SmallVector<AstNodeRef>));

    static constexpr const AstNodeIdInfo& nodeIdInfos(AstNodeId id) { return AST_NODE_ID_INFOS[static_cast<size_t>(id)]; }
    static constexpr std::string_view     nodeIdName(AstNodeId id) { return nodeIdInfos(id).name; }
    static SourceView*                    setThreadSourceViewOverride(SourceView* srcView)
    {
        SourceView* const previous = threadSourceViewOverride_;
        threadSourceViewOverride_  = srcView;
        return previous;
    }

    AstNodeRef        root() const { return root_; }
    void              setRoot(AstNodeRef root) { root_ = root; }
    bool              hasSourceView() const { return threadSourceViewOverride_ != nullptr || srcView_ != nullptr; }
    SourceView&       srcView() { return *(threadSourceViewOverride_ ? threadSourceViewOverride_ : srcView_); }
    const SourceView& srcView() const { return *(threadSourceViewOverride_ ? threadSourceViewOverride_ : srcView_); }
    // Clones borrow token locations through the thread override; storage ownership stays here.
    const SourceFile* sourceFile() const { return srcView_ ? srcView_->file() : nullptr; }
    void              setSourceView(SourceView& srcView) { srcView_ = &srcView; }
    std::mutex&       generatedParseMutex() { return generatedParseMutex_; }
    void              captureParsedNodeBoundary();
    bool              isAdditionalNode(AstNodeRef nodeRef) const;

    // Resolving a node handle is the single most executed operation of the semantic passes, so it
    // stays inline: the shard is a shift, the page and offset are a shift and a mask inside the
    // store, and what is left is two pointer reads.
    AstNode& node(AstNodeRef nodeRef)
    {
        SWC_ASSERT(nodeRef.isValid());
        const uint32_t g = nodeRef.get();
        return *shards_[refShard(g)].store.ptr<AstNode>(refLocal(g));
    }

    const AstNode& node(AstNodeRef nodeRef) const
    {
        SWC_ASSERT(nodeRef.isValid());
        const uint32_t g = nodeRef.get();
        return *shards_[refShard(g)].store.ptr<AstNode>(refLocal(g));
    }

    bool hasNode(AstNodeRef nodeRef) const;
    bool hasSpan(SpanRef spanRef) const;
    void appendNodes(SmallVector<AstNodeRef>& out, SpanRef spanRef) const;

    // The children of a node, in source order.
    SmallVector<AstNodeRef> childrenOf(const AstNode& node) const;
    SmallVector<AstNodeRef> childrenOf(AstNodeRef nodeRef) const { return childrenOf(node(nodeRef)); }

    // Non-owning chunks let a sequential walk decode each span header only once.
    PagedStore::SpanView nodeSpan(SpanRef spanRef) const
    {
        if (spanRef.isInvalid())
            return {};
        const uint32_t globalRef = spanRef.get();
        return shards_[refShard(globalRef)].store.span<AstNodeRef>(refLocal(globalRef));
    }

    // Borrow the references of a list without copying it, to walk it or for sparse indexed queries:
    // indexing walks continuation chunks each time.
    NodeSpanView nodeRefs(SpanRef spanRef) const;

    size_t                spanSize(SpanRef spanRef) const;
    AstNodeRef            nthNode(SpanRef spanRef, size_t index) const;
    AstNodeRef            oneNode(SpanRef spanRef) const;
    std::optional<size_t> findNodeIndex(SpanRef spanRef, AstNodeRef nodeRef) const;
    void                  appendTokens(SmallVector<TokenRef>& out, SpanRef spanRef) const;
    template<AstNodeId ID>
    AstTypeOf<ID>::type* node(AstNodeRef nodeRef)
    {
        SWC_ASSERT(nodeRef.isValid());
        using NodeType = AstTypeOf<ID>::type;
        return &node(nodeRef).cast<NodeType>();
    }

    template<AstNodeId ID>
    const AstTypeOf<ID>::type* node(AstNodeRef nodeRef) const
    {
        SWC_ASSERT(nodeRef.isValid());
        using NodeType = AstTypeOf<ID>::type;
        return &node(nodeRef).cast<NodeType>();
    }

    template<typename T>
    SpanRef pushSpan(const std::span<T>& s)
    {
        const uint32_t shard = chooseShard();
        SpanRef        local;

        {
            std::unique_lock lock(shards_[shard].mutex);
            local = shards_[shard].store.pushSpan(s);
        }

        return SpanRef(packRef(shard, local.get()));
    }

    template<AstNodeId ID>
    auto makeNode(TokenRef tokRef)
    {
        using NodeType                  = AstTypeOf<ID>::type;
        const SourceView& activeSrcView = srcView();

        const uint32_t            shard = chooseShard();
        std::pair<Ref, NodeType*> local;
        AstNodeRef                globalRef;

        {
            std::unique_lock lock(shards_[shard].mutex);
            local = shards_[shard].store.emplaceUninit<NodeType>();

            const uint32_t localByteRef = local.first;
            globalRef                   = AstNodeRef{packRef(shard, localByteRef)};
            ::new (local.second) NodeType{};
            local.second->setCodeRef(SourceCodeRef(activeSrcView.ref(), tokRef));
        }

        std::pair<AstNodeRef, NodeType*> value{globalRef, local.second};
#if SWC_HAS_REF_DEBUG_INFO
        value.first.dbgPtr     = value.second;
        value.second->dbgMyRef = value.first;
#endif
        return value;
    }

    AstNodeRef findNodeRef(const AstNode* node) const;
    AstNodeRef tryFindNodeRef(const AstNode* node) const;
    AstNodeRef reachableNodeRef(const AstNode* node) const;
    bool       collectReachableNodePath(SmallVector<AstNodeRef>& outPath, AstNodeRef targetRef) const;
    // The module api export is the one pass that asks thousands of reachable-node questions
    // per file. Once it has run the index only holds memory; a later caller rebuilds it.
    void releaseReachableNodeIndex() const;

    enum class VisitResult
    {
        Continue,
        Skip,
        Stop,
    };

    // Visits each node before its children, in source order. Returns false when the visitor stops
    // the walk or when more than 'budget' nodes would be visited: the rest was not looked at.
    template<typename T>
    static bool visit(const Ast& ast, AstNodeRef root, const T& f, uint32_t budget = UINT32_MAX)
    {
        SmallVector<AstNodeRef> stack;
        if (root.isValid())
            stack.push_back(root);

        while (!stack.empty())
        {
            if (!budget--)
                return false;

            const AstNodeRef nodeRef = stack.back();
            stack.pop_back();

            const AstNode&    node = ast.node(nodeRef);
            const VisitResult res  = f(nodeRef, node);
            if (res == VisitResult::Stop)
                return false;
            if (res == VisitResult::Skip)
                continue;

            // Collectors append without touching pending siblings. Reverse only the new
            // suffix so the LIFO walk still visits children in their declaration order.
            const size_t firstChild = stack.size();
            node.collectChildrenFromAst(stack, ast);
            std::reverse(stack.begin() + firstChild, stack.end());
        }

        return true;
    }

    static constexpr uint32_t SHARD_BITS  = 3;
    static constexpr uint32_t SHARD_COUNT = 1u << SHARD_BITS;
    static constexpr uint32_t LOCAL_BITS  = 32u - SHARD_BITS;
    static constexpr uint32_t LOCAL_MASK  = (1u << LOCAL_BITS) - 1u;

    static uint32_t packRef(uint32_t shard, uint32_t localIndex)
    {
        SWC_ASSERT(localIndex < LOCAL_MASK);
        return (shard << LOCAL_BITS) | (localIndex & LOCAL_MASK);
    }

    static uint32_t refShard(uint32_t globalRef) { return globalRef >> LOCAL_BITS; }
    static uint32_t refLocal(uint32_t globalRef) { return globalRef & LOCAL_MASK; }

private:
    static uint32_t chooseShard() { return ThreadIndex::current() % SHARD_COUNT; }

    template<typename T>
    void appendSpan(SmallVector<T>& out, SpanRef spanRef) const;

    struct Shard
    {
        PagedStore                store;
        mutable std::shared_mutex mutex;
    };

    // One traversal answers the thousands of per-symbol lookups and root-to-declaration path
    // queries the module api export and documentation collector make against the same file. The
    // watermarks record each shard's allocation size at build time, so an index built before
    // later nodes were parsed into this Ast is rebuilt instead of answering for a stale tree.
    struct ReachableNodeIndex
    {
        struct Entry
        {
            AstNodeRef nodeRef   = AstNodeRef::invalid();
            AstNodeRef parentRef = AstNodeRef::invalid();
        };

        // Keyed by node address. Only looked up, so one flat table holds every node of the
        // tree instead of a map node each.
        FlatKeyMap<Entry, uintptr_t> entries;
        uint32_t                     watermarks[SHARD_COUNT] = {};

        const Entry* find(const AstNode* node) const { return entries.find(reinterpret_cast<uintptr_t>(node)); }
    };

    void buildReachableNodeIndex() const;
    bool collectReachableNodePathFromIndex(const ReachableNodeIndex& index, SmallVector<AstNodeRef>& outPath, AstNodeRef targetRef) const;
    bool isReachableNodeIndexCurrent(const ReachableNodeIndex& index) const;

    Shard                                       shards_[SHARD_COUNT];
    SourceView*                                 srcView_ = nullptr;
    AstNodeRef                                  root_    = AstNodeRef::invalid();
    std::mutex                                  generatedParseMutex_;
    mutable std::shared_mutex                   reachableNodeIndexMutex_;
    mutable std::unique_ptr<ReachableNodeIndex> reachableNodeIndex_;
    uint32_t                                    parsedNodeBoundaryByShard_[SHARD_COUNT] = {};
    bool                                        hasParsedNodeBoundary_                  = false;
    inline static thread_local SourceView*      threadSourceViewOverride_               = nullptr;
};

SWC_END_NAMESPACE();
