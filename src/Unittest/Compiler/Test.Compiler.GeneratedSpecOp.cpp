#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Compiler/Parser/Ast/Ast.h"
#include "Compiler/Parser/Ast/AstVisit.h"
#include "Compiler/Sema/Core/NodePayload.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Main/Command/CommandLine.h"
#include "Main/Command/CommandLineParser.h"
#include "Main/CompilerInstance.h"
#include "Main/FileSystem.h"
#include "Main/Stats.h"
#include "Main/TaskContext.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestSource.h"

#undef SWC_TEST_KIND
#define SWC_TEST_KIND swc::Unittest::TestKind::Filesystem

SWC_BEGIN_NAMESPACE();

namespace
{
    const SourceFile* findFileByPath(const CompilerInstance& compiler, const fs::path& path)
    {
        for (const SourceFile* file : compiler.files())
        {
            if (file && FileSystem::pathEquals(file->path(), path))
                return file;
        }

        return nullptr;
    }

    bool isInternalGeneratedSourceFile(const SourceFile& file)
    {
        return file.path().filename().string().contains("__swag_internal_");
    }

    Result runLifecycleInitWrapperStressCompile(const TaskContext& ctx, uint32_t seed)
    {
        static constexpr std::string_view SOURCE = R"(#global private
struct Wrapper!{T}
{
    value: T
}

func touch()
{
    let a: Wrapper!{s8}
    let b: Wrapper!{s16}
    let c: Wrapper!{s32}
    let d: Wrapper!{s64}
    let e: Wrapper!{u8}
    let f: Wrapper!{u16}
    let g: Wrapper!{u32}
    let h: Wrapper!{u64}
    let i: Wrapper!{f32}
    let j: Wrapper!{f64}
    let k: Wrapper!{bool}
    let l: Wrapper!{maybe string}
    let m: Wrapper!{Wrapper!{s32}}
    let n: Wrapper!{Wrapper!{u64}}

    #assert(#typeof(a.value) == s8)
    #assert(#typeof(b.value) == s16)
    #assert(#typeof(c.value) == s32)
    #assert(#typeof(d.value) == s64)
    #assert(#typeof(e.value) == u8)
    #assert(#typeof(f.value) == u16)
    #assert(#typeof(g.value) == u32)
    #assert(#typeof(h.value) == u64)
    #assert(#typeof(i.value) == f32)
    #assert(#typeof(j.value) == f64)
    #assert(#typeof(k.value) == bool)
    #assert(#typeof(l.value) == maybe string)
    #assert(#typeof(m.value.value) == s32)
    #assert(#typeof(n.value.value) == u64)
}
)";

        const fs::path sourcePath = Unittest::makeTestSourcePath("Compiler", std::format("LifecycleInitWrapperStressCompile_{}", seed));

        CommandLine cmdLine;
        cmdLine.command   = CommandKind::Sema;
        cmdLine.targetOs  = hostTargetOs();
        cmdLine.name      = std::format("compiler_lifecycle_init_wrapper_stress_{}", seed);
        cmdLine.silent    = true;
        cmdLine.numCores  = Unittest::compilerWorkerCount(ctx);
        cmdLine.randomize = true;
        cmdLine.randSeed  = seed;
        cmdLine.files.insert(sourcePath);
        CommandLineParser::refreshBuildCfg(cmdLine);

        const uint64_t                          errorsBefore = Stats::getNumErrors();
        const Unittest::ScopedErrorCountRestore restoreErrors{errorsBefore};
        CompilerInstance                        compiler(ctx.global(), cmdLine);
        Unittest::registerTestSource(compiler, sourcePath, SOURCE);
        if (compiler.run() != ExitCode::Success)
            return Result::Error;
        if (Stats::getNumErrors() != errorsBefore)
            return Result::Error;

        for (const SourceFile* file : compiler.files())
        {
            if (file && isInternalGeneratedSourceFile(*file))
                return Result::Error;
        }

        return Result::Continue;
    }

    Result runGeneratedSpecOpStressCompile(const TaskContext& ctx, uint32_t seed)
    {
        static constexpr std::string_view SOURCE = R"(#global private
using Swag

func repair(value: *Tracked)
{
    Swag.postCopy(value)
    Swag.postMove(value)
    Swag.drop(value)
}

struct Tracked
{
    value: s32 = 1
}

impl Tracked
{
    mtd opDrop()
    {
    }

    mtd opPostCopy()
    {
        .value += 10
    }

    mtd opPostMove()
    {
        .value += 20
    }
}

#[Swag.Operators(opEquals, opCompare)]
struct GeneratedPair
{
    left, right: s32
}

#[Swag.Operators(opEquals, opCompare)]
struct GeneratedBox!{T}
{
    value: T
}

struct LifecycleBox!{T}
{
    value: T
}

struct LifecycleOwner
{
    first:  Tracked
    second: Tracked
}

func touch()
{
    let eqA = GeneratedBox!{s32}{value: 1}
    let eqB = GeneratedBox!{s32}{value: 2}
    let eqBoolA = eqA != eqB
    let eqBoolB = eqA < eqB

    let pairA = GeneratedPair{left: 1, right: 2}
    let pairB = GeneratedPair{left: 1, right: 3}
    let pairBoolA = pairA != pairB
    let pairBoolB = pairA < pairB

    let nestedA = GeneratedBox!{GeneratedPair}{value: GeneratedPair{left: 7, right: 8}}
    let nestedB = GeneratedBox!{GeneratedPair}{value: GeneratedPair{left: 7, right: 9}}
    let nestedBoolA = nestedA != nestedB
    let nestedBoolB = nestedA < nestedB

    var one: LifecycleBox!{Tracked}
    var two: LifecycleBox!{Tracked}
    var owner: LifecycleOwner
    var nested: LifecycleBox!{LifecycleOwner}

    Swag.postCopy(one)
    Swag.postMove(two)
    Swag.drop(one)
    Swag.drop(two)

    Swag.postCopy(owner)
    Swag.postMove(owner)
    Swag.drop(owner)

    Swag.postCopy(nested)
    Swag.postMove(nested)
    Swag.drop(nested)

    #assert(#typeof(eqBoolA) == bool)
    #assert(#typeof(eqBoolB) == bool)
    #assert(#typeof(pairBoolA) == bool)
    #assert(#typeof(pairBoolB) == bool)
    #assert(#typeof(nestedBoolA) == bool)
    #assert(#typeof(nestedBoolB) == bool)
    #assert(#typeof(one.value.value) == s32)
    #assert(#typeof(nested.value.first.value) == s32)
}
)";

        const fs::path sourcePath = Unittest::makeTestSourcePath("Compiler", std::format("GeneratedSpecOpStressCompile_{}", seed));

        CommandLine cmdLine;
        cmdLine.command   = CommandKind::Sema;
        cmdLine.targetOs  = hostTargetOs();
        cmdLine.name      = std::format("compiler_generated_spec_op_stress_{}", seed);
        cmdLine.silent    = true;
        cmdLine.numCores  = Unittest::compilerWorkerCount(ctx);
        cmdLine.randomize = true;
        cmdLine.randSeed  = seed;
        cmdLine.files.insert(sourcePath);
        CommandLineParser::refreshBuildCfg(cmdLine);

        const uint64_t                          errorsBefore = Stats::getNumErrors();
        const Unittest::ScopedErrorCountRestore restoreErrors{errorsBefore};
        CompilerInstance                        compiler(ctx.global(), cmdLine);
        Unittest::registerTestSource(compiler, sourcePath, SOURCE);
        if (compiler.run() != ExitCode::Success)
            return Result::Error;
        if (Stats::getNumErrors() != errorsBefore)
            return Result::Error;

        for (const SourceFile* file : compiler.files())
        {
            if (file && isInternalGeneratedSourceFile(*file))
                return Result::Error;
        }

        // Lifecycle intrinsics emit ordinary calls later. Their direct operators must
        // already be candidates after sema, including operators on nested fields.
        const SourceFile* source = findFileByPath(compiler, sourcePath);
        if (!source)
            return Result::Error;
        TaskContext compilerCtx(compiler);
        for (const std::string_view callerName : {"touch", "repair"})
        {
            const SymbolFunction* caller = nullptr;
            Ast::visit(source->ast(), source->ast().root(), [&](AstNodeRef ref, const AstNode& node) {
                const auto* decl = node.safeCast<AstFunctionDecl>();
                if (!decl || decl->tokNameRef.isInvalid() || source->ast().srcView().tokenString(decl->tokNameRef) != callerName)
                    return Ast::VisitResult::Continue;
                const Symbol* symbol = source->nodePayloadContext().viewStored(compilerCtx, ref).sym;
                caller               = symbol ? symbol->safeCast<SymbolFunction>() : nullptr;
                return Ast::VisitResult::Stop;
            });
            if (!caller)
                return Result::Error;
            SmallVector<SymbolFunction*> dependencies;
            caller->appendLoweringDependencies(dependencies);
            for (const std::string_view name : {"opDrop", "opPostCopy", "opPostMove"})
            {
                bool found = false;
                for (const SymbolFunction* dependency : dependencies)
                    found |= dependency->name(compilerCtx) == name;
                if (!found)
                {
                    std::println(stderr, "[lifecycle dependencies] {} does not include {}", callerName, name);
                    return Result::Error;
                }
            }
        }
        return Result::Continue;
    }
}

SWC_TEST_BEGIN(Compiler_LifecycleInitWrapperDoesNotCreateSyntheticSourceFilesUnderStress)
{
    for (uint32_t i = 0; i < 32; ++i)
        SWC_RESULT(runLifecycleInitWrapperStressCompile(ctx, 4000 + i));

    return Result::Continue;
}
SWC_TEST_END()

SWC_TEST_BEGIN(Compiler_GeneratedSpecOpsDoNotCreateSyntheticSourceFilesUnderStress)
{
    for (uint32_t i = 0; i < 32; ++i)
        SWC_RESULT(runGeneratedSpecOpStressCompile(ctx, 5000 + i));

    return Result::Continue;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif
