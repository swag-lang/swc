#pragma once
#include "Backend/Micro/MicroPass.h"
#include "Backend/RuntimeBackendConfig.h"
#include "Support/Core/Result.h"

SWC_BEGIN_NAMESPACE();

class Encoder;
class MicroBuilder;
class TaskContext;
struct MicroInstr;
struct MicroInstrOperand;

// Analysis passes
class MicroSanityPass;

// Structural passes
class MicroStackAdjustNormalizePass;
class MicroMemToRegPass;
class MicroFrameCompactPass;
class MicroValueBorrowFastPathPass;
class MicroLegalizePass;
class MicroRegisterAllocationPass;
class MicroPrologEpilogPass;
class MicroPrologEpilogSanitizePass;
class MicroColdBlockLayoutPass;
class MicroEmitPass;

// Pre-RA optimization passes (operate on virtual registers)
class MicroPreRaPeepholePass;
class MicroConstantFoldingPass;
class MicroCopyEliminationPass;
class MicroInstructionCombinePass;
class MicroStrengthReductionPass;
class MicroInductionVariablePass;
class MicroValueNumberingPass;
class MicroLoopInvariantCodeMotionPass;
class MicroSinkToUsePass;
class MicroLoopLoadForwardPass;
class MicroDeadCodeEliminationPass;
class MicroBranchSimplifyPass;
class MicroLoopUnrollPass;
class MicroSlpVectorizePass;
class MicroStoreForwardSplitPass;
class MicroAccumulateRecursionPass;
class MicroWebRenamePass;
class MicroVecLoopPromotePass;

// Post-RA optimization passes (operate on physical registers)
class MicroPostRaPeepholePass;
class MicroPostRaDeadCodeElimPass;
class MicroPostRaLoopRotatePass;
class MicroPostRaLoopHoistPass;

class MicroPassManager
{
public:
    MicroPassManager();
    ~MicroPassManager();

    MicroPassManager(const MicroPassManager&)            = delete;
    MicroPassManager& operator=(const MicroPassManager&) = delete;
    MicroPassManager(MicroPassManager&&) noexcept;
    MicroPassManager& operator=(MicroPassManager&&) noexcept;

    void clear();
    void configureDefaultPipeline(const Runtime::BuildCfgBackend& backendCfg);
    void addStartPass(MicroPass& pass) { startPasses_.push_back(&pass); }
    void addPreRaLoopPass(MicroPass& pass) { preRaLoopPasses_.push_back(&pass); }
    void addPreRaAnalysisPass(MicroPass& pass) { preRaAnalysisPasses_.push_back(&pass); }
    void addVectorizePass(MicroPass& pass) { vectorizePasses_.push_back(&pass); }
    void addPreRaFinalPass(MicroPass& pass) { preRaFinalPasses_.push_back(&pass); }
    void addRaLoopPass(MicroPass& pass) { raLoopPasses_.push_back(&pass); }
    void addPostRaSetupPass(MicroPass& pass) { postRaSetupPasses_.push_back(&pass); }
    void addPostRaOptimPass(MicroPass& pass) { postRaOptimPasses_.push_back(&pass); }
    void addFinalPass(MicroPass& pass) { finalPasses_.push_back(&pass); }

    // Back-compat shim: addLoopPass routes to the RA loop (legalize+regalloc).
    void addLoopPass(MicroPass& pass) { raLoopPasses_.push_back(&pass); }

    Result run(MicroPassContext& context) const;

private:
    std::vector<MicroPass*> startPasses_;
    std::vector<MicroPass*> preRaLoopPasses_;
    std::vector<MicroPass*> preRaAnalysisPasses_;
    std::vector<MicroPass*> vectorizePasses_;
    std::vector<MicroPass*> preRaFinalPasses_;
    std::vector<MicroPass*> raLoopPasses_;
    std::vector<MicroPass*> postRaSetupPasses_;
    std::vector<MicroPass*> postRaOptimPasses_;
    std::vector<MicroPass*> finalPasses_;

    // Analysis passes
    std::unique_ptr<MicroSanityPass> sanityPass_;

    // Structural passes
    std::unique_ptr<MicroStackAdjustNormalizePass> stackAdjustNormalizePass_;
    std::unique_ptr<MicroMemToRegPass>             memToRegPass_;
    std::unique_ptr<MicroFrameCompactPass>         frameCompactPass_;
    std::unique_ptr<MicroValueBorrowFastPathPass>  valueBorrowFastPathPass_;
    std::unique_ptr<MicroLegalizePass>             legalizePass_;
    std::unique_ptr<MicroRegisterAllocationPass>   regAllocPass_;
    std::unique_ptr<MicroPrologEpilogPass>         prologEpilogPass_;
    std::unique_ptr<MicroPrologEpilogSanitizePass> prologEpilogSanitizePass_;
    std::unique_ptr<MicroColdBlockLayoutPass>      coldBlockLayoutPass_;
    std::unique_ptr<MicroEmitPass>                 emitPass_;

    // Pre-RA optimization passes
    std::unique_ptr<MicroPreRaPeepholePass>           preRaPeepholePass_;
    std::unique_ptr<MicroConstantFoldingPass>         constantFoldingPass_;
    std::unique_ptr<MicroCopyEliminationPass>         copyEliminationPass_;
    std::unique_ptr<MicroInstructionCombinePass>      instructionCombinePass_;
    std::unique_ptr<MicroStrengthReductionPass>       strengthReductionPass_;
    std::unique_ptr<MicroStrengthReductionPass>       lateStrengthReductionPass_;
    std::unique_ptr<MicroInductionVariablePass>       inductionVariablePass_;
    std::unique_ptr<MicroInductionVariablePass>       lateInductionVariablePass_;
    std::unique_ptr<MicroValueNumberingPass>          valueNumberingPass_;
    std::unique_ptr<MicroLoopInvariantCodeMotionPass> licmPass_;
    std::unique_ptr<MicroSinkToUsePass>               sinkToUsePass_;
    std::unique_ptr<MicroLoopLoadForwardPass>         loopLoadForwardPass_;
    std::unique_ptr<MicroDeadCodeEliminationPass>     deadCodeEliminationPass_;
    std::unique_ptr<MicroBranchSimplifyPass>          branchSimplifyPass_;
    std::unique_ptr<MicroBranchSimplifyPass>          lateBranchSimplifyPass_;
    std::unique_ptr<MicroLoopUnrollPass>              loopUnrollPass_;
    std::unique_ptr<MicroLoopUnrollPass>              loopVectorizePass_;
    std::unique_ptr<MicroSlpVectorizePass>            slpVectorizePass_;
    std::unique_ptr<MicroStoreForwardSplitPass>       storeForwardSplitPass_;
    std::unique_ptr<MicroAccumulateRecursionPass>     accumulateRecursionPass_;
    std::unique_ptr<MicroWebRenamePass>               webRenamePass_;
    std::unique_ptr<MicroVecLoopPromotePass>          vecLoopPromotePass_;

    // Post-RA optimization passes
    std::unique_ptr<MicroPostRaPeepholePass>     postRaPeepholePass_;
    std::unique_ptr<MicroPostRaDeadCodeElimPass> prePrologueDcePass_;
    std::unique_ptr<MicroPostRaDeadCodeElimPass> postRaDeadCodeElimPass_;
    std::unique_ptr<MicroPostRaLoopRotatePass>   postRaLoopRotatePass_;
    std::unique_ptr<MicroPostRaLoopHoistPass>    postRaLoopHoistPass_;
};

SWC_END_NAMESPACE();
