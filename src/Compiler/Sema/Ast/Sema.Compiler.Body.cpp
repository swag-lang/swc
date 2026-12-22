#include "pch.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Helpers/SemaCheck.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaEscape.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaInitFlow.h"
#include "Compiler/Sema/Helpers/SemaJIT.h"
#include "Compiler/Sema/Helpers/SemaSpecOp.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/SourceFile.h"
#include "Main/Command/CommandLine.h"
#include "Main/CompilerInstance.h"
#include "Support/Report/Assert.h"
#include "Support/Report/Diagnostic.h"
#include "Support/Report/DiagnosticTypes.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    AstNodeRef compilerRunFunctionStorageRef(const AstNode& node)
    {
        if (const auto* runBlock = node.safeCast<AstCompilerRunBlock>())
            return runBlock->nodeBodyRef;

        return AstNodeRef::invalid();
    }

    Result enterCompilerBodyFunction(Sema& sema, SymbolFunction& symFn, TypeRef returnTypeRef)
    {
        if (symFn.isIgnored())
            return Result::SkipChildren;

        symFn.setReturnTypeRef(returnTypeRef);

        auto frame                = sema.frame();
        frame.currentAttributes() = symFn.attributes();
        SemaHelpers::keepFunctionAttributesOutOfBody(frame.currentAttributes());
        frame.setEnclosingFunction(sema.currentFunction());
        frame.setCurrentFunction(&symFn);

        sema.pushFramePopOnPostNode(std::move(frame));
        sema.pushScopePopOnPostNode(SemaScopeFlagsE::Local);
        sema.curScope().setSymMap(&symFn);

        return Result::Continue;
    }

    void finalizeCompilerRunFunction(TaskContext& ctx, SymbolFunction& symFn, TypeRef returnTypeRef)
    {
        SWC_ASSERT(returnTypeRef.isValid());
        symFn.setReturnTypeRef(returnTypeRef);
        symFn.setTyped(ctx);
        symFn.setSemaCompleted(ctx);
    }

    Result setupCompilerRunFunction(Sema& sema, TypeRef returnTypeRef)
    {
        const AstNodeRef nodeRef = sema.curNodeRef();
        const AstNode&   node    = sema.node(nodeRef);
        AstNodeRef       symRef  = compilerRunFunctionStorageRef(node);
        if (symRef.isInvalid())
            symRef = nodeRef;

        Symbol* storedSym = sema.viewSymbol(symRef).sym();
        if (!storedSym)
        {
            TaskContext&        ctx   = sema.ctx();
            const IdentifierRef idRef = SemaHelpers::getStableIdentifier(sema, node, "__run_expr");

            auto* symFn = Symbol::make<SymbolFunction>(ctx, &node, node.tokRef(), idRef, sema.frame().flagsForCurrentAccess());
            symFn->setOwnerSymMap(SemaFrame::currentSymMap(sema));
            symFn->setDeclNodeRef(nodeRef);
            symFn->setDeclNodePayloadContext(&sema.currentNodePayloadContext());
            symFn->setReturnTypeRef(returnTypeRef);
            symFn->setAttributes(ctx, sema.frame().currentAttributes());
            symFn->setDeclared(ctx);

            sema.setSymbol(symRef, symFn);
            storedSym = symFn;
        }

        // #run executes this helper during sema. Keep it out of the enclosing
        // function's runtime call dependencies: it does not survive into the
        // runtime dependency graph used by JIT/native test discovery.
        SemaFrame frame = sema.frame();
        auto&     symFn = storedSym->cast<SymbolFunction>();

        frame.currentAttributes() = symFn.attributes();
        SemaHelpers::keepFunctionAttributesOutOfBody(frame.currentAttributes());
        frame.setEnclosingFunction(sema.currentFunction());
        frame.setCurrentFunction(&symFn);
        frame.addContextFlag(SemaFrameContextFlagsE::RunExpr);

        sema.pushFramePopOnPostNode(std::move(frame));

        return Result::Continue;
    }
}

Result AstCompilerFunc::semaPreDecl(Sema& sema)
{
    TaskContext& ctx                = sema.ctx();
    const Token& tok                = sema.token(codeRef());
    const bool   ignoreTestFunc     = tok.id == TokenId::CompilerFuncTest && !ctx.cmdLine().sourceDrivenTest;
    const bool   ignoreMainFunc     = tok.id == TokenId::CompilerFuncMain && !ctx.cmdLine().scriptMode && ctx.cmdLine().backendKind != Runtime::BuildCfgBackendKind::Executable;
    const bool   ignoreCompilerFunc = ignoreTestFunc || ignoreMainFunc;

    if (tok.id == TokenId::CompilerFuncMain && !ignoreMainFunc)
    {
        if (!ctx.compiler().setMainFunc(this))
        {
            auto  diag = SemaError::report(sema, DiagnosticId::sema_err_already_defined, codeRef());
            auto& note = diag.addElement(DiagnosticId::sema_note_other_definition);
            note.setSeverity(DiagnosticSeverity::Note);

            const AstCompilerFunc* mainFunc = ctx.compiler().mainFunc();
            const SourceView&      srcView  = mainFunc->srcView(ctx);

            note.addSpan(srcView.tokenCodeRange(ctx, mainFunc->tokRef()));
            diag.report(ctx);

            return Result::Error;
        }
    }

    std::string_view name;
    switch (tok.id)
    {
        case TokenId::CompilerRun:
            name = "run";
            break;

        case TokenId::CompilerFuncTest:
            name = "test";
            break;

        case TokenId::CompilerFuncInit:
            name = "init";
            break;

        case TokenId::CompilerFuncDrop:
            name = "drop";
            break;

        case TokenId::CompilerFuncMain:
            name = "main";
            break;

        case TokenId::CompilerFuncPreMain:
            name = "premain";
            break;

        default:
            name = "func";
            break;
    }

    auto& sym = SemaHelpers::registerUniqueSymbol<SymbolFunction>(sema, *this, name);
    sym.setSpecOpKind(SemaSpecOp::computeSymbolKind(sema, sym));
    sym.setDeclNodeRef(sema.curNodeRef());
    sym.setDeclNodePayloadContext(&sema.currentNodePayloadContext());

    if (ignoreCompilerFunc)
    {
        sym.setIgnored(ctx);
        sym.setDeclared(ctx);
        sym.setTyped(ctx);
        sym.setSemaCompleted(ctx);
    }

    return Result::SkipChildren;
}

Result AstCompilerFunc::semaPreNode(Sema& sema)
{
    if (sema.enteringState())
    {
        const AstNodeRef curNodeRef = sema.curNodeRef();
        Symbol*          declared   = sema.viewSymbol(curNodeRef).sym();
        if (!declared)
        {
            const Result declResult = sema.curNode().cast<AstCompilerFunc>().semaPreDecl(sema);
            if (declResult == Result::Error || declResult == Result::Pause)
                return declResult;

            declared = sema.viewSymbol(curNodeRef).sym();
        }

        if (!declared)
            return Result::Error;

        auto& declaredSym = declared->cast<SymbolFunction>();
        declaredSym.registerAttributes(sema);
        declaredSym.setDeclared(sema.ctx());
    }

    auto& sym = sema.viewStored(sema.curNodeRef(), SemaNodeViewPartE::Symbol).sym()->cast<SymbolFunction>();
    return enterCompilerBodyFunction(sema, sym, sema.typeMgr().typeVoid());
}

Result AstCompilerFunc::semaPostNode(Sema& sema) const
{
    const SemaNodeView symView = sema.viewStored(sema.curNodeRef(), SemaNodeViewPartE::Symbol);
    if (!symView.hasSymbol())
        return Result::Continue;

    auto& sym = symView.sym()->cast<SymbolFunction>();
    if (sym.isIgnored())
        return Result::Continue;

    if (SemaInitFlow::wantsCheck(sema, sym))
        SWC_RESULT(SemaInitFlow::checkFunction(sema, sym, nodeBodyRef));

    SWC_RESULT(SemaEscape::reportBorrowInvalidations(sema, sema.curNodeRef()));
    SWC_RESULT(SemaCheck::unusedVariables(sema, sym));

    sym.setTyped(sema.ctx());
    sym.setSemaCompleted(sema.ctx());

    const TokenId tokenId = sema.token(codeRef()).id;
    if (Token::isNativeArtifactCompilerFunc(tokenId))
        sema.compiler().registerNativeCompilerFunction(tokenId, &sym);

    if (tokenId != TokenId::CompilerRun)
        return Result::Continue;

    return SemaJIT::runStatement(sema, sym, sema.curNodeRef());
}

Result AstCompilerRunBlock::semaPreNode(Sema& sema)
{
    return setupCompilerRunFunction(sema, TypeRef::invalid());
}

Result AstCompilerRunBlock::semaPostNode(Sema& sema)
{
    const auto& node         = sema.curNode().cast<AstCompilerRunBlock>();
    auto*       runExprSymFn = sema.currentFunction();
    SWC_ASSERT(runExprSymFn != nullptr);

    const TypeRef returnTypeRef = runExprSymFn->returnTypeRef();
    if (!returnTypeRef.isValid() || sema.typeMgr().get(returnTypeRef).isVoid())
        return SemaError::raise(sema, DiagnosticId::sema_err_run_expr_void, sema.curNodeRef());

    sema.setType(sema.curNodeRef(), returnTypeRef);
    sema.setIsValue(sema.curNodeRef());
    sema.unsetIsLValue(sema.curNodeRef());
    finalizeCompilerRunFunction(sema.ctx(), *runExprSymFn, returnTypeRef);

    if (node.hasFlag(AstCompilerRunBlockFlagsE::Immediate))
        return SemaJIT::runExprImmediate(sema, *runExprSymFn, sema.curNodeRef());

    return SemaJIT::runExpr(sema, *runExprSymFn, sema.curNodeRef());
}

Result AstCompilerRunExpr::semaPreNode(Sema& sema)
{
    return setupCompilerRunFunction(sema, sema.typeMgr().typeVoid());
}

Result AstCompilerRunExpr::semaPostNode(Sema& sema) const
{
    const SemaNodeView view = sema.viewType(nodeExprRef);
    SWC_ASSERT(view.type() != nullptr);
    if (view.type()->isVoid())
        return SemaError::raise(sema, DiagnosticId::sema_err_run_expr_void, nodeExprRef);

    auto& runExprSymFn = sema.curViewSymbol().sym()->cast<SymbolFunction>();
    finalizeCompilerRunFunction(sema.ctx(), runExprSymFn, view.typeRef());

    SWC_RESULT(SemaJIT::runExpr(sema, runExprSymFn, nodeExprRef));
    sema.inheritPayload(sema.curNode(), nodeExprRef);

    return Result::Continue;
}

SWC_END_NAMESPACE();
