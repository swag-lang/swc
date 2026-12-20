#pragma once
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Support/Core/DenseBits.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

// An instruction-level cyclic fixed point updates dense rows in place. Acyclic dataflow and
// the block-level cyclic solver below publish each row once. Keep a dense span when it is small
// and store only nonzero words when live registers are scattered across a larger span.
class MicroLivenessMatrix
{
public:
    struct Word
    {
        uint32_t index;
        uint64_t bits;
    };

    struct Row
    {
        std::span<const uint64_t> words;
        std::span<const Word>     sparseWords;
        uint32_t                  firstWord = 0;

        struct Iterator
        {
            const Row* row;
            uint32_t   offset = 0;

            Word operator*() const { return row->sparseWords.empty() ? Word{row->firstWord + offset, row->words[offset]} : row->sparseWords[offset]; }
            void operator++() { ++offset; }
            bool operator!=(std::default_sentinel_t) const { return offset < row->words.size() + row->sparseWords.size(); }
        };

        Iterator                begin() const { return {this}; }
        std::default_sentinel_t end() const { return {}; }
        bool                    empty() const { return words.empty() && sparseWords.empty(); }
        uint32_t                endWord() const { return sparseWords.empty() ? firstWord + static_cast<uint32_t>(words.size()) : sparseWords.back().index + 1; }

        uint64_t operator[](size_t wordIndex) const
        {
            if (!sparseWords.empty())
            {
                const auto it = std::ranges::lower_bound(sparseWords, wordIndex, {}, &Word::index);
                return it != sparseWords.end() && it->index == wordIndex ? it->bits : 0;
            }

            const size_t local = wordIndex - firstWord;
            return local < words.size() ? words[local] : 0;
        }

        bool contains(uint32_t bitIndex) const { return ((*this)[bitIndex >> 6u] & (1ull << (bitIndex & 63u))) != 0; }

        void copyTo(std::span<uint64_t> destination) const
        {
            if (!sparseWords.empty())
            {
                std::ranges::fill(destination, 0);
                mergeInto(destination);
                return;
            }

            SWC_ASSERT(firstWord + words.size() <= destination.size());
            std::ranges::fill(destination.first(firstWord), 0);
            std::ranges::copy(words, destination.begin() + firstWord);
            std::ranges::fill(destination.subspan(firstWord + words.size()), 0);
        }

        void mergeInto(std::span<uint64_t> destination) const
        {
            SWC_ASSERT(endWord() <= destination.size());
            for (const auto [index, bits] : *this)
                destination[index] |= bits;
        }
    };

    void reset(uint32_t rows, uint32_t words, bool compact, bool clear)
    {
        rowCount_  = rows;
        wordCount_ = words;
        compact_   = compact;
        usedWords_ = 0;
        sparseBits_.clear();
        if (compact_)
        {
            rows_.resize(rows);
            return;
        }

        rows_.clear();
        const size_t count = static_cast<size_t>(rows) * words;
        if (clear || count > bits_.capacity())
            bits_.assign(count, 0);
        else
            bits_.resize(count);
    }

    bool compact() const { return compact_; }

    Row row(uint32_t index) const
    {
        SWC_ASSERT(index < rowCount_);
        if (!compact_)
            return {wordCount_ ? std::span<const uint64_t>{bits_.data() + static_cast<size_t>(index) * wordCount_, wordCount_} : std::span<const uint64_t>{}, {}, 0};

        const RowRange& range = rows_[index];
        if (range.sparse)
            return {{}, std::span<const Word>{sparseBits_}.subspan(range.offset, range.count), range.first};
        return {range.count ? std::span<const uint64_t>{bits_.data() + range.offset, range.count} : std::span<const uint64_t>{}, {}, range.first};
    }

    uint64_t word(uint32_t index, uint32_t wordIndex) const
    {
        SWC_ASSERT(index < rowCount_ && wordIndex < wordCount_);
        if (!compact_)
            return bits_[static_cast<size_t>(index) * wordCount_ + wordIndex];
        return row(index)[wordIndex];
    }

    bool contains(uint32_t index, uint32_t bitIndex) const { return (word(index, bitIndex >> 6u) & (1ull << (bitIndex & 63u))) != 0; }

    std::span<uint64_t> denseRow(uint32_t index)
    {
        SWC_ASSERT(!compact_ && index < rowCount_);
        return wordCount_ ? std::span<uint64_t>{bits_.data() + static_cast<size_t>(index) * wordCount_, wordCount_} : std::span<uint64_t>{};
    }

    // Source words must not alias this matrix. Their global word indices start at firstWord.
    void assignRow(uint32_t index, uint32_t firstWord, std::span<const uint64_t> source)
    {
        SWC_ASSERT(compact_ && index < rowCount_ && firstWord + source.size() <= wordCount_);
        while (!source.empty() && !source.back())
            source = source.first(source.size() - 1);
        while (!source.empty() && !source.front())
        {
            source = source.subspan(1);
            ++firstWord;
        }
        if (source.empty())
            firstWord = 0;

        if (source.size_bytes() > sizeof(Word))
        {
            const size_t nonzeroWords = std::ranges::count_if(source, [](uint64_t word) { return word != 0; });
            if (nonzeroWords * sizeof(Word) < source.size_bytes())
            {
                rows_[index] = {sparseBits_.size(), firstWord, static_cast<uint32_t>(nonzeroWords), true};
                for (uint32_t local = 0; local < source.size(); ++local)
                {
                    if (source[local])
                        sparseBits_.push_back({firstWord + local, source[local]});
                }
                return;
            }
        }

        const size_t end = usedWords_ + source.size();
        if (end > bits_.size())
            bits_.resize(end);
        if (!source.empty())
            std::ranges::copy(source, bits_.begin() + usedWords_);
        rows_[index] = {usedWords_, firstWord, static_cast<uint32_t>(source.size())};
        usedWords_   = end;
    }

    void finishRows()
    {
        if (compact_)
            bits_.resize(usedWords_);
    }

private:
    struct RowRange
    {
        size_t   offset = 0;
        uint32_t first  = 0;
        uint32_t count  = 0;
        bool     sparse = false;
    };

    std::vector<uint64_t> bits_;
    std::vector<Word>     sparseBits_;
    std::vector<RowRange> rows_;
    size_t                usedWords_ = 0;
    uint32_t              wordCount_ = 0;
    uint32_t              rowCount_  = 0;
    bool                  compact_   = false;
};

// Exact backward liveness for an instruction graph with back-edges. Straight-line runs, where
// each instruction has one successor and that successor has one predecessor, collapse into
// blocks. Only block live-in rows iterate to the fixed point; every instruction row is then
// derived once from its block's live-out, so the caller can publish compact rows that a
// cyclic instruction-level fixed point would have to keep dense and update in place.
// The result is the least fixed point, the same one an instruction worklist starting from
// empty rows reaches.
class MicroBlockLiveness
{
public:
    using EdgeList = MicroControlFlowGraph::EdgeList;

    // Returns false, leaving no usable partition, once more than maxBlocks blocks appear.
    bool partition(std::span<const EdgeList> successors, std::span<const EdgeList> predecessors, uint32_t maxBlocks)
    {
        SWC_ASSERT(successors.size() == predecessors.size());
        successors_   = successors;
        predecessors_ = predecessors;
        blockStarts_.clear();
        const uint32_t count = static_cast<uint32_t>(successors.size());
        blockOf_.resize(count);
        for (uint32_t idx = 0; idx < count; ++idx)
        {
            const bool joinsPrevious = idx != 0 &&
                                       predecessors[idx].size() == 1 && predecessors[idx][0] == idx - 1 &&
                                       successors[idx - 1].size() == 1 && successors[idx - 1][0] == idx;
            if (!joinsPrevious)
            {
                if (blockStarts_.size() == maxBlocks)
                {
                    blockStarts_.clear();
                    return false;
                }
                blockStarts_.push_back(idx);
            }
            blockOf_[idx] = static_cast<uint32_t>(blockStarts_.size() - 1);
        }
        blockStarts_.push_back(count);
        return true;
    }

    uint32_t blockCount() const { return blockStarts_.empty() ? 0 : static_cast<uint32_t>(blockStarts_.size() - 1); }

    // transfer(instructionIndex, row) turns that instruction's live-out row into its live-in row.
    template<typename Transfer>
    void solve(uint32_t words, Transfer&& transfer)
    {
        words_                   = words;
        const uint32_t numBlocks = blockCount();
        liveIn_.assign(static_cast<size_t>(numBlocks) * words, 0);
        row_.resize(words);
        worklist_.resize(numBlocks);
        queued_.assign(numBlocks, 1);
        for (uint32_t block = 0; block < numBlocks; ++block)
            worklist_[block] = block;

        // Later blocks are popped first, so forward code converges in few sweeps.
        while (!worklist_.empty())
        {
            const uint32_t block = worklist_.back();
            worklist_.pop_back();
            queued_[block] = 0;
            computeBlockLiveIn(block, transfer);
            if (!DenseBits::copyIfChanged(DenseBits::row(liveIn_, block, words_), row_))
                continue;
            for (const uint32_t pred : predecessors_[blockStarts_[block]])
            {
                const uint32_t predBlock = blockOf_[pred];
                if (queued_[predBlock])
                    continue;
                queued_[predBlock] = 1;
                worklist_.push_back(predBlock);
            }
        }
    }

    // publish(instructionIndex, row) receives each instruction's final live-in row exactly once.
    template<typename Transfer, typename Publish>
    void publish(Transfer&& transfer, Publish&& publish)
    {
        for (uint32_t block = blockCount(); block-- > 0;)
        {
            computeLiveOut(block);
            for (uint32_t idx = blockStarts_[block + 1]; idx-- > blockStarts_[block];)
            {
                transfer(idx, std::span<uint64_t>{row_});
                publish(idx, std::span<const uint64_t>{row_});
            }
        }
    }

private:
    void computeLiveOut(uint32_t block)
    {
        std::ranges::fill(row_, 0);
        for (const uint32_t succ : successors_[blockStarts_[block + 1] - 1])
        {
            // A successor of a block tail always starts a block.
            const uint32_t succBlock = blockOf_[succ];
            SWC_ASSERT(blockStarts_[succBlock] == succ);
            const auto succLiveIn = DenseBits::row(std::as_const(liveIn_), succBlock, words_);
            for (uint32_t word = 0; word < words_; ++word)
                row_[word] |= succLiveIn[word];
        }
    }

    template<typename Transfer>
    void computeBlockLiveIn(uint32_t block, Transfer& transfer)
    {
        computeLiveOut(block);
        for (uint32_t idx = blockStarts_[block + 1]; idx-- > blockStarts_[block];)
            transfer(idx, std::span<uint64_t>{row_});
    }

    std::span<const EdgeList> successors_;
    std::span<const EdgeList> predecessors_;
    std::vector<uint32_t>     blockStarts_;
    std::vector<uint32_t>     blockOf_;
    std::vector<uint64_t>     liveIn_;
    std::vector<uint64_t>     row_;
    std::vector<uint32_t>     worklist_;
    std::vector<uint8_t>      queued_;
    uint32_t                  words_ = 0;
};

SWC_END_NAMESPACE();
