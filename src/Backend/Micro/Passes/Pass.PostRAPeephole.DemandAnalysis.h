#pragma once
#include "Backend/Micro/MicroControlFlowGraph.h"

SWC_BEGIN_NAMESPACE();

namespace PostRaPeephole
{
    // Backward solve of what each point of the function still needs, over blocks that only one
    // edge enters and leaves. A default DEMAND needs nothing, 'reset' needs everything, and
    // 'join' adds what another path needs.
    template<typename DEMAND>
    struct DemandAnalysis
    {
        struct Block
        {
            uint32_t begin;
            uint32_t end;
            DEMAND   input{};
        };

        const MicroControlFlowGraph*   cfg = nullptr;
        std::span<const MicroInstrRef> refs;
        std::vector<Block>             blocks;
        std::vector<uint32_t>          blockFor;
        std::vector<uint32_t>          pending;
        std::vector<bool>              queued;

        DEMAND outputDemand(const Block& block) const
        {
            DEMAND      demand{};
            const auto& successors = cfg->successors(block.end - 1);
            if (successors.empty())
                demand.reset();
            for (const uint32_t successor : successors)
                demand.join(blocks[blockFor[successor]].input);
            return demand;
        }

        // 'transfer' moves a demand from after an instruction to before it. False when the
        // control flow is not known well enough to solve.
        template<typename F>
        bool solve(const MicroControlFlowGraph& graph, const F& transfer)
        {
            cfg = &graph;
            if (!cfg->supportsDeadCodeLiveness() || cfg->hasUnsupportedControlFlowForCfgLiveness())
                return false;
            refs = cfg->instructionRefs();
            blocks.clear();
            blockFor.resize(refs.size());
            uint32_t begin = 0;
            for (uint32_t i = 0; i < refs.size(); ++i)
            {
                blockFor[i]            = static_cast<uint32_t>(blocks.size());
                const auto& successors = cfg->successors(i);
                if (i + 1 < refs.size() && successors.size() == 1 && successors[0] == i + 1 &&
                    cfg->predecessors(i + 1).size() == 1)
                    continue;
                blocks.push_back({begin, i + 1});
                begin = i + 1;
            }

            pending.clear();
            queued.assign(blocks.size(), true);
            for (uint32_t i = 0; i < blocks.size(); ++i)
                pending.push_back(i);
            while (!pending.empty())
            {
                const uint32_t index = pending.back();
                pending.pop_back();
                queued[index] = false;
                auto& block   = blocks[index];
                auto  demand  = outputDemand(block);
                for (uint32_t i = block.end; i > block.begin;)
                    transfer(demand, refs[--i]);
                if (demand == block.input)
                    continue;
                block.input = demand;
                for (const uint32_t predecessor : cfg->predecessors(block.begin))
                {
                    const uint32_t predecessorBlock = blockFor[predecessor];
                    if (!queued[predecessorBlock])
                    {
                        queued[predecessorBlock] = true;
                        pending.push_back(predecessorBlock);
                    }
                }
            }

            return true;
        }
    };
}

SWC_END_NAMESPACE();
