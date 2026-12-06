#include "pch.h"

#if SWC_HAS_UNITTEST

#include "Compiler/Lexer/SourceView.h"
#include "Compiler/Parser/Ast/Ast.h"
#include "Compiler/SourceFile.h"
#include "Doc/DocApi.h"
#include "Doc/DocGenerator.h"
#include "Doc/DocMarkdown.h"
#include "Doc/DocSearch.h"
#include "Main/Command/Command.h"
#include "Main/Command/CommandLine.h"
#include "Main/Command/CommandLineParser.h"
#include "Main/CompilerInstance.h"
#include "Main/FileSystem.h"
#include "Main/Stats.h"
#include "Support/Os/Os.h"
#include "Unittest/Unittest.h"
#include "Unittest/UnittestSource.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    class ScopedDocTestDirectory
    {
    public:
        explicit ScopedDocTestDirectory(const std::string_view testName)
        {
            root_ = (Os::getTemporaryPath() / "swc_unittest" / "doc" / std::format("{}_p{}", testName, Os::currentProcessId())).lexically_normal();

            std::error_code ec;
            fs::remove_all(root_, ec);
            ec.clear();
            const bool created = fs::create_directories(root_, ec);
            ready_             = !ec && (created || fs::exists(root_));
        }

        ~ScopedDocTestDirectory()
        {
            std::error_code ec;
            fs::remove_all(root_, ec);
        }

        bool            ready() const { return ready_; }
        const fs::path& root() const { return root_; }

    private:
        fs::path root_;
        bool     ready_ = false;
    };

    size_t countOccurrences(const std::string_view text, const std::string_view needle)
    {
        size_t count = 0;
        for (size_t at = text.find(needle); at != std::string_view::npos; at = text.find(needle, at + needle.size()))
            count++;
        return count;
    }

    Runtime::String runtimeString(const std::string_view value)
    {
        return {
            .ptr    = value.data(),
            .length = value.size(),
        };
    }
}

SWC_TEST_BEGIN(Compiler_DocSearchPreservesLiteralCode)
{
    if (DocSearch::summarize("Uses `CF_DIB`, `*u8`, and `a_b`.") != "Uses CF_DIB, *u8, and a_b.")
        return Result::Error;
    if (DocSearch::summarize("`[name](path)` and [[Core.String]].") != "[name](path) and Core.String.")
        return Result::Error;
    if (DocSearch::summarize("CF_DIB and **bold** and *italics*.") != "CF_DIB and bold and italics.")
        return Result::Error;
    if (DocSearch::summarize("An unmatched `code_name") != "An unmatched `code_name")
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(Compiler_DocCommandParsesOptions)
{
    CommandLine parserCmdLine;
    char        arg0[] = "swc.dm";
    char        arg1[] = "doc";
    char        arg2[] = "--css";
    char        arg3[] = "site.css";
    char        arg4[] = "--no-output-doc";
    char        arg5[] = "--doc-output-dir";
    char        arg6[] = "generated-doc";
    char*       argv[] = {arg0, arg1, arg2, arg3, arg4, arg5, arg6};

    CommandLineParser parser(const_cast<Global&>(ctx.global()), parserCmdLine);
    if (parser.parse(std::size(argv), argv) != Result::Continue)
        return Result::Error;

    if (parserCmdLine.command != CommandKind::Doc)
        return Result::Error;
    if (parserCmdLine.docCss != "site.css")
        return Result::Error;
    if (parserCmdLine.outputDoc)
        return Result::Error;
    if (parserCmdLine.docOutputDir.filename() != "generated-doc")
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(Compiler_DocMarkdownRendersSupportedBlocks)
{
    static constexpr std::string_view SOURCE = R"(# Heading

| Name | Meaning |
|:---|---:|
| value | A value |

> NOTE: Read this.

```swag

#[Swag.Inline]
const value = 1
Swag.assert(value)

```

```

plain payload

```

```
```
)";

    const Utf8 html = DocGenerator::renderMarkdownForTest(ctx, SOURCE);
    if (!html.contains("<h1 id=\"Heading\">Heading</h1>"))
        return Result::Error;
    if (!html.contains("<table class=\"table-markdown\">"))
        return Result::Error;
    if (!html.contains("<thead>\n<tr><th class=\"align-left\">Name</th><th class=\"align-right\">Meaning</th></tr>"))
        return Result::Error;
    if (!html.contains("<tbody>\n<tr><td class=\"align-left\">value</td><td class=\"align-right\">A value</td></tr>"))
        return Result::Error;
    if (!html.contains("blockquote-note"))
        return Result::Error;
    if (!html.contains("class=\"code-block\""))
        return Result::Error;
    if (!html.contains("<span class=\"SAtr\">#[</span><span class=\"SNsp\">Swag</span>.<span class=\"SAtr\">Inline]</span>"))
        return Result::Error;
    if (!html.contains("<span class=\"SNsp\">Swag</span>.<span class=\"SFct\">assert</span>"))
        return Result::Error;
    if (!html.contains("<div class=\"code-block\"><span class=\"SCde\">plain payload</span></div>\n"))
        return Result::Error;

    // An empty fenced block carries nothing, so it never reaches the page.
    if (html.contains("<span class=\"SCde\"></span>"))
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(Compiler_DocTypeNamesDoNotLinkStructuralBindings)
{
    const std::unordered_map<Utf8, Utf8> local     = {{"color", "LocalColor"}, {"Count", "LocalCount"}};
    const std::unordered_map<Utf8, Utf8> external  = {{"transform", "foreign.html#Other_transform"}, {"Foreign.Matrix", "foreign.html#Matrix"}};
    const DocRenderContext               renderCtx = {.references = &local, .externalReferences = &external};
    const Utf8                           html      = DocMarkdown::renderTypeName(renderCtx, "{transform: {color: color}, color \t: [Count] Foreign.Matrix, callback: func(transform: Foreign.Matrix)->color}");
    if (html.contains("Other_transform") || !html.contains("{transform: {color: <a href=\"#LocalColor\">color</a>}") || !html.contains("color \t: [<a href=\"#LocalCount\">Count</a>]"))
        return Result::Error;
    if (!html.contains("func(transform: <a href=\"foreign.html#Matrix\">Foreign.Matrix</a>)-&gt;<a href=\"#LocalColor\">color</a>"))
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(Compiler_DocBlockCommentsPreserveCodeIndentation)
{
    static constexpr std::string_view SOURCE = R"(/*
    Summary.

    ```
    zero
        four
    ```
    */)";

    std::vector<Utf8> lines;
    DocApi::appendNormalizedComment(lines, SOURCE);

    DocRenderContext renderCtx = {.ctx = &ctx};
    const Utf8       html      = DocMarkdown::renderLines(renderCtx, lines);
    if (!html.contains("<div class=\"code-block\"><span class=\"SCde\">zero\n    four</span></div>"))
        return Result::Error;

    static constexpr std::string_view STAR_SOURCE = R"(/**
 * ```
 * zero
 *     four
 * ```
 */)";

    lines.clear();
    DocApi::appendNormalizedComment(lines, STAR_SOURCE);
    const Utf8 starHtml = DocMarkdown::renderLines(renderCtx, lines);
    if (!starHtml.contains("<div class=\"code-block\"><span class=\"SCde\">zero\n    four</span></div>"))
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(Compiler_DocMarkdownRendersCompleteLists)
{
    static constexpr std::string_view SOURCE = R"(- A list item that continues
  on the following source line.
- A parent item:
  - A nested item that also
          continues with aligned prose.
  - Another nested item.
- A final item.

1. A numbered item that continues
   on the following source line.
2. Another numbered item.

- A code parent:
  - A nested code item:
    ```
    payload
    ```

+ 'fmt'
    Selects the output format.
)";

    const Utf8 html = DocGenerator::renderMarkdownForTest(ctx, SOURCE);
    if (!html.contains("<li>A list item that continues on the following source line.</li>"))
        return Result::Error;
    if (!html.contains("<li>A parent item:\n<ul>\n<li>A nested item that also continues with aligned prose.</li>\n<li>Another nested item.</li>\n</ul>\n</li>"))
        return Result::Error;
    if (!html.contains("<ol>\n<li>A numbered item that continues on the following source line.</li>\n<li>Another numbered item.</li>\n</ol>"))
        return Result::Error;
    if (!html.contains("A nested code item:\n<div class=\"code-block\"><span class=\"SCde\">payload</span></div>\n</li>"))
        return Result::Error;
    if (!html.contains(R"(<div class="description-list-title"><p><span class="code-inline">fmt</span></p></div>)"))
        return Result::Error;
    if (!html.contains("<div class=\"description-list-block\">\n<p>Selects the output format.</p>\n</div>"))
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(Compiler_DocMarkdownRendersHeaderlessTableAndNestedInline)
{
    // A pipe run without a separator row is a long-standing Swag spelling for a two column
    // definition table; it stays a table instead of falling back to paragraphs.
    static constexpr std::string_view SOURCE = R"(| pix   | address of the pixel
| index | the pixel index

Swag **does not require `break`** at the end of each case, and see https://swag-lang.org/index.php for more.
)";

    const Utf8 html = DocGenerator::renderMarkdownForTest(ctx, SOURCE);
    if (!html.contains("<table class=\"table-markdown\">"))
        return Result::Error;
    if (html.contains("<thead>") || html.contains("<p>|"))
        return Result::Error;
    if (!html.contains("<tr><td>pix</td><td>address of the pixel</td></tr>"))
        return Result::Error;
    if (!html.contains("<b>does not require <span class=\"code-inline\">break</span></b>"))
        return Result::Error;
    if (!html.contains("<a href=\"https://swag-lang.org/index.php\">https://swag-lang.org/index.php</a>"))
        return Result::Error;
}
SWC_TEST_END()

SWC_TEST_BEGIN(Compiler_DocSignaturesUseResolvedTokenIdentities)
{
    const std::string_view         code = "func accept(label: string = \"<&>\", first: Pixel.Image, second: Image, mode: Kind = .Image)";
    std::unordered_map<Utf8, Utf8> local{{"Image", "Wrong_Image"}, {"Owner.Kind.Image", "Owner_Kind_Image"}};
    std::unordered_map<Utf8, Utf8> imported{{"Pixel.Image", "std.pixel.html#Pixel_Image"}};
    DocRenderContext               renderCtx{.ctx = &ctx, .references = &local, .externalReferences = &imported};
    std::vector<DocCodeReference>  references;
    size_t                         position = code.find("Image");
    references.push_back({static_cast<uint32_t>(position), 5, "Pixel.Image"});
    position = code.find("Image", position + 5);
    references.push_back({static_cast<uint32_t>(position), 5, "Pixel.Image"});
    position = code.find("Image", position + 5);
    references.push_back({static_cast<uint32_t>(position), 5, "Owner.Kind.Image"});

    const Utf8 html = DocMarkdown::renderCodeBlock(ctx, code, true, &renderCtx, &references);
    if (countOccurrences(html, "href=\"std.pixel.html#Pixel_Image\">Image</a>") != 2 ||
        countOccurrences(html, "href=\"#Owner_Kind_Image\">Image</a>") != 1 || html.contains("Wrong_Image"))
        return Result::Error;
    if (!html.contains("&lt;&amp;&gt;"))
        return Result::Error;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_DocSignatureBindingsSurviveSanitization)
{
    static constexpr std::string_view SOURCE = R"(#global namespace SignatureLinks
#global public
using Swag

enum Kind
{
    TypeInfo
}

struct Factory {}

impl Factory
{
    #[Swag.ConstExpr]
    func value()->s32 => 1
}

public func accept(
    label: string = "<&>",
    count: s32 = Factory.value(),
    first: maybe *Swag.TypeInfo = null,
    // The comment is removed from the displayed declaration.
    second: maybe *TypeInfo = null,
    mode: Kind = .TypeInfo)
{
    discard label
    discard count
    discard first
    discard second
    discard mode
}
)";
    ScopedDocTestDirectory            directory("signature-bindings");
    if (!directory.ready())
        return Result::Error;
    const fs::path sourcePath = Unittest::makeTestSourcePath("Compiler", "DocSignatureBindings");
    CommandLine    cmdLine;
    cmdLine.command      = CommandKind::Doc;
    cmdLine.name         = "signature_binding_test";
    cmdLine.docOutputDir = directory.root();
    cmdLine.files.insert(sourcePath);
    CommandLineParser::refreshBuildCfg(cmdLine);
    const uint64_t   errorsBefore = Stats::getNumErrors();
    CompilerInstance compiler(ctx.global(), cmdLine);
    Unittest::registerTestSource(compiler, sourcePath, SOURCE);
    Command::sema(compiler);
    if (Stats::getNumErrors() != errorsBefore)
        return Result::Error;
    auto& genDoc      = compiler.buildCfg().genDoc;
    genDoc.kind       = Runtime::BuildCfgDocKind::Api;
    genDoc.outputName = runtimeString("signature-links");
    TaskContext                  compilerCtx(compiler);
    DocGenerator::GenerateResult generated;
    SWC_RESULT(DocGenerator(compilerCtx).generate(generated));
    std::string             content;
    FileSystem::IoErrorInfo ioError;
    SWC_RESULT(FileSystem::readTextFile(directory.root() / "signature-links.html", content, ioError));
    if (countOccurrences(content, "href=\"swag.runtime.html#Swag_TypeInfo\">TypeInfo</a>") != 2)
        return Result::Error;
    if (countOccurrences(content, "href=\"#Signature_binding_test_SignatureLinks_Kind_TypeInfo\">TypeInfo</a>") < 1)
        return Result::Error;
    if (!content.contains("href=\"#Signature_binding_test_SignatureLinks_Factory_value\">value</a>") || content.contains("href=\"#Factory_value\""))
        return Result::Error;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_DocExamplesNestTableOfContentsLists)
{
    static constexpr std::string_view SOURCE = R"(/**
## Shared heading
*/
)";

    ScopedDocTestDirectory directory("examples-toc");
    if (!directory.ready())
        return Result::Error;

    const fs::path modulePath  = directory.root() / "module.swg";
    const fs::path chapterPath = directory.root() / "001_000_chapter.swg";
    const fs::path firstPath   = directory.root() / "001_001_first_topic.swg";
    const fs::path secondPath  = directory.root() / "001_002_second_topic.swg";

    CommandLine cmdLine;
    cmdLine.command        = CommandKind::Doc;
    cmdLine.name           = "compiler_doc_examples_test";
    cmdLine.docOutputDir   = directory.root();
    cmdLine.moduleFilePath = modulePath;
    cmdLine.modulePath     = directory.root();
    cmdLine.files.insert(chapterPath);
    cmdLine.files.insert(firstPath);
    cmdLine.files.insert(secondPath);
    CommandLineParser::refreshBuildCfg(cmdLine);

    FileSystem::IoErrorInfo moduleIoError;
    SWC_RESULT(FileSystem::writeBinaryFile(modulePath, nullptr, 0, moduleIoError));

    CompilerInstance compiler(ctx.global(), cmdLine);
    Unittest::registerTestSource(compiler, chapterPath, SOURCE);
    Unittest::registerTestSource(compiler, firstPath, SOURCE);
    Unittest::registerTestSource(compiler, secondPath, SOURCE);
    Command::sema(compiler);

    Runtime::BuildCfgGenDoc& genDoc = compiler.buildCfg().genDoc;
    genDoc.kind                     = Runtime::BuildCfgDocKind::Examples;
    genDoc.outputName               = runtimeString("examples-toc");

    TaskContext                  compilerCtx(compiler);
    DocGenerator::GenerateResult generated;
    const DocGenerator           generator(compilerCtx);
    SWC_RESULT(generator.generate(generated));

    std::string             content;
    FileSystem::IoErrorInfo ioError;
    SWC_RESULT(FileSystem::readTextFile(directory.root() / "examples-toc.html", content, ioError));
    if (!content.contains("<li><a href=\"#_001_000_chapter_swg\">Chapter</a>\n<ul>\n<li><a href=\"#_001_001_first_topic_swg\">First Topic</a></li>\n<li><a href=\"#_001_002_second_topic_swg\">Second Topic</a></li>\n</ul>\n</li>"))
        return Result::Error;
    if (!content.contains("id=\"_001_000_chapter_swg_Shared_heading\"") ||
        !content.contains("id=\"_001_001_first_topic_swg_Shared_heading\"") ||
        !content.contains("id=\"_001_002_second_topic_swg_Shared_heading\"") || content.contains("id=\"Shared_heading\""))
        return Result::Error;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_DocExamplesFilteredChildIsRoot)
{
    static constexpr std::string_view SOURCE = R"(/**
## Example heading
*/
)";

    ScopedDocTestDirectory directory("examples-filtered-child");
    if (!directory.ready())
        return Result::Error;

    const fs::path modulePath = directory.root() / "module.swg";
    const fs::path childPath  = directory.root() / "008_005_memory_and_atomic_intrinsics.swg";

    CommandLine cmdLine;
    cmdLine.command        = CommandKind::Doc;
    cmdLine.name           = "compiler_doc_filtered_child_test";
    cmdLine.docOutputDir   = directory.root();
    cmdLine.moduleFilePath = modulePath;
    cmdLine.modulePath     = directory.root();
    cmdLine.files.insert(childPath);
    CommandLineParser::refreshBuildCfg(cmdLine);

    FileSystem::IoErrorInfo moduleIoError;
    SWC_RESULT(FileSystem::writeBinaryFile(modulePath, nullptr, 0, moduleIoError));

    CompilerInstance compiler(ctx.global(), cmdLine);
    Unittest::registerTestSource(compiler, childPath, SOURCE);
    Command::sema(compiler);

    Runtime::BuildCfgGenDoc& genDoc = compiler.buildCfg().genDoc;
    genDoc.kind                     = Runtime::BuildCfgDocKind::Examples;
    genDoc.outputName               = runtimeString("examples-filtered-child");

    TaskContext                  compilerCtx(compiler);
    DocGenerator::GenerateResult generated;
    SWC_RESULT(DocGenerator(compilerCtx).generate(generated));

    std::string             content;
    FileSystem::IoErrorInfo ioError;
    SWC_RESULT(FileSystem::readTextFile(directory.root() / "examples-filtered-child.html", content, ioError));
    const size_t tocItem = content.find("<li><a href=\"#_008_005_memory_and_atomic_intrinsics_swg\">");
    if (tocItem == std::string::npos)
        return Result::Error;

    const size_t tocItemEnd = content.find("</li>", tocItem);
    if (tocItemEnd == std::string::npos || content.substr(tocItem, tocItemEnd - tocItem).contains("<ul>"))
        return Result::Error;

    if (!content.contains("<h2 id=\"_008_005_memory_and_atomic_intrinsics_swg\">Memory and Atomic Intrinsics</h2>"))
        return Result::Error;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_DocRuntimeExcludesPrivateDeclarations)
{
    const fs::path sourcePath = Unittest::makeTestSourcePath("Compiler", "DocRuntimeExcludesPrivateDeclarations");
    CommandLine    cmdLine;
    cmdLine.command = CommandKind::Doc;
    cmdLine.name    = "compiler_runtime_doc_test";
    cmdLine.files.insert(sourcePath);
    CommandLineParser::refreshBuildCfg(cmdLine);

    const uint64_t   errorsBefore = Stats::getNumErrors();
    CompilerInstance compiler(ctx.global(), cmdLine);
    Unittest::registerTestSource(compiler, sourcePath, "func runtimeDocFixture() {}\n");
    Command::sema(compiler);
    if (Stats::getNumErrors() != errorsBefore)
        return Result::Error;

    TaskContext          compilerCtx(compiler);
    std::vector<DocItem> items;
    DocApi::collectDocItems(compilerCtx, items, true);
    bool hasTask = false;
    for (const DocItem& item : items)
    {
        hasTask |= item.fullName == "Swag.Task";
        for (const std::string_view name : {"ParallelProfile", "parallelProfile", "recordParallelCost", "runParallelChunk", "taskEntry", "runTaskBody", "groupChildEntry"})
        {
            if (item.fullName == std::format("Swag.{}", name))
                return Result::Error;
        }
    }
    return hasTask ? Result::Continue : Result::Error;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_DocSourceLinksUseDeclarationLines)
{
    // The final declaration has no trailing newline: adding one to an already
    // one-based source line would link beyond the end of this file.
    static constexpr std::string_view SOURCE     = "#global public\nfunc first() {}\n\nfunc last() {}";
    const fs::path                    sourcePath = Unittest::makeTestSourcePath("Compiler", "DocSourceLinksUseDeclarationLines");
    ScopedDocTestDirectory            directory("source-lines");
    if (!directory.ready())
        return Result::Error;

    CommandLine cmdLine;
    cmdLine.command      = CommandKind::Doc;
    cmdLine.name         = "compiler_doc_lines_test";
    cmdLine.docOutputDir = directory.root();
    cmdLine.files.insert(sourcePath);
    CommandLineParser::refreshBuildCfg(cmdLine);

    const uint64_t   errorsBefore = Stats::getNumErrors();
    CompilerInstance compiler(ctx.global(), cmdLine);
    Unittest::registerTestSource(compiler, sourcePath, SOURCE);
    Command::sema(compiler);
    if (Stats::getNumErrors() != errorsBefore)
        return Result::Error;

    compiler.buildCfg().repoPath    = runtimeString("https://example.invalid/source");
    Runtime::BuildCfgGenDoc& genDoc = compiler.buildCfg().genDoc;
    genDoc.kind                     = Runtime::BuildCfgDocKind::Api;
    genDoc.outputName               = runtimeString("source-lines");

    TaskContext                  compilerCtx(compiler);
    DocGenerator::GenerateResult generated;
    const DocGenerator           generator(compilerCtx);
    SWC_RESULT(generator.generate(generated));

    std::string             content;
    FileSystem::IoErrorInfo ioError;
    SWC_RESULT(FileSystem::readTextFile(directory.root() / "source-lines.html", content, ioError));
    const std::string sourceUrl = std::format("https://example.invalid/source/{}#L", sourcePath.filename().generic_string());
    if (!content.contains(std::format("href=\"{}2\"", sourceUrl)) || !content.contains(std::format("href=\"{}4\"", sourceUrl)))
        return Result::Error;
    if (content.contains(std::format("href=\"{}3\"", sourceUrl)) || content.contains(std::format("href=\"{}5\"", sourceUrl)))
        return Result::Error;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_DocGeneratedSourceLinksUsePhysicalOrigins)
{
    ScopedDocTestDirectory directory("generated-source-links");
    if (!directory.ready())
        return Result::Error;

    static constexpr std::string_view SOURCE        = "#global public\nfunc ordinary() {}\n";
    const fs::path                    sourcePath    = directory.root() / "source.swg";
    const fs::path                    unlocatedPath = directory.root() / "unlocated.swgsrc";
    const fs::path                    locatedPath   = directory.root() / "located.swgsrc";
    FileSystem::IoErrorInfo           ioError;
    SWC_RESULT(FileSystem::writeBinaryFile(sourcePath, SOURCE.data(), SOURCE.size(), ioError));

    CommandLine cmdLine;
    cmdLine.command      = CommandKind::Doc;
    cmdLine.name         = "compiler_doc_origins_test";
    cmdLine.docOutputDir = directory.root();
    cmdLine.files.insert(sourcePath);
    cmdLine.files.insert(unlocatedPath);
    cmdLine.files.insert(locatedPath);
    CommandLineParser::refreshBuildCfg(cmdLine);

    const uint64_t   errorsBefore = Stats::getNumErrors();
    CompilerInstance compiler(ctx.global(), cmdLine);
    Unittest::registerTestSource(compiler, unlocatedPath, "#global public\nfunc unlocated() {}\n");
    Unittest::registerTestSource(compiler, locatedPath, "#global public\nfunc located() {}\n");
    Command::sema(compiler);
    if (Stats::getNumErrors() != errorsBefore)
        return Result::Error;

    SourceCodeRef origin;
    SourceView*   locatedView = nullptr;
    for (const SourceFile* file : compiler.files())
    {
        if (file->path() == sourcePath)
        {
            const SourceView& view = file->ast().srcView();
            for (uint32_t index = 0; index < view.numTokens(); ++index)
            {
                const TokenRef token(index);
                if (view.tokenString(token) == "ordinary")
                    origin = {.srcViewRef = view.ref(), .tokRef = token};
            }
        }
        if (file->path() == unlocatedPath || file->path() == locatedPath)
        {
            // Model the flags and provenance states produced by compileString and
            // #ast; the ordinary direct source is CustomSrc without SkipFmt.
            compiler.file(file->ref()).addFlag(FileFlagsE::CustomSrc | FileFlagsE::SkipFmt);
            if (file->path() == locatedPath)
                locatedView = &compiler.srcView(file->ast().srcView().ref());
        }
    }
    if (!origin.isValid() || !locatedView)
        return Result::Error;
    locatedView->setDebugSourceCodeRef(origin);

    compiler.buildCfg().repoPath    = runtimeString("https://example.invalid/source");
    Runtime::BuildCfgGenDoc& genDoc = compiler.buildCfg().genDoc;
    genDoc.kind                     = Runtime::BuildCfgDocKind::Api;
    genDoc.outputName               = runtimeString("generated-source-links");
    TaskContext                  compilerCtx(compiler);
    DocGenerator::GenerateResult generated;
    const DocGenerator           generator(compilerCtx);
    SWC_RESULT(generator.generate(generated));

    std::string content;
    SWC_RESULT(FileSystem::readTextFile(directory.root() / "generated-source-links.html", content, ioError));
    for (const std::string_view name : {"ordinary", "located", "unlocated"})
    {
        if (!content.contains(std::format("id=\"Compiler_doc_origins_test_{}\"", name)))
            return Result::Error;
    }
    if (content.contains(".swgsrc#L"))
        return Result::Error;
    if (countOccurrences(content, "href=\"https://example.invalid/source/source.swg#L2\"") != 2)
        return Result::Error;
}
SWC_TEST_END()

SWC_FILESYSTEM_TEST_BEGIN(Compiler_DocGeneratesPublicApiAndHonorsNoDoc)
{
    // The first declaration deliberately omits the blank comment line so this test
    // also proves that a malformed long description cannot flood summary tables.
    static constexpr std::string_view SOURCE      = R"(#global namespace DocApi
#global public

//! Format: Documentation generator fixture.
//! Supported: Explicit file comments marked for the module-wide documentation.
//! Not supported: Publishing neighboring ordinary comments implicitly.
// @LICENCE: LicenseRef-Documentation-Fixture
// Returns the next integer.
// The long description belongs only to the standalone symbol documentation.
func documented(value: s32)->s32
{
    return value + 1
}

// Source-order summary for an overloaded function.
func ordered(value: s32) { discard value }
func ordered(value: f32) { discard value }

// A small public value used to verify methods and anonymous storage.
//
// ## Example
//
// ```swag
// var counter: Counter
// ```
struct Counter
{
    public value: s32           // Current counter value.
    public next:  maybe *Counter // Optional next counter in a caller-owned chain.

    public using storage: union // Active numeric storage.
    {
        integer: s32
        decimal: f32
    }
}

impl Counter
{
    // Increase the counter by one.
    mtd increment()
    {
        .value += 1
    }
}

#[Swag.NoDoc]
struct HiddenOwner {}

impl HiddenOwner
{
    mtd hiddenOwnerMethod() {}
}

#[Swag.NoDoc]
enum HiddenMode
{
    Value
}

impl HiddenMode
{
    mtd hiddenEnumMethod() {}
}

// A value whose state can be reset.
interface Resettable
{
    // Reset the value to zero.
    mtd reset()
}

impl Resettable for Counter
{
    mtd impl reset()
    {
        .value = 0
    }
}

// A packed public coordinate.
#[Swag.Pack(1)]
struct PackedCoordinate
{
    public x: u8
}

// Selects a test mode.
enum TestMode
{
    Fast = 41 // Prefer lower latency.
    Full // Prefer complete coverage.
}

// These names collide with lexical generic parameters, never their bindings.
enum TestKey
{
    T
    K
}

// Keeps both generic type names local to this signature.
func genericSignature!{T, K}(value: T, other: K)->T { return value }

// An explicit enum reference still links to its real case.
func selectedKey(value: TestKey = TestKey.T) { discard value }

#[Swag.Opaque]
// An opaque public record.
struct OpaqueRecord
{
    implementationValue: u64
}

// A record whose implementation state is restricted.
struct RestrictedRecord
{
    public publicValue: u64 // Part of the API.

    // Read from anywhere, written only by the type: still part of the API.
    public readonly observedValue: u64

    internal moduleValue: u64 // Restricted to the module.
    private  ownedValue:  u64 // Restricted to the type.
    defaultValue: u64 // Restricted to the module by the default.
}

private namespace DocSignatureImplementation
{
    func read(value: s32)->s32 { return value }
}

// A short body must not appear in its declaration signature.
func forwarded(value: s32)->s32 => DocSignatureImplementation.read(value)

// A literal body is also omitted.
func literal()->s32 => 123456789

attr DocLabel(text: string)

// A generic record whose declaration is documented without a concrete instance.
struct GenericBox!{T}
{
    public zeta: T // Last field alphabetically.

    // Stored value.
    //
    // ## Semantics
    //
    // The detailed field description remains with its owner.
    public value: T

    public alpha: T // First field alphabetically.
    public readonly
    {
        inWeight: T
        interpolation: T
    }
    #[Swag.NoDoc]
    hiddenByAttribute: T
    #[Swag.NoDoc]
    const SECRET = 1
    private hidden: T
}

impl GenericBox
{
    // Returns the stored value.
    mtd get()->T
    {
        return .value
    }

    #[Swag.NoDoc]
    mtd hiddenMethod() {}

    #[Swag.Inline]
    #[Swag.NoDoc]
    mtd hiddenAfterInline() {}

    #[DocLabel("]")]
    #[Swag.NoDoc]
    mtd hiddenAfterBracket() {}

    // Attribute arguments do not name documentation attributes.
    #[DocLabel("Swag.NoDoc")]
    mtd visibleWithLabel() {}
}

// Keep this compiler-only helper out of the API page.
#[Swag.NoDoc]
func hidden(value: s32)->s32
{
    return value
}
)";
    static constexpr std::string_view OUTPUT_NAME = "doc-test";
    static constexpr std::string_view TITLE       = "Documentation Test";

    ScopedDocTestDirectory directory("public-api");
    if (!directory.ready())
        return Result::Error;

    const fs::path sourcePath = Unittest::makeTestSourcePath("Compiler", "DocGeneratesPublicApiAndHonorsNoDoc");

    CommandLine cmdLine;
    cmdLine.command      = CommandKind::Doc;
    cmdLine.name         = "compiler_doc_test";
    cmdLine.docOutputDir = directory.root();
    cmdLine.files.insert(sourcePath);
    CommandLineParser::refreshBuildCfg(cmdLine);

    const uint64_t   errorsBefore = Stats::getNumErrors();
    CompilerInstance compiler(ctx.global(), cmdLine);
    Unittest::registerTestSource(compiler, sourcePath, SOURCE);
    Command::sema(compiler);
    if (Stats::getNumErrors() != errorsBefore)
        return Result::Error;

    Runtime::BuildCfgGenDoc& genDoc = compiler.buildCfg().genDoc;
    genDoc.kind                     = Runtime::BuildCfgDocKind::Api;
    genDoc.outputName               = runtimeString(OUTPUT_NAME);
    genDoc.titleContent             = runtimeString(TITLE);

    TaskContext                  compilerCtx(compiler);
    DocGenerator::GenerateResult generated;
    const DocGenerator           generator(compilerCtx);
    SWC_RESULT(generator.generate(generated));

    const fs::path          outputPath = directory.root() / "doc-test.html";
    std::string             content;
    FileSystem::IoErrorInfo ioError;
    SWC_RESULT(FileSystem::readTextFile(outputPath, content, ioError));
    // Unused runtime methods still need canonical targets for their documentation
    // links. Hidden scheduler types must not acquire links from imported symbols.
    std::string runtimeContent;
    SWC_RESULT(FileSystem::readTextFile(directory.root() / "swag.runtime.html", runtimeContent, ioError));
    for (const std::string_view name : {"AtomicFlag_reset", "Condition_wait", "Semaphore_setPermits", "Task_submit", "Task_wait", "TaskGroup_cancel"})
    {
        if (!runtimeContent.contains(std::format("id=\"Swag_{}\"", name)))
            return Result::Error;
    }
    for (const std::string_view name : {"ParallelChunk", "Scheduler", "WorkNode"})
    {
        if (runtimeContent.contains(std::format("href=\"swag.runtime.html#Swag_{}\"", name)))
            return Result::Error;
    }
    if (!content.contains("<h2 id=\"file-documentation\">File documentation</h2>") ||
        !content.contains("<p>Format: Documentation generator fixture. Supported: Explicit file comments marked for the module-wide documentation. Not supported: Publishing neighboring ordinary comments implicitly.</p>"))
        return Result::Error;
    if (countOccurrences(content, "Format: Documentation generator fixture.") != 1)
        return Result::Error;
    if (content.contains("LicenseRef-Documentation-Fixture"))
        return Result::Error;
    if (!content.contains("documented") || !content.contains("Returns the next integer.") || !content.contains("The long description belongs only to the standalone symbol documentation."))
        return Result::Error;
    const size_t documentedSummary = content.find("href=\"#Compiler_doc_test_DocApi_documented\"");
    const size_t documentedRowEnd  = content.find("</tr>", documentedSummary);
    const size_t documentedDetail  = content.find("The long description belongs only to the standalone symbol documentation.");
    if (documentedSummary == std::string::npos || documentedRowEnd == std::string::npos || documentedDetail == std::string::npos || documentedDetail < documentedRowEnd)
        return Result::Error;
    if (!content.contains("id=\"Compiler_doc_test_DocApi_Counter_increment\"") || !content.contains("Increase the counter by one."))
        return Result::Error;
    if (content.contains("HiddenOwner") || content.contains("hiddenOwnerMethod") || content.contains("HiddenMode") || content.contains("hiddenEnumMethod"))
        return Result::Error;
    if (runtimeContent.contains("ErrorCapture") || !runtimeContent.contains("id=\"Swag_Error_capture\""))
        return Result::Error;
    if (!content.contains("id=\"Compiler_doc_test_DocApi_Resettable_reset\"") || !content.contains("Reset the value to zero."))
        return Result::Error;
    if (content.contains("Counter.Resettable.reset"))
        return Result::Error;
    if (!content.contains("<p>A packed public coordinate.</p>"))
        return Result::Error;
    if (!content.contains("<h3>Cases</h3>") || !content.contains("Prefer lower latency."))
        return Result::Error;
    if (content.contains(">41<"))
        return Result::Error;
    if (!content.contains("href=\"#Compiler_doc_test_DocApi_Counter\">Counter</a>"))
        return Result::Error;
    if (!content.contains("id=\"namespace_Compiler_doc_test_DocApi\"") || !content.contains("Public API declared directly in"))
        return Result::Error;

    // A namespace can be reopened from several files, so its merged symbol has no canonical
    // declaration site. Rendering it as a runtime item must not expose whichever source happened
    // to finish sema last.
    if (compiler.files().empty())
        return Result::Error;
    DocApiDocument runtimeNamespaceDocument;
    DocItem        runtimeNamespaceItem;
    runtimeNamespaceItem.kind        = DocItemKind::Namespace;
    runtimeNamespaceItem.fullName    = "Compiler_doc_test.DocApi";
    runtimeNamespaceItem.displayName = "Compiler_doc_test.DocApi";
    runtimeNamespaceItem.overloads.push_back({.file = compiler.files().front(), .sourceLine = 1});
    runtimeNamespaceDocument.items.push_back(std::move(runtimeNamespaceItem));
    DocApi::renderApiDocument(compilerCtx, runtimeNamespaceDocument, {}, true);
    const size_t namespaceItemStart = runtimeNamespaceDocument.content.find("<div class=\"api-item api-item-namespace\">");
    const size_t namespaceItemEnd   = runtimeNamespaceDocument.content.find("</div>", namespaceItemStart);
    if (namespaceItemStart == std::string_view::npos || namespaceItemEnd == std::string_view::npos ||
        runtimeNamespaceDocument.content.find("api-item-title-src-ref", namespaceItemStart) < namespaceItemEnd)
        return Result::Error;

    const size_t counterItem    = content.find("id=\"Compiler_doc_test_DocApi_Counter\"");
    const size_t counterSummary = content.find("id=\"Compiler_doc_test_DocApi_Counter_methods\"", counterItem);
    const size_t counterMethod  = content.find("id=\"Compiler_doc_test_DocApi_Counter_increment\"");
    const size_t opaqueItem     = content.find("id=\"Compiler_doc_test_DocApi_OpaqueRecord\"");
    if (counterItem == std::string::npos || counterSummary == std::string::npos || counterMethod == std::string::npos || opaqueItem == std::string::npos || counterSummary < counterItem || counterSummary > opaqueItem || counterMethod < opaqueItem)
        return Result::Error;
    if (content.contains("api-method-details") || !content.contains("Counter.increment"))
        return Result::Error;
    if (content.contains(">implementationValue<"))
        return Result::Error;

    // A field restricted to its module or its type is not API, so it stays off the page, and a
    // field that says nothing is restricted by the default; a read-only field is API for reading,
    // so it stays on it.
    if (content.contains(">moduleValue<") || content.contains(">ownedValue<") || content.contains(">defaultValue<"))
        return Result::Error;
    if (!content.contains(">publicValue<") || !content.contains(">observedValue<"))
        return Result::Error;

    // Only selectedKey's explicit enum value links to T; generic bindings stay local.
    static constexpr std::string_view KEY_LINK = "href=\"#Compiler_doc_test_DocApi_TestKey_T\">T</a>";
    if (countOccurrences(content, KEY_LINK) != 1 ||
        content.contains("href=\"#Compiler_doc_test_DocApi_TestKey_K\">K</a>"))
        return Result::Error;
    if (!content.contains("id=\"Compiler_doc_test_DocApi_TestKey_T\"") ||
        !content.contains("id=\"Compiler_doc_test_DocApi_TestKey_K\""))
        return Result::Error;
    const size_t selectedKeyItem = content.find("id=\"Compiler_doc_test_DocApi_selectedKey\"");
    const size_t selectedKeyEnd  = content.find("</section>", selectedKeyItem);
    const size_t selectedKeyLink = content.find(KEY_LINK, selectedKeyItem);
    if (selectedKeyItem == std::string::npos || selectedKeyEnd == std::string::npos || selectedKeyLink >= selectedKeyEnd)
        return Result::Error;

    // Generic roots publish their fields and methods even when no concrete instance exists.
    const size_t genericItem     = content.find("id=\"Compiler_doc_test_DocApi_GenericBox\"");
    const size_t genericFields   = content.find("<h3>Fields</h3>", genericItem);
    const size_t genericAlpha    = content.find(">alpha<", genericFields);
    const size_t genericInterp   = content.find(">interpolation<", genericFields);
    const size_t genericInWeight = content.find(">inWeight<", genericFields);
    const size_t genericValue    = content.find(">value</a>", genericFields);
    const size_t genericZeta     = content.find(">zeta<", genericFields);
    const size_t genericTableEnd = content.find("</table>", genericFields);
    const size_t genericDetail   = content.find("The detailed field description remains with its owner.", genericTableEnd);
    const size_t genericHeading  = content.find("id=\"Compiler_doc_test_DocApi_GenericBox_value_Semantics\"", genericTableEnd);
    const size_t genericMethod   = content.find("id=\"Compiler_doc_test_DocApi_GenericBox_get\"");
    if (genericItem == std::string::npos || genericFields == std::string::npos || genericAlpha == std::string::npos || genericInterp == std::string::npos || genericInWeight == std::string::npos || genericValue == std::string::npos || genericZeta == std::string::npos || genericTableEnd == std::string::npos || genericDetail == std::string::npos || genericHeading == std::string::npos || genericMethod == std::string::npos)
        return Result::Error;
    if (!(genericAlpha < genericInterp && genericInterp < genericInWeight && genericInWeight < genericValue && genericValue < genericZeta && genericZeta < genericTableEnd) || genericDetail < genericTableEnd)
        return Result::Error;
    if (content.contains(">hidden<") || content.contains("hiddenByAttribute") || content.contains("hiddenMethod") || content.contains("hiddenAfterInline") || content.contains("hiddenAfterBracket") || content.contains("SECRET"))
        return Result::Error;
    if (!content.contains("id=\"Compiler_doc_test_DocApi_GenericBox_visibleWithLabel\""))
        return Result::Error;
    if (content.contains("DocSignatureImplementation") || content.contains("123456789") || content.contains("=&gt;"))
        return Result::Error;
    if (!content.contains("id=\"Compiler_doc_test_DocApi_forwarded\"") || !content.contains("id=\"Compiler_doc_test_DocApi_literal\""))
        return Result::Error;

    if (content.contains("id=\"Example\"") || !content.contains("Compiler_doc_test_DocApi_Counter_0_Example"))
        return Result::Error;
    if (content.contains("__anonymous_"))
        return Result::Error;
    if (!content.contains("<p>Active numeric storage.</p>"))
        return Result::Error;
    if (content.contains(">hidden<") || content.contains("func hidden"))
        return Result::Error;
    const size_t orderedItem    = content.find("id=\"Compiler_doc_test_DocApi_ordered\"");
    const size_t orderedSummary = content.find("<p>Source-order summary for an overloaded function.</p>", orderedItem);
    const size_t orderedCode    = content.find("<div class=\"code-block\"", orderedItem);
    const size_t nextItem       = content.find("<div class=\"api-item ", orderedItem + 1);
    if (orderedItem == std::string::npos || orderedSummary == std::string::npos || orderedCode == std::string::npos || orderedSummary > orderedCode || (nextItem != std::string::npos && orderedCode > nextItem))
        return Result::Error;
    if (!content.contains(R"(<link rel="stylesheet" type="text/css" href="style.css">)"))
        return Result::Error;

    // A page owns everything it needs. It carries exactly one script, the one that searches the
    // index printed below it, and that script is inline: it asks for no second file.
    if (countOccurrences(content, "<script") != 1 || !content.contains("<script>") || content.contains("<?php"))
        return Result::Error;
    if (!content.contains(R"("s|Compiler_doc_test.DocApi.Counter|Compiler_doc_test_DocApi_Counter|A small public value used to verify methods and anonymous storage.")"))
        return Result::Error;
    if (!content.contains(R"("n|Compiler_doc_test.DocApi|namespace_Compiler_doc_test_DocApi|")"))
        return Result::Error;
    if (!content.contains(R"("v|Compiler_doc_test.DocApi.GenericBox.value|Compiler_doc_test_DocApi_GenericBox_value|Stored value.")") ||
        !content.contains(R"("k|Compiler_doc_test.DocApi.TestMode.Fast|Compiler_doc_test_DocApi_TestMode_Fast|Prefer lower latency.")") ||
        !content.contains(R"("f|Compiler_doc_test.DocApi.GenericBox.get|Compiler_doc_test_DocApi_GenericBox_get|Returns the stored value.")"))
        return Result::Error;

    // The kind of a symbol drives its accent, in the card and in the summary tables.
    if (!content.contains("<div class=\"api-item api-item-struct\">") || !content.contains("class=\"kind-chip kind-struct\""))
        return Result::Error;

    // The sidebar indexes every documented symbol so a reader never has to guess a spelling.
    if (!content.contains("<details class=\"toc-group\"") || !content.contains("<ul class=\"toc-symbols\">") || !content.contains("<span class=\"toc-label\">"))
        return Result::Error;

    const fs::path stylesheetPath = directory.root() / "style.css";
    SWC_RESULT(FileSystem::readTextFile(stylesheetPath, content, ioError));
    if (!content.contains(".site-header") || !content.contains(".code-block") || !content.contains(".search-panel"))
        return Result::Error;
    if (!content.contains("--swag-measure: 120ch;"))
        return Result::Error;
    if (!content.contains(".right {\n    min-width: 0;\n    /* Resolve the character measure once with the prose font.") || !content.contains("width: min(100%, var(--swag-measure));"))
        return Result::Error;
    if (!content.contains(".right p {\n    width: 100%;\n    max-width: 100%;\n    text-wrap: pretty;") || !content.contains(".container table,\n.code-block,\n.blockquote {\n    width: 100%;\n    max-width: 100%;"))
        return Result::Error;
    if (!content.contains("border-radius: 4px;") || !content.contains(".api-member-details") || !content.contains("clip-path: polygon(0 0, calc(100% - 18px)") || content.contains("scroll-behavior: smooth"))
        return Result::Error;
    if (!content.contains("--swag-rail-width: 328px;") || !content.contains("--swag-rail-width: 272px;") || !content.contains("overflow-x: hidden;") || !content.contains("text-overflow: ellipsis;"))
        return Result::Error;
}
SWC_TEST_END()

SWC_END_NAMESPACE();

#endif
