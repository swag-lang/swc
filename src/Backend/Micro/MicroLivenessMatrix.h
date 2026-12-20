#pragma once
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Support/Core/DenseBits.h"
#include "Support/Math/Hash.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

// An instruction-level cyclic fixed point updates dense rows in place. Acyclic dataflow and
// the block-level cyclic solver below publish each row once. Small rows keep a dense span,
// sparse rows keep their nonzero words, and wide rows share unchanged chunks across instructions.
class MicroLivenessMatrix
{
    static constexpr uint32_t K_WORDS_PER_CHUNK = 64;
    using Chunk                                 = std::array<uint64_t, K_WORDS_PER_CHUNK>;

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
        std::span<const uint32_t> chunks;
        std::span<const Chunk>    chunkData;
        uint32_t                  firstWord = 0;
        uint32_t                  lastWord  = 0;

        struct Iterator
        {
            const Row* row;
            uint32_t   offset = 0;

            Word operator*() const
            {
                if (!row->sparseWords.empty())
                    return row->sparseWords[offset];
                const uint32_t word = row->firstWord + offset;
                return {word, (*row)[word]};
            }
            void operator++()
            {
                ++offset;
                if (!row->chunks.empty() && (row->firstWord + offset) % K_WORDS_PER_CHUNK == 0)
                    skipZeroChunks();
            }
            bool operator!=(std::default_sentinel_t) const { return offset < (row->sparseWords.empty() ? row->endWord() - row->firstWord : row->sparseWords.size()); }

            void skipZeroChunks()
            {
                while (offset < row->endWord() - row->firstWord)
                {
                    const uint32_t word = row->firstWord + offset;
                    if (row->chunks[word / K_WORDS_PER_CHUNK - row->firstWord / K_WORDS_PER_CHUNK] != 0)
                        break;
                    offset += K_WORDS_PER_CHUNK - word % K_WORDS_PER_CHUNK;
                }
            }
        };

        Iterator begin() const
        {
            Iterator result{this};
            if (!chunks.empty())
                result.skipZeroChunks();
            return result;
        }
        std::default_sentinel_t end() const { return {}; }
        bool                    empty() const { return firstWord == lastWord; }
        uint32_t                endWord() const { return lastWord; }

        uint64_t operator[](size_t wordIndex) const
        {
            if (wordIndex < firstWord || wordIndex >= lastWord)
                return 0;

            if (!chunks.empty())
            {
                const uint32_t chunk = chunks[wordIndex / K_WORDS_PER_CHUNK - firstWord / K_WORDS_PER_CHUNK];
                return chunkData[chunk][wordIndex % K_WORDS_PER_CHUNK];
            }

            if (!sparseWords.empty())
            {
                const auto it = std::ranges::lower_bound(sparseWords, wordIndex, {}, &Word::index);
                return it != sparseWords.end() && it->index == wordIndex ? it->bits : 0;
            }

            return words[wordIndex - firstWord];
        }

        bool contains(uint32_t bitIndex) const { return ((*this)[bitIndex >> 6u] & (1ull << (bitIndex & 63u))) != 0; }

        void copyTo(std::span<uint64_t> destination) const
        {
            if (!sparseWords.empty() || !chunks.empty())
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
        rowChunks_.clear();
        chunkData_.clear();
        lastChunks_.clear();
        if (compact_)
        {
            rows_.resize(rows);
            chunkData_.emplace_back();
            lastChunks_.resize((static_cast<size_t>(words) + K_WORDS_PER_CHUNK - 1) / K_WORDS_PER_CHUNK);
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
            return {.words = wordCount_ ? std::span<const uint64_t>{bits_.data() + static_cast<size_t>(index) * wordCount_, wordCount_} : std::span<const uint64_t>{}, .lastWord = wordCount_};

        const RowRange& range = rows_[index];
        if (range.kind == RowKind::Sparse)
            return {.sparseWords = std::span<const Word>{sparseBits_}.subspan(range.offset, range.count), .firstWord = range.first, .lastWord = range.last};
        if (range.kind == RowKind::Chunked)
            return {.chunks = std::span<const uint32_t>{rowChunks_}.subspan(range.offset, range.count), .chunkData = chunkData_, .firstWord = range.first, .lastWord = range.last};
        return {.words = range.count ? std::span<const uint64_t>{bits_.data() + range.offset, range.count} : std::span<const uint64_t>{}, .firstWord = range.first, .lastWord = range.last};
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

        const uint32_t lastWord = firstWord + static_cast<uint32_t>(source.size());
        if (source.size_bytes() > sizeof(Word))
        {
            const size_t   nonzeroWords = std::ranges::count_if(source, [](uint64_t word) { return word != 0; });
            const uint32_t firstChunk   = firstWord / K_WORDS_PER_CHUNK;
            const uint32_t endChunk     = (lastWord - 1) / K_WORDS_PER_CHUNK + 1;
            const uint32_t chunkCount   = endChunk - firstChunk;
            const bool     shareChunks  = chunkCount >= 4;
            const size_t   rowBytes     = shareChunks ? chunkCount * sizeof(uint32_t) : source.size_bytes();
            if (nonzeroWords * sizeof(Word) < rowBytes)
            {
                rows_[index] = {sparseBits_.size(), firstWord, lastWord, static_cast<uint32_t>(nonzeroWords), RowKind::Sparse};
                for (uint32_t local = 0; local < source.size(); ++local)
                {
                    if (source[local])
                        sparseBits_.push_back({firstWord + local, source[local]});
                }
                return;
            }

            if (shareChunks)
            {
                rows_[index] = {rowChunks_.size(), firstWord, lastWord, chunkCount, RowKind::Chunked};
                for (uint32_t slot = firstChunk; slot < endChunk; ++slot)
                {
                    const uint32_t begin = slot * K_WORDS_PER_CHUNK;
                    const uint32_t start = std::max(firstWord, begin);
                    const uint32_t count = std::min(lastWord - start, K_WORDS_PER_CHUNK - (start - begin));
                    const auto     part  = source.subspan(start - firstWord, count);
                    if (count == K_WORDS_PER_CHUNK)
                    {
                        rowChunks_.push_back(shareChunk(slot, part));
                    }
                    else
                    {
                        Chunk padded{};
                        std::ranges::copy(part, padded.begin() + (start - begin));
                        rowChunks_.push_back(shareChunk(slot, padded));
                    }
                }
                return;
            }
        }

        const size_t end = usedWords_ + source.size();
        if (end > bits_.size())
            bits_.resize(end);
        if (!source.empty())
            std::ranges::copy(source, bits_.begin() + usedWords_);
        rows_[index] = {usedWords_, firstWord, lastWord, static_cast<uint32_t>(source.size())};
        usedWords_   = end;
    }

    void finishRows()
    {
        if (compact_)
            bits_.resize(usedWords_);
    }

private:
    enum class RowKind : uint8_t
    {
        Dense,
        Sparse,
        Chunked,
    };

    struct RowRange
    {
        size_t   offset = 0;
        uint32_t first  = 0;
        uint32_t last   = 0;
        uint32_t count  = 0;
        RowKind  kind   = RowKind::Dense;
    };

    uint32_t shareChunk(uint32_t slot, std::span<const uint64_t> words)
    {
        auto& current = lastChunks_[slot];
        if (std::ranges::equal(words, chunkData_[current]))
            return current;
        if (std::ranges::equal(words, chunkData_.front()))
            return current = 0;

        current = static_cast<uint32_t>(chunkData_.size());
        std::ranges::copy(words, chunkData_.emplace_back().begin());
        return current;
    }

    std::vector<uint64_t> bits_;
    std::vector<Word>     sparseBits_;
    std::vector<uint32_t> rowChunks_;
    std::vector<uint32_t> lastChunks_;
    std::vector<Chunk>    chunkData_;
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
    static constexpr uint32_t K_WORDS_PER_CHUNK = 64;
    using Chunk                                 = std::array<uint64_t, K_WORDS_PER_CHUNK>;

    struct SharedChunk
    {
        Chunk    words{};
        uint32_t hash       = 0;
        uint32_t references = 0;
    };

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
        liveIn_.clear();
        liveInChunks_.clear();
        sharedChunks_.clear();
        chunksByHash_.clear();
        freeChunks_.clear();
        chunksPerRow_ = words >= 4 * K_WORDS_PER_CHUNK ? (words - 1) / K_WORDS_PER_CHUNK + 1 : 0;
        if (chunksPerRow_)
        {
            liveInChunks_.resize(static_cast<size_t>(numBlocks) * chunksPerRow_);
            sharedChunks_.emplace_back(); // Chunk zero represents an empty span.
        }
        else
        {
            liveIn_.resize(static_cast<size_t>(numBlocks) * words);
        }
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
            if (!updateLiveIn(block))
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
    uint32_t shareChunk(std::span<const uint64_t> words)
    {
        if (std::ranges::equal(words, sharedChunks_.front().words))
            return 0;

        const uint32_t hash     = Math::hash(std::as_bytes(words));
        const auto [first, end] = chunksByHash_.equal_range(hash);
        for (auto item = first; item != end; ++item)
        {
            auto& chunk = sharedChunks_[item->second];
            if (std::ranges::equal(words, chunk.words))
            {
                ++chunk.references;
                return item->second;
            }
        }

        uint32_t id;
        if (freeChunks_.empty())
        {
            id = static_cast<uint32_t>(sharedChunks_.size());
            sharedChunks_.emplace_back();
        }
        else
        {
            id = freeChunks_.back();
            freeChunks_.pop_back();
        }

        auto& chunk = sharedChunks_[id];
        std::ranges::copy(words, chunk.words.begin());
        chunk.hash       = hash;
        chunk.references = 1;
        chunksByHash_.emplace(hash, id);
        return id;
    }

    void releaseChunk(uint32_t id)
    {
        if (!id || --sharedChunks_[id].references)
            return;

        const auto [first, end] = chunksByHash_.equal_range(sharedChunks_[id].hash);
        for (auto item = first; item != end; ++item)
        {
            if (item->second == id)
            {
                chunksByHash_.erase(item);
                break;
            }
        }
        freeChunks_.push_back(id);
    }

    bool updateLiveIn(uint32_t block)
    {
        if (!chunksPerRow_)
            return DenseBits::copyIfChanged(DenseBits::row(liveIn_, block, words_), row_);

        auto ids     = std::span(liveInChunks_).subspan(static_cast<size_t>(block) * chunksPerRow_, chunksPerRow_);
        bool changed = false;
        for (uint32_t slot = 0; slot < chunksPerRow_; ++slot)
        {
            const uint32_t start = slot * K_WORDS_PER_CHUNK;
            const auto     part  = std::span<const uint64_t>(row_).subspan(start, std::min(words_ - start, K_WORDS_PER_CHUNK));
            auto&          id    = ids[slot];
            if (std::ranges::equal(part, std::span(sharedChunks_[id].words).first(part.size())))
                continue;

            releaseChunk(id);
            if (part.size() == K_WORDS_PER_CHUNK)
            {
                id = shareChunk(part);
            }
            else
            {
                Chunk padded{};
                std::ranges::copy(part, padded.begin());
                id = shareChunk(padded);
            }
            changed = true;
        }
        return changed;
    }

    void computeLiveOut(uint32_t block)
    {
        std::ranges::fill(row_, 0);
        for (const uint32_t succ : successors_[blockStarts_[block + 1] - 1])
        {
            // A successor of a block tail always starts a block.
            const uint32_t succBlock = blockOf_[succ];
            SWC_ASSERT(blockStarts_[succBlock] == succ);
            if (!chunksPerRow_)
            {
                const auto succLiveIn = DenseBits::row(std::as_const(liveIn_), succBlock, words_);
                for (uint32_t word = 0; word < words_; ++word)
                    row_[word] |= succLiveIn[word];
                continue;
            }

            const auto ids = std::span(liveInChunks_).subspan(static_cast<size_t>(succBlock) * chunksPerRow_, chunksPerRow_);
            for (uint32_t slot = 0; slot < chunksPerRow_; ++slot)
            {
                if (!ids[slot])
                    continue;
                const uint32_t start = slot * K_WORDS_PER_CHUNK;
                const auto     words = std::span(row_).subspan(start, std::min(words_ - start, K_WORDS_PER_CHUNK));
                const auto&    chunk = sharedChunks_[ids[slot]].words;
                for (size_t word = 0; word < words.size(); ++word)
                    words[word] |= chunk[word];
            }
        }
    }

    template<typename Transfer>
    void computeBlockLiveIn(uint32_t block, Transfer& transfer)
    {
        computeLiveOut(block);
        for (uint32_t idx = blockStarts_[block + 1]; idx-- > blockStarts_[block];)
            transfer(idx, std::span<uint64_t>{row_});
    }

    std::span<const EdgeList>                   successors_;
    std::span<const EdgeList>                   predecessors_;
    std::vector<uint32_t>                       blockStarts_;
    std::vector<uint32_t>                       blockOf_;
    std::vector<uint64_t>                       liveIn_;
    std::vector<uint32_t>                       liveInChunks_;
    std::vector<SharedChunk>                    sharedChunks_;
    std::unordered_multimap<uint32_t, uint32_t> chunksByHash_;
    std::vector<uint32_t>                       freeChunks_;
    std::vector<uint64_t>                       row_;
    std::vector<uint32_t>                       worklist_;
    std::vector<uint8_t>                        queued_;
    uint32_t                                    words_        = 0;
    uint32_t                                    chunksPerRow_ = 0;
};

SWC_END_NAMESPACE();
