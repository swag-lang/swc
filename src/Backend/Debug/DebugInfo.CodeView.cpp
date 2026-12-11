#include "pch.h"
#include "Backend/Debug/DebugInfo.CodeView.h"
#include "Backend/BinaryPatch.h"
#include "Backend/Debug/DebugPath.h"
#include "Backend/Debug/Records.CodeView.h"
#include "Backend/Linker/Format.COFF.h"
#include "Backend/Micro/MachineCode.h"
#include "Backend/Native/NativeNames.h"
#include "Backend/Runtime.h"
#include "Backend/RuntimeName.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Constant/ConstantValue.h"
#include "Compiler/Sema/Symbol/Symbol.Enum.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Type/TypeInfo.h"
#include "Compiler/SourceFile.h"
#include "Main/Command/CommandLine.h"
#include "Main/CompilerInstance.h"
#include "Main/Version.h"
#include "Support/Core/PointerSet.h"
#include "Support/Math/ApFloat.h"
#include "Support/Math/ApsInt.h"
#include "Support/Math/Hash.h"
#include "Support/Math/Helpers.h"
#include "Support/Os/Os.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

// ReSharper disable IdentifierTypo
// ReSharper disable StringLiteralTypo

namespace
{
    constexpr uint16_t K_S_CONSTANT = 0x1107;

    // CodeView type records store their length in a uint16_t, so a single record (e.g. a field list)
    // cannot exceed 0xFFFF bytes. Field lists that would overflow are split into several records
    // chained with LF_INDEX. Match cl.exe/LLVM and cap below the hard limit to leave room for the
    // trailing LF_INDEX (8 bytes) and end-of-record padding.
    constexpr uint32_t K_CV_FIELDLIST_MAX_RECORD = 0xFF00;

    constexpr uint32_t K_CV_FIRST_NONPRIM = 0x1000;

    constexpr uint32_t K_T_VOID    = 0x0003;
    constexpr uint32_t K_T_PVOID64 = 0x0603;
    constexpr uint32_t K_T_BOOL08  = 0x0030;
    constexpr uint32_t K_T_SHORT   = 0x0011;
    constexpr uint32_t K_T_USHORT  = 0x0021;
    constexpr uint32_t K_T_CHAR    = 0x0070;
    constexpr uint32_t K_T_UCHAR   = 0x0020;
    constexpr uint32_t K_T_INT4    = 0x0074;
    constexpr uint32_t K_T_UINT4   = 0x0075;
    constexpr uint32_t K_T_INT8    = 0x0013;
    constexpr uint32_t K_T_UINT8   = 0x0023;
    constexpr uint32_t K_T_REAL32  = 0x0040;
    constexpr uint32_t K_T_REAL64  = 0x0041;

    constexpr uint8_t  K_CV_CALL_NEAR_C          = 0x00;
    constexpr uint16_t K_CV_TYPE_MOD_CONST       = 0x0001;
    constexpr uint16_t K_CV_MEMBER_ACCESS_PUBLIC = 0x0003;

    constexpr uint32_t K_CV_PTR_ATTR_NEAR64 = 0x0000000C;
    constexpr uint32_t K_CV_FRAMEPROC_FLAGS = 0x00114200;

    constexpr uint16_t K_CHKSUM_TYPE_NONE   = 0x00;
    constexpr uint8_t  K_CHKSUM_TYPE_SHA256 = 0x03; // CV_SourceChksum_t::CHKSUM_TYPE_SHA_256

    constexpr uint32_t K_CV_LINE_STATEMENT_BIT = 0x80000000u;

    constexpr uint16_t K_CV_ENCODED_FRAME_NONE = 0x0000;
    constexpr uint16_t K_CV_ENCODED_FRAME_RSP  = 0x0001;
    constexpr uint16_t K_CV_ENCODED_FRAME_RBP  = 0x0002;

    constexpr uint16_t K_CV_NUMERIC_LEAF      = 0x8000;
    constexpr uint16_t K_LF_CHAR_NUMERIC      = 0x8000;
    constexpr uint16_t K_LF_SHORT_NUMERIC     = 0x8001;
    constexpr uint16_t K_LF_USHORT_NUMERIC    = 0x8002;
    constexpr uint16_t K_LF_LONG_NUMERIC      = 0x8003;
    constexpr uint16_t K_LF_ULONG_NUMERIC     = 0x8004;
    constexpr uint16_t K_LF_QUADWORD_NUMERIC  = 0x8009;
    constexpr uint16_t K_LF_UQUADWORD_NUMERIC = 0x800A;

    constexpr uint16_t K_CV_REG_RAX = 328;
    constexpr uint16_t K_CV_REG_RBX = 329;
    constexpr uint16_t K_CV_REG_RCX = 330;
    constexpr uint16_t K_CV_REG_RDX = 331;
    constexpr uint16_t K_CV_REG_RSI = 332;
    constexpr uint16_t K_CV_REG_RDI = 333;
    constexpr uint16_t K_CV_REG_RBP = 334;
    constexpr uint16_t K_CV_REG_RSP = 335;
    constexpr uint16_t K_CV_REG_R8  = 336;
    constexpr uint16_t K_CV_REG_R9  = 337;
    constexpr uint16_t K_CV_REG_R10 = 338;
    constexpr uint16_t K_CV_REG_R11 = 339;
    constexpr uint16_t K_CV_REG_R12 = 340;
    constexpr uint16_t K_CV_REG_R13 = 341;
    constexpr uint16_t K_CV_REG_R14 = 342;
    constexpr uint16_t K_CV_REG_R15 = 343;

    struct LineEntry
    {
        uint32_t codeOffset = 0;
        uint32_t line       = 0;
    };

    struct LineBlock
    {
        Utf8                   fileName;
        const SourceFile*      sourceFile = nullptr; // source of the file's content checksum
        std::vector<LineEntry> entries;
    };

    struct InlineLocation
    {
        const SourceFile* file                                    = nullptr;
        uint32_t          line                                    = 0;
        bool              operator==(const InlineLocation&) const = default;
    };

    struct InlineLineRange
    {
        uint32_t       start = 0;
        uint32_t       end   = 0;
        InlineLocation location;
    };

    struct InlineSite
    {
        const SymbolFunction*        callee = nullptr;
        InlineLocation               declaration;
        InlineLocation               call;
        uint32_t                     parent = 0;
        std::vector<InlineLineRange> ranges;
    };

    struct FunctionLines
    {
        std::vector<LineBlock> blocks;
        std::vector<InlineSite> inlineSites;
    };

    struct StringTableBuilder
    {
        uint32_t insert(const Utf8& value)
        {
            if (value.empty())
                return 0;

            const auto [it, inserted] = offsets.try_emplace(value, size);
            if (!inserted)
                return it->second;

            const uint32_t offset = size;
            entries.push_back(it->first.view());
            size += static_cast<uint32_t>(value.size()) + 1;
            return offset;
        }

        void commit(ByteArray& outBytes) const
        {
            outBytes.pushBack(std::byte{0});
            for (const std::string_view entry : entries)
                outBytes.appendCString(entry);
        }

        // Map keys own the bytes and remain stable across insertions and rehashes.
        uint32_t                           size = 1;
        std::unordered_map<Utf8, uint32_t> offsets;
        std::vector<std::string_view>      entries;
    };

    struct FileChecksumBuilder
    {
        uint32_t insert(const TaskContext& ctx, const Utf8& fileName, const uint32_t stringOffset, const SourceFile* sourceFile)
        {
            const auto [it, inserted] = offsets.try_emplace(fileName, size);
            if (!inserted)
                return it->second;

            const uint32_t entryOffset = size;
            Entry          entry;
            entry.stringOffset = stringOffset;
            // A SHA-256 content checksum lets debuggers/profilers (and modern Visual Studio, which rejects
            // MD5 and refuses to show source without a checksum it trusts) verify and load the matching source.
            if (sourceFile)
            {
                const std::array<uint8_t, 32> hash = ctx.compiler().sourceFileChecksum(*sourceFile);
                entry.checksumKind                 = K_CHKSUM_TYPE_SHA256;
                entry.checksumSize                 = static_cast<uint8_t>(hash.size());
                std::memcpy(entry.checksum.data(), hash.data(), hash.size());
            }
            entries.push_back(entry);
            size += Math::alignUpU32(6 + entry.checksumSize, 4);
            return entryOffset;
        }

        void commit(ByteArray& outBytes) const
        {
            for (const Entry& entry : entries)
            {
                outBytes.appendLe32(entry.stringOffset);
                outBytes.pushBack(static_cast<std::byte>(entry.checksumSize));
                outBytes.pushBack(static_cast<std::byte>(entry.checksumKind));
                outBytes.append(std::span{entry.checksum.data(), entry.checksumSize});

                const uint32_t recordSize = 6 + entry.checksumSize;
                const uint32_t padBytes   = Math::alignUpU32(recordSize, 4) - recordSize;
                for (uint32_t i = 0; i < padBytes; ++i)
                    outBytes.pushBack(std::byte{0});
            }
        }

        struct Entry
        {
            uint32_t                  stringOffset = 0;
            uint8_t                   checksumKind = K_CHKSUM_TYPE_NONE;
            uint8_t                   checksumSize = 0;
            std::array<std::byte, 32> checksum{};
        };

        uint32_t                           size = 0;
        std::unordered_map<Utf8, uint32_t> offsets;
        std::vector<Entry>                 entries;
    };

    const char* sectionBaseSymbolName(const Utf8& sectionName)
    {
        if (sectionName == ".rdata")
            return K_R_DATA_BASE_SYMBOL;
        if (sectionName == ".data")
            return K_DATA_BASE_SYMBOL;
        if (sectionName == ".bss")
            return K_BSS_BASE_SYMBOL;
        return nullptr;
    }

    void addSecrelAndSectionRelocations(NativeSectionData& section, const Utf8& symbolName, uint32_t offRelocOffset, uint32_t segRelocOffset, uint64_t addend = 0)
    {
        NativeSectionRelocation offReloc;
        offReloc.offset     = offRelocOffset;
        offReloc.symbolName = symbolName;
        offReloc.addend     = addend;
        offReloc.kind       = NativeRelocationKind::SectionOffset32;
        section.relocations.push_back(offReloc);

        NativeSectionRelocation segReloc;
        segReloc.offset     = segRelocOffset;
        segReloc.symbolName = symbolName;
        segReloc.addend     = 0;
        segReloc.kind       = NativeRelocationKind::SectionIndex16;
        section.relocations.push_back(segReloc);
    }

    void writeCString(ByteArray& bytes, const Utf8& value)
    {
        bytes.appendCString(value.view());
    }

    void writeEncodedUnsigned(ByteArray& bytes, const uint64_t value)
    {
        if (value < K_CV_NUMERIC_LEAF)
        {
            bytes.appendLe16(static_cast<uint16_t>(value));
            return;
        }

        if (value <= std::numeric_limits<uint16_t>::max())
        {
            bytes.appendLe16(K_LF_USHORT_NUMERIC);
            bytes.appendLe16(static_cast<uint16_t>(value));
            return;
        }

        if (value <= std::numeric_limits<uint32_t>::max())
        {
            bytes.appendLe16(K_LF_ULONG_NUMERIC);
            bytes.appendLe32(static_cast<uint32_t>(value));
            return;
        }

        bytes.appendLe16(K_LF_UQUADWORD_NUMERIC);
        bytes.appendLe64(value);
    }

    void writeEncodedSigned(ByteArray& bytes, const int64_t value)
    {
        if (value >= 0 && std::cmp_less(value, K_CV_NUMERIC_LEAF))
        {
            bytes.appendLe16(static_cast<uint16_t>(value));
            return;
        }

        if (value >= std::numeric_limits<int8_t>::min() && value <= std::numeric_limits<int8_t>::max())
        {
            bytes.appendLe16(K_LF_CHAR_NUMERIC);
            bytes.pushBack(static_cast<std::byte>(static_cast<uint8_t>(value)));
            return;
        }

        if (value >= std::numeric_limits<int16_t>::min() && value <= std::numeric_limits<int16_t>::max())
        {
            bytes.appendLe16(K_LF_SHORT_NUMERIC);
            bytes.appendLe16(static_cast<uint16_t>(static_cast<int16_t>(value)));
            return;
        }

        if (value >= std::numeric_limits<int32_t>::min() && value <= std::numeric_limits<int32_t>::max())
        {
            bytes.appendLe16(K_LF_LONG_NUMERIC);
            bytes.appendLe32(static_cast<uint32_t>(static_cast<int32_t>(value)));
            return;
        }

        bytes.appendLe16(K_LF_QUADWORD_NUMERIC);
        bytes.appendLe64(static_cast<uint64_t>(value));
    }

    uint32_t beginRecord(ByteArray& bytes, const uint16_t type)
    {
        const uint32_t offset = static_cast<uint32_t>(bytes.size());
        bytes.appendLe16(0);
        bytes.appendLe16(type);
        return offset;
    }

    void endRecord(ByteArray& bytes, const uint32_t recordOffset)
    {
        const uint16_t recordLength = static_cast<uint16_t>(bytes.size() - recordOffset - sizeof(uint16_t));
        BinaryPatch::write<uint16_t>(bytes, recordOffset, recordLength);
    }

    void endTypeRecord(ByteArray& bytes, const uint32_t recordOffset)
    {
        const uint32_t rawRecordSize = static_cast<uint32_t>(bytes.size()) - recordOffset;
        const uint32_t padBytes      = Math::alignUpU32(rawRecordSize, 4) - rawRecordSize;
        for (uint32_t i = padBytes; i > 0; --i)
            bytes.pushBack(static_cast<std::byte>(0xF0u + i));

        endRecord(bytes, recordOffset);
    }

    uint32_t beginSubsection(ByteArray& bytes, const uint32_t type)
    {
        bytes.appendLe32(type);
        const uint32_t lenOffset = static_cast<uint32_t>(bytes.size());
        bytes.appendLe32(0);
        return lenOffset;
    }

    void endSubsection(ByteArray& bytes, const uint32_t lenOffset)
    {
        const uint32_t payloadOffset = lenOffset + sizeof(uint32_t);
        const uint32_t payloadSize   = static_cast<uint32_t>(bytes.size()) - payloadOffset;
        BinaryPatch::write<uint32_t>(bytes, lenOffset, payloadSize);
        bytes.align(4);
    }

    uint16_t codeViewRegister(const MicroReg reg)
    {
        if (!reg.isValid() || !reg.isInt())
            return 0;

        switch (reg.index())
        {
            case 0:
                return K_CV_REG_RAX;
            case 1:
                return K_CV_REG_RBX;
            case 2:
                return K_CV_REG_RCX;
            case 3:
                return K_CV_REG_RDX;
            case 4:
                return K_CV_REG_RSP;
            case 5:
                return K_CV_REG_RBP;
            case 6:
                return K_CV_REG_RSI;
            case 7:
                return K_CV_REG_RDI;
            case 8:
                return K_CV_REG_R8;
            case 9:
                return K_CV_REG_R9;
            case 10:
                return K_CV_REG_R10;
            case 11:
                return K_CV_REG_R11;
            case 12:
                return K_CV_REG_R12;
            case 13:
                return K_CV_REG_R13;
            case 14:
                return K_CV_REG_R14;
            case 15:
                return K_CV_REG_R15;
            default:
                return 0;
        }
    }

    uint16_t frameProcBaseRegEncoding(const MicroReg reg)
    {
        if (!reg.isValid())
            return K_CV_ENCODED_FRAME_NONE;
        if (reg == MicroReg::intReg(4))
            return K_CV_ENCODED_FRAME_RSP;
        if (reg == MicroReg::intReg(5))
            return K_CV_ENCODED_FRAME_RBP;
        return K_CV_ENCODED_FRAME_NONE;
    }

    uint32_t compileFlags(const Runtime::BuildCfgBackend& backend)
    {
        uint32_t value = CodeViewRecords::K_CV_CFL_CXX;
        if (!backend.debugInfo)
            value |= 1u << 9;
        return value;
    }

    Utf8 compilerVersionString()
    {
        return std::format("swc {}.{}.{}", SWC_VERSION, SWC_REVISION, SWC_BUILD_NUM);
    }

    Utf8 primarySourcePath(const std::vector<FunctionLines>& functionLines)
    {
        for (const FunctionLines& functionLine : functionLines)
        {
            for (const LineBlock& block : functionLine.blocks)
            {
                if (!block.fileName.empty())
                    return block.fileName;
            }
        }

        return {};
    }

    Utf8 primarySourcePath(const DebugInfoObjectRequest& request)
    {
        Utf8 firstSource;
        for (const DebugInfoFunctionRecord& function : request.functions)
        {
            if (!function.machineCode)
                continue;

            for (const auto& range : function.machineCode->debugSourceRanges)
            {
                if (!range.debugSourceInfo.isStepVisible())
                    continue;

                MachineCode::ResolvedDebugSourceRange resolvedRange;
                if (!MachineCode::tryResolveDebugSourceRange(*request.ctx, resolvedRange, range))
                    continue;
                if (!resolvedRange.source.sourceFile)
                    continue;

                const SourceFile* sourceFile = resolvedRange.source.sourceFile;
                const Utf8        path       = DebugPath::normalizedString(sourceFile->path());
                if (!sourceFile->isRuntime())
                    return path;
                if (firstSource.empty())
                    firstSource = path;
            }
        }

        return firstSource;
    }

    Utf8 buildInfoCurrentDirectory(const DebugInfoObjectRequest& request, const Utf8& primarySource)
    {
        if (!primarySource.empty())
            return DebugPath::normalizedString(fs::path(primarySource.c_str()).parent_path());

        if (!request.objectPath.empty())
            return DebugPath::normalizedString(request.objectPath.parent_path());

        std::error_code ec;
        const fs::path  currentPath = fs::current_path(ec);
        if (ec)
            return {};

        return DebugPath::normalizedString(currentPath);
    }

    Utf8 buildInfoCommandLine(const TaskContext& ctx)
    {
        return std::format("{} --build-cfg {} --artifact-kind {} --arch {}", DebugPath::normalizedString(Os::getExeFullName()), ctx.cmdLine().buildCfg, backendKindName(ctx.compiler().buildCfg().backendKind), targetArchName(ctx.cmdLine().targetArch));
    }

    InlineLocation resolveInlineLocation(const TaskContext& ctx, const SourceCodeRef& code)
    {
        ResolvedDebugSourceInfo resolved;
        if (!tryResolveDebugSourceInfo(ctx, resolved, {.sourceCodeRef = code}) || !resolved.codeRange.line)
            return {};
        return {.file = resolved.sourceFile, .line = std::min(resolved.codeRange.line, 0x00FFFFFFu)};
    }

    void collectInlineSites(const TaskContext& ctx, FunctionLines& lines, const MachineCode& code)
    {
        lines.inlineSites.reserve(code.debugInlineSites.size());
        for (const DebugInlineSite& site : code.debugInlineSites)
        {
            InlineSite& entry = lines.inlineSites.emplace_back();
            entry.parent      = site.parent;
            if (entry.parent && !lines.inlineSites[entry.parent - 1].callee)
                entry.parent = lines.inlineSites[entry.parent - 1].parent;
            if (!site.callee)
                continue;

            entry.declaration = resolveInlineLocation(ctx, site.callee->codeRefIfDeclared());
            entry.call        = resolveInlineLocation(ctx, site.callSite);
            if (entry.declaration.file && entry.call.file)
                entry.callee = site.callee;
        }
    }

    InlineLocation appendInlineLineRanges(FunctionLines& lines, const EncoderDebugSourceRange& range, InlineLocation location)
    {
        // A parent inline frame points to the call site of its immediate child; the
        // physical caller's line table likewise points to the outermost inline call.
        for (uint32_t index = range.debugSourceInfo.inlineSite; index;)
        {
            SWC_ASSERT(index <= lines.inlineSites.size());
            InlineSite& site = lines.inlineSites[index - 1];
            if (site.callee)
            {
                auto& ranges = site.ranges;
                if (!ranges.empty() && ranges.back().end == range.codeStartOffset && ranges.back().location == location)
                    ranges.back().end = range.codeEndOffset;
                else
                    ranges.push_back({range.codeStartOffset, range.codeEndOffset, location});
                location = site.call;
            }
            index = site.parent;
        }
        return location;
    }

    FunctionLines collectFunctionLines(const TaskContext& ctx, const MachineCode& code, const SourceFile* primarySource = nullptr)
    {
        FunctionLines result;
        collectInlineSites(ctx, result, code);
        size_t        currentBlock = std::numeric_limits<size_t>::max();
        Utf8          currentFileName;

        for (const auto& range : code.debugSourceRanges)
        {
            if (!range.debugSourceInfo.isStepVisible())
                continue;

            MachineCode::ResolvedDebugSourceRange resolvedRange;
            if (!MachineCode::tryResolveDebugSourceRange(ctx, resolvedRange, range) || !resolvedRange.source.codeRange.line)
                continue;
            if (!resolvedRange.source.sourceFile)
                continue;

            const InlineLocation source{resolvedRange.source.sourceFile, std::min(resolvedRange.source.codeRange.line, 0x00FFFFFFu)};
            const InlineLocation location         = appendInlineLineRanges(result, range, source);
            const Utf8           codeViewFileName = DebugPath::normalizedString(location.file->path());
            if (currentBlock == std::numeric_limits<size_t>::max() || currentFileName != codeViewFileName)
            {
                currentBlock = result.blocks.size();
                result.blocks.push_back({.fileName = codeViewFileName, .sourceFile = location.file, .entries = {}});
                currentFileName = codeViewFileName;
            }

            auto&          entries = result.blocks[currentBlock].entries;
            const uint32_t line    = location.line;
            if (!entries.empty() && entries.back().line == line)
                continue;

            LineEntry entry;
            entry.codeOffset = resolvedRange.debugRange->codeStartOffset;
            entry.line       = line;
            entries.push_back(entry);
        }

        // The prologue is emitted as non-step-visible code, so the first step-visible
        // range (and hence the first line record) starts past the function entry. That
        // leaves the entry point and prologue without any source mapping. Mirror MSVC by
        // extending the function's first line down to code offset 0.
        if (!result.blocks.empty())
        {
            auto first = result.blocks.begin();
            if (primarySource)
            {
                const Utf8 path    = DebugPath::normalizedString(primarySource->path());
                const auto primary = std::ranges::find(result.blocks, path, &LineBlock::fileName);
                if (primary != result.blocks.end())
                    first = primary;
            }
            first->entries.front().codeOffset = 0;
        }

        return result;
    }

    void appendCompileRecord(ByteArray& bytes, const Runtime::BuildCfgBackend& backend)
    {
        const Utf8         version      = compilerVersionString();
        constexpr uint16_t majorVersion = std::max<uint16_t>(1, SWC_VERSION);
        constexpr uint16_t minorVersion = SWC_REVISION;
        constexpr uint16_t buildVersion = SWC_BUILD_NUM;
        const uint32_t     recordOffset = beginRecord(bytes, CodeViewRecords::K_S_COMPILE3);
        bytes.appendLe32(compileFlags(backend));
        bytes.appendLe16(CodeViewRecords::K_CV_CFL_AMD64);
        bytes.appendLe16(majorVersion);
        bytes.appendLe16(minorVersion);
        bytes.appendLe16(buildVersion);
        bytes.appendLe16(0);
        bytes.appendLe16(majorVersion);
        bytes.appendLe16(minorVersion);
        bytes.appendLe16(buildVersion);
        bytes.appendLe16(0);
        writeCString(bytes, version);
        endRecord(bytes, recordOffset);
    }

    void appendObjNameRecord(ByteArray& bytes, const fs::path& objectPath)
    {
        const auto     objectName   = DebugPath::normalizedString(objectPath);
        const uint32_t recordOffset = beginRecord(bytes, CodeViewRecords::K_S_OBJNAME);
        bytes.appendLe32(0);
        writeCString(bytes, objectName);
        endRecord(bytes, recordOffset);
    }

    void appendBuildInfoRecord(ByteArray& bytes, const uint32_t buildInfoTypeIndex)
    {
        const uint32_t recordOffset = beginRecord(bytes, CodeViewRecords::K_S_BUILDINFO);
        bytes.appendLe32(buildInfoTypeIndex);
        endRecord(bytes, recordOffset);
    }

    bool appendConstantValueBytes(ByteArray& bytes, const TaskContext& ctx, const ConstantValue& value)
    {
        switch (value.kind())
        {
            case ConstantKind::Bool:
                writeEncodedUnsigned(bytes, value.getBool() ? 1 : 0);
                return true;

            case ConstantKind::Char:
                writeEncodedUnsigned(bytes, value.getChar());
                return true;

            case ConstantKind::Rune:
                writeEncodedUnsigned(bytes, value.getRune());
                return true;

            case ConstantKind::Int:
            {
                const ApsInt& intValue = value.getInt();
                if (!intValue.fits64())
                    return false;

                if (intValue.isUnsigned())
                    writeEncodedUnsigned(bytes, intValue.as64());
                else
                    writeEncodedSigned(bytes, intValue.asI64());
                return true;
            }

            case ConstantKind::Float:
            {
                const ApFloat& floatValue = value.getFloat();
                if (floatValue.bitWidth() <= 32)
                {
                    writeEncodedUnsigned(bytes, std::bit_cast<uint32_t>(floatValue.asFloat()));
                    return true;
                }

                if (floatValue.bitWidth() <= 64)
                {
                    writeEncodedUnsigned(bytes, std::bit_cast<uint64_t>(floatValue.asDouble()));
                    return true;
                }

                return false;
            }

            case ConstantKind::ValuePointer:
            case ConstantKind::BlockPointer:
                // Object debug constants cannot represent relocatable pointers here, and
                // serializing the compiler's transient host address makes .debug$S nondeterministic.
                return false;

            case ConstantKind::Null:
                writeEncodedUnsigned(bytes, 0);
                return true;

            case ConstantKind::EnumValue:
                return appendConstantValueBytes(bytes, ctx, ctx.cstMgr().get(value.getEnumValue()));

            default:
                return false;
        }
    }

    void appendRegRelativeSymbol(ByteArray& bytes, const DebugInfoLocalRecord& local, const uint32_t typeIndex)
    {
        const uint16_t cvReg = codeViewRegister(local.baseReg);
        if (!cvReg)
            return;

        SWC_ASSERT(local.offset <= static_cast<uint32_t>(std::numeric_limits<int32_t>::max()));
        const uint32_t recordOffset = beginRecord(bytes, CodeViewRecords::K_S_REGREL32);
        bytes.appendLe32(static_cast<uint32_t>(static_cast<int32_t>(local.offset)));
        bytes.appendLe32(typeIndex);
        bytes.appendLe16(cvReg);
        writeCString(bytes, local.name);
        endRecord(bytes, recordOffset);
    }

    void appendDataSymbol(ByteArray& bytes, NativeSectionData& debugSection, const CompilerInstance& compiler, const DebugInfoDataRecord& data, const uint32_t typeIndex)
    {
        const uint32_t recordOffset = beginRecord(bytes, data.isGlobal ? CodeViewRecords::K_S_GDATA32 : CodeViewRecords::K_S_LDATA32);
        bytes.appendLe32(typeIndex);

        const char*    relocBaseSymbol = sectionBaseSymbolName(data.sectionName);
        const Utf8     relocSymbolName = relocBaseSymbol ? nativeScopedSectionBaseSymbol(compiler, relocBaseSymbol) : data.symbolName;
        const uint32_t relocAddend     = relocBaseSymbol ? data.symbolOffset : 0;
        const uint32_t offRelocOffset  = static_cast<uint32_t>(bytes.size());
        bytes.appendLe32(0);
        const uint32_t segRelocOffset = static_cast<uint32_t>(bytes.size());
        bytes.appendLe16(0);
        writeCString(bytes, data.name.empty() ? data.symbolName : data.name);

        addSecrelAndSectionRelocations(debugSection, relocSymbolName, offRelocOffset, segRelocOffset, relocAddend);
        endRecord(bytes, recordOffset);
    }

    bool appendConstantSymbol(ByteArray& bytes, const TaskContext& ctx, const DebugInfoConstantRecord& constant, const uint32_t typeIndex)
    {
        if (!constant.valueRef.isValid())
            return false;

        const size_t         savedSize    = bytes.size();
        const uint32_t       recordOffset = beginRecord(bytes, K_S_CONSTANT);
        const ConstantValue& value        = ctx.cstMgr().get(constant.valueRef);
        bytes.appendLe32(typeIndex);
        if (!appendConstantValueBytes(bytes, ctx, value))
        {
            bytes.resize(savedSize);
            return false;
        }

        writeCString(bytes, constant.name);
        endRecord(bytes, recordOffset);
        return true;
    }

    void appendUdtSymbol(ByteArray& bytes, const uint32_t typeIndex, const Utf8& typeName)
    {
        if (typeName.empty())
            return;

        const uint32_t recordOffset = beginRecord(bytes, CodeViewRecords::K_S_UDT);
        bytes.appendLe32(typeIndex);
        writeCString(bytes, typeName);
        endRecord(bytes, recordOffset);
    }

    struct FunctionSymbolTypes
    {
        uint32_t                        functionTypeIndex = 0;
        std::vector<uint32_t>           parameterTypes;
        std::vector<uint32_t>           localTypes;
        std::vector<uint32_t>           constantTypes;
        std::vector<CodeViewInlineSite> inlineSites;
    };

    void appendProcSymbols(ByteArray& bytes, NativeSectionData& debugSection, const TaskContext& ctx, const DebugInfoFunctionRecord& function, const FunctionSymbolTypes& types, const CodeViewRecords::InlineSymbolWriter& inlineSymbols)
    {
        SWC_ASSERT(function.machineCode != nullptr);
        SWC_ASSERT(function.parameters.size() == types.parameterTypes.size());
        SWC_ASSERT(function.locals.size() == types.localTypes.size());
        SWC_ASSERT(function.constants.size() == types.constantTypes.size());

        const uint32_t codeSize = static_cast<uint32_t>(function.machineCode->bytes.size());

        const uint32_t procOffset = beginRecord(bytes, CodeViewRecords::K_S_GPROC32_ID);
        bytes.appendLe32(0);
        bytes.appendLe32(0);
        bytes.appendLe32(0);
        bytes.appendLe32(codeSize);
        bytes.appendLe32(0);
        bytes.appendLe32(codeSize ? codeSize - 1 : 0);
        bytes.appendLe32(types.functionTypeIndex);

        const uint32_t offRelocOffset = static_cast<uint32_t>(bytes.size());
        bytes.appendLe32(0);
        const uint32_t segRelocOffset = static_cast<uint32_t>(bytes.size());
        bytes.appendLe16(0);
        bytes.pushBack(std::byte{0});
        writeCString(bytes, function.debugName.empty() ? function.symbolName : function.debugName);

        addSecrelAndSectionRelocations(debugSection, function.symbolName, offRelocOffset, segRelocOffset);
        endRecord(bytes, procOffset);

        const uint32_t frameOffset = beginRecord(bytes, CodeViewRecords::K_S_FRAMEPROC);
        bytes.appendLe32(function.frameSize);
        bytes.appendLe32(0);
        bytes.appendLe32(0);
        bytes.appendLe32(0);
        bytes.appendLe32(0);
        bytes.appendLe16(frameProcBaseRegEncoding(function.frameBaseReg));
        bytes.appendLe32(K_CV_FRAMEPROC_FLAGS);
        endRecord(bytes, frameOffset);

        for (size_t i = 0; i < function.parameters.size(); ++i)
            appendRegRelativeSymbol(bytes, function.parameters[i], types.parameterTypes[i]);

        for (size_t i = 0; i < function.locals.size(); ++i)
            appendRegRelativeSymbol(bytes, function.locals[i], types.localTypes[i]);

        for (size_t i = 0; i < function.constants.size(); ++i)
            appendConstantSymbol(bytes, ctx, function.constants[i], types.constantTypes[i]);

        inlineSymbols.append(bytes, types.inlineSites, procOffset);

        const uint32_t endOffset = beginRecord(bytes, CodeViewRecords::K_S_PROC_ID_END);
        SWC_UNUSED(endOffset);
        endRecord(bytes, endOffset);
    }

    struct RecordBytesHash
    {
        using is_transparent = void;
        size_t operator()(const std::string_view value) const noexcept { return std::hash<std::string_view>{}(value); }
    };

    using RecordIndexMap = std::unordered_map<std::string, uint32_t, RecordBytesHash, std::equal_to<>>;

    struct TypeTableBuilder
    {
        struct FieldDesc
        {
            Utf8     name;
            uint32_t typeIndex = K_T_VOID;
            uint64_t offset    = 0;
        };

        explicit TypeTableBuilder(TaskContext* ctx) :
            ctx(ctx)
        {
            SWC_ASSERT(ctx != nullptr);
        }

        void begin()
        {
            bytes.appendLe32(CodeViewRecords::K_CV_TYPE_SIGNATURE);
        }

        // Closes the record started at 'recordOffset'. A record identical to one already emitted
        // is dropped and answers with the earlier index, so equal types share one record however
        // many type references or synthetic layouts lead to them.
        uint32_t finishRecord(const uint32_t recordOffset)
        {
            endTypeRecord(bytes, recordOffset);
            const std::string_view record{reinterpret_cast<const char*>(bytes.data()) + recordOffset, bytes.size() - recordOffset};
            const auto             it = recordIndices.find(record);
            if (it != recordIndices.end())
            {
                bytes.resize(recordOffset);
                return it->second;
            }

            const uint32_t typeIndex = nextTypeIndex++;
            recordIndices.emplace(std::string{record}, typeIndex);
            return typeIndex;
        }

        uint32_t appendArgList(const std::span<const uint32_t> arguments)
        {
            const uint32_t recordOffset = beginRecord(bytes, CodeViewRecords::K_LF_ARGLIST);
            bytes.appendLe32(static_cast<uint32_t>(arguments.size()));
            for (const uint32_t argType : arguments)
                bytes.appendLe32(argType);
            return finishRecord(recordOffset);
        }

        uint32_t appendProcedureType(const uint32_t returnType, const std::span<const uint32_t> arguments)
        {
            const uint32_t argListType  = appendArgList(arguments);
            const uint32_t recordOffset = beginRecord(bytes, CodeViewRecords::K_LF_PROCEDURE);
            bytes.appendLe32(returnType);
            bytes.pushBack(static_cast<std::byte>(K_CV_CALL_NEAR_C));
            bytes.pushBack(std::byte{0});
            bytes.appendLe16(static_cast<uint16_t>(arguments.size()));
            bytes.appendLe32(argListType);
            return finishRecord(recordOffset);
        }

        uint32_t appendFunctionId(const Utf8& functionName, const uint32_t procedureType)
        {
            const uint32_t recordOffset = beginRecord(bytes, CodeViewRecords::K_LF_FUNC_ID);
            bytes.appendLe32(0);
            bytes.appendLe32(procedureType);
            writeCString(bytes, functionName);
            return finishRecord(recordOffset);
        }

        uint32_t appendStringId(const Utf8& value)
        {
            const uint32_t recordOffset = beginRecord(bytes, CodeViewRecords::K_LF_STRING_ID);
            bytes.appendLe32(0);
            writeCString(bytes, value);
            return finishRecord(recordOffset);
        }

        uint32_t appendModifierType(const uint32_t baseTypeIndex, const uint16_t modifiers)
        {
            const uint64_t  cacheKey = (static_cast<uint64_t>(baseTypeIndex) << 16) | modifiers;
            const uint32_t* cached   = modifierTypes.find(cacheKey);
            if (cached)
                return *cached;

            const uint32_t recordOffset = beginRecord(bytes, CodeViewRecords::K_LF_MODIFIER);
            bytes.appendLe32(baseTypeIndex);
            bytes.appendLe16(modifiers);
            const uint32_t typeIndex = finishRecord(recordOffset);
            modifierTypes.emplace(cacheKey, typeIndex);
            return typeIndex;
        }

        uint32_t appendPointerType(const uint32_t pointeeTypeIndex)
        {
            const uint32_t* cached = pointerTypes.find(pointeeTypeIndex);
            if (cached)
                return *cached;

            const uint32_t recordOffset = beginRecord(bytes, CodeViewRecords::K_LF_POINTER);
            bytes.appendLe32(pointeeTypeIndex);
            bytes.appendLe32(K_CV_PTR_ATTR_NEAR64);
            const uint32_t typeIndex = finishRecord(recordOffset);
            pointerTypes.emplace(pointeeTypeIndex, typeIndex);
            return typeIndex;
        }

        uint32_t appendArrayType(const uint32_t elementTypeIndex, const uint64_t sizeOf)
        {
            const uint64_t  cacheKey = (static_cast<uint64_t>(elementTypeIndex) << 32) ^ sizeOf;
            const uint32_t* cached   = arrayTypes.find(cacheKey);
            if (cached)
                return *cached;

            const uint32_t recordOffset = beginRecord(bytes, CodeViewRecords::K_LF_ARRAY);
            bytes.appendLe32(elementTypeIndex);
            bytes.appendLe32(K_T_UINT8);
            writeEncodedUnsigned(bytes, sizeOf);
            writeCString(bytes, {});
            const uint32_t typeIndex = finishRecord(recordOffset);
            arrayTypes.emplace(cacheKey, typeIndex);
            return typeIndex;
        }

        // Encoded size of one LF_MEMBER sub-record: leaf + access (2+2), member type index (4), the
        // numeric offset leaf, and the NUL-terminated name. Used to decide where to split a field list.
        static uint32_t fieldMemberEncodedSize(const FieldDesc& field)
        {
            uint32_t offsetSize = 2;
            if (field.offset >= K_CV_NUMERIC_LEAF)
            {
                if (field.offset <= std::numeric_limits<uint16_t>::max())
                    offsetSize = 4;
                else if (field.offset <= std::numeric_limits<uint32_t>::max())
                    offsetSize = 6;
                else
                    offsetSize = 10;
            }

            return 2 + 2 + 4 + offsetSize + static_cast<uint32_t>(field.name.size()) + 1;
        }

        void appendFieldListMembers(const std::span<const FieldDesc> fields)
        {
            for (const FieldDesc& field : fields)
            {
                bytes.appendLe16(CodeViewRecords::K_LF_MEMBER);
                bytes.appendLe16(K_CV_MEMBER_ACCESS_PUBLIC);
                bytes.appendLe32(field.typeIndex);
                writeEncodedUnsigned(bytes, field.offset);
                writeCString(bytes, field.name);
            }
        }

        // Emits one LF_FIELDLIST record for the given members, optionally chained to a continuation
        // record via a trailing LF_INDEX leaf (0 means no continuation). Returns its type index.
        uint32_t appendFieldListChunk(const std::span<const FieldDesc> fields, const uint32_t continuationTypeIndex)
        {
            const uint32_t recordOffset = beginRecord(bytes, CodeViewRecords::K_LF_FIELDLIST);
            appendFieldListMembers(fields);
            if (continuationTypeIndex != 0)
            {
                bytes.appendLe16(CodeViewRecords::K_LF_INDEX);
                bytes.appendLe16(0); // padding, must be zero
                bytes.appendLe32(continuationTypeIndex);
            }

            return finishRecord(recordOffset);
        }

        uint32_t appendFieldList(const std::span<const FieldDesc> fields)
        {
            // Partition the members into chunks that each stay under the per-record size limit, reserving
            // room in every chunk for a trailing LF_INDEX so any chunk can chain to the next.
            std::vector<size_t> chunkStarts;
            chunkStarts.push_back(0);
            uint32_t chunkSize = 2 /* leaf */ + 8 /* reserved LF_INDEX */;
            for (size_t i = 0; i < fields.size(); ++i)
            {
                const uint32_t memberSize = fieldMemberEncodedSize(fields[i]);
                if (i != chunkStarts.back() && chunkSize + memberSize > K_CV_FIELDLIST_MAX_RECORD)
                {
                    chunkStarts.push_back(i);
                    chunkSize = 2 + 8;
                }
                chunkSize += memberSize;
            }

            // Type records may only reference lower (already-emitted) indices, and a chunk's LF_INDEX
            // points at the next chunk, so emit them back-to-front: the final chunk first (no
            // continuation), each earlier chunk chaining to the one just written. The struct then
            // references the first chunk, which is emitted last and has the highest index.
            uint32_t continuationTypeIndex = 0;
            for (size_t chunk = chunkStarts.size(); chunk-- > 0;)
            {
                const size_t start    = chunkStarts[chunk];
                const size_t end      = chunk + 1 < chunkStarts.size() ? chunkStarts[chunk + 1] : fields.size();
                continuationTypeIndex = appendFieldListChunk(fields.subspan(start, end - start), continuationTypeIndex);
            }

            return continuationTypeIndex;
        }

        uint32_t appendStructRecord(const Utf8& typeName, const uint32_t fieldListType, const uint16_t memberCount, const uint64_t sizeOf, const uint16_t properties)
        {
            const uint32_t recordOffset = beginRecord(bytes, CodeViewRecords::K_LF_STRUCTURE);
            bytes.appendLe16(memberCount);
            bytes.appendLe16(properties);
            bytes.appendLe32(fieldListType);
            bytes.appendLe32(0);
            bytes.appendLe32(0);
            writeEncodedUnsigned(bytes, sizeOf);
            writeCString(bytes, typeName);
            return finishRecord(recordOffset);
        }

        // A forward reference (property 0x0080): no field list, no members, no size.
        uint32_t appendForwardStructRecord(const Utf8& typeName)
        {
            return appendStructRecord(typeName, 0, 0, 0, 0x0080);
        }

        static uint32_t primitiveTypeIndex(const TypeInfo& typeInfo)
        {
            if (typeInfo.isVoid() || typeInfo.isNull())
                return K_T_VOID;
            if (typeInfo.isBool())
                return K_T_BOOL08;
            if (typeInfo.isChar())
                return K_T_CHAR;
            if (typeInfo.isRune())
                return K_T_UINT4;
            if (typeInfo.isFloat())
                return typeInfo.payloadFloatBits() <= 32 ? K_T_REAL32 : K_T_REAL64;
            if (typeInfo.isInt())
            {
                const uint32_t bits = typeInfo.payloadIntBits();
                if (bits <= 8)
                    return typeInfo.isIntUnsigned() ? K_T_UCHAR : K_T_CHAR;
                if (bits <= 16)
                    return typeInfo.isIntUnsigned() ? K_T_USHORT : K_T_SHORT;
                if (bits <= 32)
                    return typeInfo.isIntUnsigned() ? K_T_UINT4 : K_T_INT4;
                return typeInfo.isIntUnsigned() ? K_T_UINT8 : K_T_INT8;
            }

            return 0;
        }

        uint32_t appendSyntheticStructType(const TypeRef typeRef, const Utf8& typeName, const std::span<const FieldDesc> fields, const uint64_t sizeOf, const bool isConst)
        {
            const uint64_t  cacheKey = (static_cast<uint64_t>(typeRef.get()) << 1) | static_cast<uint64_t>(isConst);
            const uint32_t* cached   = builtTypes.find(cacheKey);
            if (cached)
                return *cached;

            const uint32_t fieldListType = fields.empty() ? 0 : appendFieldList(fields);
            const uint32_t baseTypeIndex = appendStructRecord(typeName, fieldListType, static_cast<uint16_t>(fields.size()), sizeOf, 0);
            const uint32_t typeIndex     = isConst ? appendModifierType(baseTypeIndex, K_CV_TYPE_MOD_CONST) : baseTypeIndex;
            builtTypes.emplace(cacheKey, typeIndex);
            udtNames.emplace(baseTypeIndex, typeName);
            return typeIndex;
        }

        // The index a pointer names for its pointee. A structure is named by its forward
        // declaration, which the debugger resolves through the definition emitted alongside it.
        uint32_t pointeeTypeIndexFor(const TypeRef pointeeTypeRef)
        {
            const uint32_t  pointeeType = typeIndexFor(pointeeTypeRef);
            const uint32_t* forward     = forwardStructTypes.find(pointeeTypeRef.get());
            if (!forward)
                return pointeeType;
            const TypeInfo& pointee = ctx->typeMgr().get(pointeeTypeRef);
            return pointee.isConst() ? appendModifierType(*forward, K_CV_TYPE_MOD_CONST) : *forward;
        }

        // The index a field or an array element names for its type. A structure is named by its
        // forward declaration here too, after its definition was emitted: the enclosing record
        // then reads the same in every object, whether that object defines the member's type or
        // only declares it, and the linker keeps one copy of it.
        uint32_t memberTypeIndexFor(const TypeRef memberTypeRef, const bool isConst = false)
        {
            const uint32_t  memberType = typeIndexFor(memberTypeRef, isConst);
            const uint32_t* forward    = forwardStructTypes.find(memberTypeRef.get());
            if (!forward)
                return memberType;
            return isConst ? appendModifierType(*forward, K_CV_TYPE_MOD_CONST) : *forward;
        }

        uint32_t typeIndexFor(TypeRef typeRef, bool isConst = false)
        {
            if (typeRef.isInvalid())
                return K_T_VOID;

            const TypeInfo& originalType = ctx->typeMgr().get(typeRef);
            isConst                      = isConst || originalType.isConst();

            if (originalType.isAlias())
            {
                const TypeRef unwrapped = originalType.unwrap(*ctx, typeRef, TypeExpandE::Alias);
                if (unwrapped.isValid() && unwrapped != typeRef)
                    return typeIndexFor(unwrapped, isConst);
            }

            if (originalType.isEnum())
                return typeIndexFor(originalType.payloadSymEnum().underlyingTypeRef(), isConst);

            const uint64_t  cacheKey = (static_cast<uint64_t>(typeRef.get()) << 1) | static_cast<uint64_t>(isConst);
            const uint32_t* cached   = builtTypes.find(cacheKey);
            if (cached)
                return *cached;

            if (const uint32_t primitive = primitiveTypeIndex(originalType))
                return isConst ? appendModifierType(primitive, K_CV_TYPE_MOD_CONST) : primitive;

            if (originalType.isString())
            {
                const std::array fields = {
                    FieldDesc{.name = "ptr", .typeIndex = appendPointerType(K_T_CHAR), .offset = offsetof(Runtime::String, ptr)},
                    FieldDesc{.name = "length", .typeIndex = K_T_UINT8, .offset = offsetof(Runtime::String, length)},
                };
                return appendSyntheticStructType(typeRef, "string", fields, sizeof(Runtime::String), isConst);
            }

            if (originalType.isSlice())
            {
                const uint32_t   elemPtrType = appendPointerType(typeIndexFor(originalType.payloadTypeRef()));
                const std::array fields      = {
                    FieldDesc{.name = "ptr", .typeIndex = elemPtrType, .offset = offsetof(Runtime::Slice<std::byte>, ptr)},
                    FieldDesc{.name = "count", .typeIndex = K_T_UINT8, .offset = offsetof(Runtime::Slice<std::byte>, count)},
                };
                return appendSyntheticStructType(typeRef, originalType.toName(*ctx), fields, sizeof(Runtime::Slice<std::byte>), isConst);
            }

            if (originalType.isAny())
            {
                const std::array fields = {
                    FieldDesc{.name = "value", .typeIndex = K_T_PVOID64, .offset = offsetof(Runtime::Any, value)},
                    FieldDesc{.name = "type", .typeIndex = K_T_PVOID64, .offset = offsetof(Runtime::Any, type)},
                };
                return appendSyntheticStructType(typeRef, "any", fields, sizeof(Runtime::Any), isConst);
            }

            if (originalType.isInterface())
            {
                const std::array fields = {
                    FieldDesc{.name = "obj", .typeIndex = K_T_PVOID64, .offset = offsetof(Runtime::Interface, obj)},
                    FieldDesc{.name = "itable", .typeIndex = appendPointerType(K_T_PVOID64), .offset = offsetof(Runtime::Interface, itable)},
                };
                return appendSyntheticStructType(typeRef, "interface", fields, sizeof(Runtime::Interface), isConst);
            }

            if (originalType.isCString())
            {
                const uint32_t baseType = appendPointerType(K_T_CHAR);
                return isConst ? appendModifierType(baseType, K_CV_TYPE_MOD_CONST) : baseType;
            }

            if (originalType.isAnyPointer() || originalType.isReference() || originalType.isFunction() || originalType.isTypeInfo() || originalType.isTypeValue())
            {
                const TypeRef  pointeeTypeRef = originalType.isFunction() || originalType.isTypeInfo() || originalType.isTypeValue() ? TypeRef::invalid() : originalType.payloadTypeRef();
                const uint32_t pointeeType    = pointeeTypeRef.isValid() ? pointeeTypeIndexFor(pointeeTypeRef) : K_T_VOID;
                const uint32_t pointerType    = appendPointerType(pointeeType ? pointeeType : K_T_VOID);
                return isConst ? appendModifierType(pointerType, K_CV_TYPE_MOD_CONST) : pointerType;
            }

            if (originalType.isArray())
            {
                uint32_t    currentType = memberTypeIndexFor(originalType.payloadArrayElemTypeRef());
                uint64_t    currentSize = ctx->typeMgr().get(originalType.payloadArrayElemTypeRef()).sizeOf(*ctx);
                const auto& dims        = originalType.payloadArrayDims();
                for (size_t i = dims.size(); i-- > 0;)
                {
                    currentSize *= dims[i];
                    currentType = appendArrayType(currentType, currentSize);
                }

                const uint32_t typeIndex = isConst ? appendModifierType(currentType, K_CV_TYPE_MOD_CONST) : currentType;
                builtTypes.emplace(cacheKey, typeIndex);
                return typeIndex;
            }

            if (originalType.isAggregate())
            {
                std::vector<FieldDesc> fields;
                const auto&            aggregate = originalType.payloadAggregate();
                fields.reserve(aggregate.types.size());
                uint64_t offset = 0;
                for (size_t i = 0; i < aggregate.types.size(); ++i)
                {
                    const TypeRef   fieldTypeRef = aggregate.types[i];
                    const TypeInfo& fieldType    = ctx->typeMgr().get(fieldTypeRef);
                    const uint32_t  alignment    = fieldType.alignOf(*ctx);
                    if (alignment)
                        offset = Math::alignUpU64(offset, alignment);

                    Utf8 fieldName;
                    if (i < aggregate.names.size() && aggregate.names[i].isValid())
                        fieldName = Utf8(ctx->idMgr().get(aggregate.names[i]).name);
                    if (fieldName.empty())
                        fieldName = std::format("_{}", i);

                    FieldDesc field;
                    field.name      = std::move(fieldName);
                    field.typeIndex = memberTypeIndexFor(fieldTypeRef);
                    field.offset    = offset;
                    fields.push_back(std::move(field));
                    offset += fieldType.sizeOf(*ctx);
                }

                return appendSyntheticStructType(typeRef, originalType.toName(*ctx), fields, originalType.sizeOf(*ctx), isConst);
            }

            if (originalType.isStruct())
            {
                const uint32_t typeKey = typeRef.get();
                if (buildingStructs.contains(typeKey))
                {
                    const uint32_t* forward = forwardStructTypes.find(typeKey);
                    SWC_ASSERT(forward != nullptr);
                    return *forward;
                }

                const Utf8     typeName    = originalType.toName(*ctx);
                const uint32_t forwardType = appendForwardStructRecord(typeName);
                forwardStructTypes.emplace(typeKey, forwardType);
                buildingStructs.insert(typeKey);

                std::vector<FieldDesc> fields;
                for (const SymbolVariable* field : originalType.payloadSymStruct().fields())
                {
                    if (!field || field->typeRef().isInvalid() || !field->idRef().isValid())
                        continue;

                    FieldDesc desc;
                    desc.name      = Utf8(field->name(*ctx));
                    desc.typeIndex = memberTypeIndexFor(field->typeRef(), field->hasExtraFlag(SymbolVariableFlagsE::Let));
                    desc.offset    = field->offset();
                    fields.push_back(std::move(desc));
                }

                const uint32_t fieldListType = fields.empty() ? 0 : appendFieldList(fields);
                const uint32_t baseTypeIndex = appendStructRecord(typeName, fieldListType, static_cast<uint16_t>(fields.size()), originalType.sizeOf(*ctx), 0);
                buildingStructs.erase(typeKey);
                const uint32_t typeIndex = isConst ? appendModifierType(baseTypeIndex, K_CV_TYPE_MOD_CONST) : baseTypeIndex;
                builtTypes.emplace(cacheKey, typeIndex);
                udtNames.emplace(baseTypeIndex, typeName);
                return typeIndex;
            }

            const uint32_t fallbackType = isConst ? appendModifierType(K_T_PVOID64, K_CV_TYPE_MOD_CONST) : K_T_PVOID64;
            builtTypes.emplace(cacheKey, fallbackType);
            return fallbackType;
        }

        uint32_t appendBuildInfo(const std::array<uint32_t, 5>& items)
        {
            const uint32_t     recordOffset = beginRecord(bytes, CodeViewRecords::K_LF_BUILDINFO);
            constexpr uint16_t size         = std::tuple_size_v<std::array<uint32_t, 5>>;
            bytes.appendLe16(size);
            for (const uint32_t item : items)
                bytes.appendLe32(item);
            return finishRecord(recordOffset);
        }

        TaskContext*                   ctx = nullptr;
        ByteArray                      bytes;
        uint32_t                       nextTypeIndex = K_CV_FIRST_NONPRIM;
        FlatKeyMap<uint32_t, uint64_t> builtTypes;
        FlatKeyMap<uint32_t, uint64_t> modifierTypes;
        FlatKeyMap<uint32_t>           pointerTypes;
        FlatKeyMap<uint32_t, uint64_t> arrayTypes;
        FlatKeyMap<uint32_t>           forwardStructTypes;
        std::unordered_set<uint32_t>   buildingStructs;
        std::map<uint32_t, Utf8>       udtNames;
        RecordIndexMap                 recordIndices;
    };

    struct SourceFileIndices
    {
        uint32_t insert(const SourceFile* file)
        {
            const auto [it, added] = indices.try_emplace(file, static_cast<uint32_t>(files.size()));
            if (added)
                files.push_back(file);
            return it->second;
        }

        std::vector<const SourceFile*>                  files;
        std::unordered_map<const SourceFile*, uint32_t> indices;
    };

    struct InlineSitesBuilder
    {
        uint32_t inlineeType(const SymbolFunction& callee, const CodeViewInlineLocation declaration)
        {
            uint32_t& typeIndex = typeIndices[&callee];
            if (typeIndex)
                return typeIndex;

            std::vector<uint32_t> parameterTypes;
            parameterTypes.reserve(callee.parameters().size());
            for (const SymbolVariable* parameter : callee.parameters())
                parameterTypes.push_back(types->typeIndexFor(parameter->typeRef(), parameter->hasExtraFlag(SymbolVariableFlagsE::Let)));
            const TypeRef  returnType      = callee.returnTypeRef();
            const uint32_t returnTypeIndex = returnType.isValid() ? types->typeIndexFor(returnType) : K_T_VOID;
            const uint32_t procedure       = types->appendProcedureType(returnTypeIndex, parameterTypes);
            const uint32_t id              = ids->appendFunctionId(callee.getFullScopedName(*ctx), procedure);
            const auto     it              = definitions.try_emplace(id, declaration).first;
            if (it->second == declaration)
                typeIndex = id;
            return typeIndex;
        }

        void prepare(std::vector<CodeViewInlineSite>& output, const FunctionLines& function)
        {
            if (function.inlineSites.empty())
                return;

            std::vector<uint32_t> siteIndices(function.inlineSites.size() + 1);
            for (size_t index = 0; index < function.inlineSites.size(); ++index)
            {
                const InlineSite& site = function.inlineSites[index];
                if (site.ranges.empty() || (site.parent && !siteIndices[site.parent]))
                    continue;

                const CodeViewInlineLocation declaration{files->insert(site.declaration.file), site.declaration.line};
                const uint32_t               typeIndex = inlineeType(*site.callee, declaration);
                if (!typeIndex)
                    continue;

                CodeViewInlineSite& entry = output.emplace_back();
                entry.inlinee             = typeIndex;
                entry.parent              = siteIndices[site.parent];
                entry.declaration         = declaration;
                entry.ranges.reserve(site.ranges.size());
                for (const InlineLineRange& range : site.ranges)
                    entry.ranges.push_back({range.start, range.end, {files->insert(range.location.file), range.location.line}});
                siteIndices[index + 1] = static_cast<uint32_t>(output.size());
            }
        }

        const TaskContext*                                  ctx   = nullptr;
        TypeTableBuilder*                                   types = nullptr;
        TypeTableBuilder*                                   ids   = nullptr;
        SourceFileIndices*                                  files = nullptr;
        std::unordered_map<const SymbolFunction*, uint32_t> typeIndices;
        std::map<uint32_t, CodeViewInlineLocation>          definitions;
    };

    void appendLinesSubsection(ByteArray& bytes, NativeSectionData& debugSection, const DebugInfoFunctionRecord& function, const FunctionLines& functionLines, const FileChecksumBuilder& checksums)
    {
        if (functionLines.blocks.empty())
            return;

        const uint32_t subsectionLenOffset = beginSubsection(bytes, CodeViewRecords::K_DEBUG_S_LINES);
        const uint32_t offRelocOffset      = static_cast<uint32_t>(bytes.size());
        bytes.appendLe32(0);
        const uint32_t segRelocOffset = static_cast<uint32_t>(bytes.size());
        bytes.appendLe16(0);
        bytes.appendLe16(0);
        bytes.appendLe32(static_cast<uint32_t>(function.machineCode->bytes.size()));

        addSecrelAndSectionRelocations(debugSection, function.symbolName, offRelocOffset, segRelocOffset);

        for (const auto& block : functionLines.blocks)
        {
            const auto checksumIt = checksums.offsets.find(block.fileName);
            if (checksumIt == checksums.offsets.end())
                continue;

            bytes.appendLe32(checksumIt->second);
            bytes.appendLe32(static_cast<uint32_t>(block.entries.size()));
            bytes.appendLe32(static_cast<uint32_t>(12 + block.entries.size() * 8));

            for (const LineEntry& entry : block.entries)
            {
                bytes.appendLe32(entry.codeOffset);
                bytes.appendLe32(K_CV_LINE_STATEMENT_BIT | entry.line);
            }
        }

        endSubsection(bytes, subsectionLenOffset);
    }

    Result appendCodeViewSection(const DebugInfoObjectRequest& request, DebugInfoObjectResult& outResult)
    {
        if (!request.emitCodeView)
            return Result::Continue;
        if (!request.ctx)
            return Result::Continue;
        if (request.functions.empty() && request.globals.empty() && request.constants.empty())
            return Result::Continue;

        NativeSectionData debugSection;
        debugSection.name            = ".debug$S";
        debugSection.characteristics = PE::SCN_CNT_INITIALIZED_DATA | PE::SCN_MEM_DISCARDABLE | PE::SCN_ALIGN_1BYTES | PE::SCN_MEM_READ;

        debugSection.bytes.appendLe32(CodeViewRecords::K_CV_SIGNATURE_C13);

        std::vector<FunctionLines> functionLines;
        functionLines.reserve(request.functions.size());

        std::vector<FunctionSymbolTypes> functionSymbolTypes;
        functionSymbolTypes.resize(request.functions.size());

        StringTableBuilder  strings;
        FileChecksumBuilder checksums;
        TypeTableBuilder    types(request.ctx);
        SourceFileIndices   inlineFiles;
        InlineSitesBuilder  inlineSites{.ctx = request.ctx, .types = &types, .ids = &types, .files = &inlineFiles};
        types.begin();

        std::vector<uint32_t> globalTypeIndices;
        globalTypeIndices.reserve(request.globals.size());
        for (const DebugInfoDataRecord& data : request.globals)
            globalTypeIndices.push_back(types.typeIndexFor(data.typeRef, data.isConst));

        std::vector<uint32_t> globalConstantTypeIndices;
        globalConstantTypeIndices.reserve(request.constants.size());
        for (const DebugInfoConstantRecord& constant : request.constants)
            globalConstantTypeIndices.push_back(types.typeIndexFor(constant.typeRef, constant.isConst));

        for (size_t i = 0; i < request.functions.size(); ++i)
        {
            const DebugInfoFunctionRecord& function = request.functions[i];
            FunctionLines&                 lines    = functionLines.emplace_back(function.machineCode ? collectFunctionLines(*request.ctx, *function.machineCode) : FunctionLines{});
            for (const auto& block : lines.blocks)
            {
                const uint32_t stringOffset = strings.insert(block.fileName);
                checksums.insert(*request.ctx, block.fileName, stringOffset, block.sourceFile);
            }

            FunctionSymbolTypes& symbolTypes = functionSymbolTypes[i];
            inlineSites.prepare(symbolTypes.inlineSites, lines);
            symbolTypes.parameterTypes.reserve(function.parameters.size());
            symbolTypes.localTypes.reserve(function.locals.size());
            symbolTypes.constantTypes.reserve(function.constants.size());

            for (const DebugInfoLocalRecord& parameter : function.parameters)
                symbolTypes.parameterTypes.push_back(types.typeIndexFor(parameter.typeRef, parameter.isConst));
            for (const DebugInfoLocalRecord& local : function.locals)
                symbolTypes.localTypes.push_back(types.typeIndexFor(local.typeRef, local.isConst));
            for (const DebugInfoConstantRecord& constant : function.constants)
                symbolTypes.constantTypes.push_back(types.typeIndexFor(constant.typeRef, constant.isConst));

            const uint32_t returnTypeIndex = function.returnTypeRef.isValid() ? types.typeIndexFor(function.returnTypeRef) : K_T_VOID;
            const uint32_t procTypeIndex   = types.appendProcedureType(returnTypeIndex, symbolTypes.parameterTypes);
            symbolTypes.functionTypeIndex  = types.appendFunctionId(function.debugName.empty() ? function.symbolName : function.debugName, procTypeIndex);
        }

        std::vector<uint32_t> inlineFileOffsets;
        inlineFileOffsets.reserve(inlineFiles.files.size());
        for (const SourceFile* file : inlineFiles.files)
        {
            const Utf8 path = DebugPath::normalizedString(file->path());
            inlineFileOffsets.push_back(checksums.insert(*request.ctx, path, strings.insert(path), file));
        }
        const CodeViewRecords::InlineSymbolWriter inlineSymbols{.checksumOffsets = inlineFileOffsets};

        const Utf8 primarySource       = primarySourcePath(functionLines);
        const Utf8 buildCurrentDir     = buildInfoCurrentDirectory(request, primarySource);
        const Utf8 buildTool           = DebugPath::normalizedString(Os::getExeFullName());
        const Utf8 buildSourceFileName = DebugPath::buildInfoFileName(primarySource);
        fs::path   buildPdbPath        = request.objectPath;
        buildPdbPath.replace_extension(".pdb");
        const Utf8     buildPdbPathString = DebugPath::normalizedString(buildPdbPath);
        const Utf8     buildCommandLine   = buildInfoCommandLine(*request.ctx);
        const uint32_t currentDirId       = types.appendStringId(buildCurrentDir);
        const uint32_t buildToolId        = types.appendStringId(buildTool);
        const uint32_t sourceFileId       = types.appendStringId(buildSourceFileName);
        const uint32_t pdbFileId          = types.appendStringId(buildPdbPathString);
        const uint32_t commandLineId      = types.appendStringId(buildCommandLine);
        const uint32_t buildInfoId        = types.appendBuildInfo({currentDirId, buildToolId, sourceFileId, pdbFileId, commandLineId});

        uint32_t symbolsLenOffset = beginSubsection(debugSection.bytes, CodeViewRecords::K_DEBUG_S_SYMBOLS);
        appendObjNameRecord(debugSection.bytes, request.objectPath);
        appendCompileRecord(debugSection.bytes, request.ctx->compiler().buildCfg().backend);
        endSubsection(debugSection.bytes, symbolsLenOffset);
        CodeViewRecords::appendInlineeLines(debugSection.bytes, inlineSites.definitions, inlineFileOffsets);

        for (size_t i = 0; i < request.functions.size(); ++i)
        {
            const DebugInfoFunctionRecord& function = request.functions[i];
            if (function.machineCode)
            {
                symbolsLenOffset = beginSubsection(debugSection.bytes, CodeViewRecords::K_DEBUG_S_SYMBOLS);
                appendProcSymbols(debugSection.bytes, debugSection, *request.ctx, function, functionSymbolTypes[i], inlineSymbols);
                endSubsection(debugSection.bytes, symbolsLenOffset);
            }

            appendLinesSubsection(debugSection.bytes, debugSection, request.functions[i], functionLines[i], checksums);
        }

        if (!request.globals.empty() || !request.constants.empty() || !types.udtNames.empty())
        {
            symbolsLenOffset = beginSubsection(debugSection.bytes, CodeViewRecords::K_DEBUG_S_SYMBOLS);

            for (size_t i = 0; i < request.globals.size(); ++i)
            {
                const DebugInfoDataRecord& data = request.globals[i];
                if (!sectionBaseSymbolName(data.sectionName))
                {
                    DebugInfoDefinedSymbol dataSym;
                    dataSym.name        = data.symbolName;
                    dataSym.sectionName = data.sectionName;
                    dataSym.value       = data.symbolOffset;
                    outResult.symbols.push_back(dataSym);
                }
                appendDataSymbol(debugSection.bytes, debugSection, request.ctx->compiler(), data, globalTypeIndices[i]);
            }

            for (size_t i = 0; i < request.constants.size(); ++i)
                appendConstantSymbol(debugSection.bytes, *request.ctx, request.constants[i], globalConstantTypeIndices[i]);

            for (const auto& [typeIndex, typeName] : types.udtNames)
                appendUdtSymbol(debugSection.bytes, typeIndex, typeName);

            endSubsection(debugSection.bytes, symbolsLenOffset);
        }

        if (!checksums.entries.empty())
        {
            const uint32_t checksumLenOffset = beginSubsection(debugSection.bytes, CodeViewRecords::K_DEBUG_S_FILECHKSMS);
            checksums.commit(debugSection.bytes);
            endSubsection(debugSection.bytes, checksumLenOffset);

            const uint32_t stringLenOffset = beginSubsection(debugSection.bytes, CodeViewRecords::K_DEBUG_S_STRINGTABLE);
            strings.commit(debugSection.bytes);
            endSubsection(debugSection.bytes, stringLenOffset);
        }

        symbolsLenOffset = beginSubsection(debugSection.bytes, CodeViewRecords::K_DEBUG_S_SYMBOLS);
        appendBuildInfoRecord(debugSection.bytes, buildInfoId);
        endSubsection(debugSection.bytes, symbolsLenOffset);

        outResult.sections.push_back(std::move(debugSection));

        NativeSectionData typeSection;
        typeSection.name            = ".debug$T";
        typeSection.characteristics = PE::SCN_CNT_INITIALIZED_DATA | PE::SCN_MEM_DISCARDABLE | PE::SCN_ALIGN_1BYTES | PE::SCN_MEM_READ;
        typeSection.bytes           = std::move(types.bytes);
        outResult.sections.push_back(std::move(typeSection));
        return Result::Continue;
    }

    Result appendUnwindSections(const DebugInfoObjectRequest& request, DebugInfoObjectResult& outResult)
    {
        NativeSectionData xdataSection;
        xdataSection.name            = ".xdata";
        xdataSection.characteristics = PE::SCN_CNT_INITIALIZED_DATA | PE::SCN_ALIGN_4BYTES | PE::SCN_MEM_READ;

        NativeSectionData pdataSection;
        pdataSection.name            = ".pdata";
        pdataSection.characteristics = PE::SCN_CNT_INITIALIZED_DATA | PE::SCN_ALIGN_4BYTES | PE::SCN_MEM_READ;

        uint32_t unwindIndex = 0;
        for (const DebugInfoFunctionRecord& function : request.functions)
        {
            if (!function.machineCode || function.machineCode->unwindInfo.empty())
                continue;

            xdataSection.bytes.align(4);
            const uint32_t unwindOffset = static_cast<uint32_t>(xdataSection.bytes.size());
            xdataSection.bytes.append(std::span{function.machineCode->unwindInfo.data(), function.machineCode->unwindInfo.size()});

            const Utf8             unwindSymbolName = std::format("__swc_unwind_{:08x}_{:06}_{:04}", request.symbolScopeHash, request.objectIndex, unwindIndex++);
            DebugInfoDefinedSymbol unwindSym;
            unwindSym.name        = unwindSymbolName;
            unwindSym.sectionName = xdataSection.name;
            unwindSym.value       = unwindOffset;
            outResult.symbols.push_back(unwindSym);

            pdataSection.bytes.align(4);
            const uint32_t pdataOffset = static_cast<uint32_t>(pdataSection.bytes.size());
            pdataSection.bytes.resize(pdataOffset + 12, std::byte{0});

            NativeSectionRelocation beginReloc;
            beginReloc.offset     = pdataOffset + 0;
            beginReloc.symbolName = function.symbolName;
            beginReloc.addend     = function.machineCode->unwindBeginOffset;
            beginReloc.kind       = NativeRelocationKind::Rva32;
            pdataSection.relocations.push_back(beginReloc);

            NativeSectionRelocation endReloc;
            endReloc.offset     = pdataOffset + 4;
            endReloc.symbolName = function.symbolName;
            endReloc.addend     = function.machineCode->bytes.size();
            endReloc.kind       = NativeRelocationKind::Rva32;
            pdataSection.relocations.push_back(endReloc);

            NativeSectionRelocation unwindReloc;
            unwindReloc.offset     = pdataOffset + 8;
            unwindReloc.symbolName = unwindSymbolName;
            unwindReloc.kind       = NativeRelocationKind::Rva32;
            pdataSection.relocations.push_back(unwindReloc);

            BinaryPatch::write<uint32_t>(pdataSection.bytes, pdataOffset + 4, static_cast<uint32_t>(function.machineCode->bytes.size()));
        }

        if (!xdataSection.bytes.empty())
            outResult.sections.push_back(std::move(xdataSection));
        if (!pdataSection.bytes.empty())
            outResult.sections.push_back(std::move(pdataSection));
        return Result::Continue;
    }

}

Result DebugInfoCodeView::buildObject(DebugInfoObjectResult& outResult, const DebugInfoObjectRequest& request)
{
    outResult.sections.clear();
    outResult.symbols.clear();

    SWC_RESULT(appendCodeViewSection(request, outResult));
    SWC_RESULT(appendUnwindSections(request, outResult));
    return Result::Continue;
}

void DebugInfoCodeView::buildPdbInfo(DebugInfoPdbResult& outResult, const DebugInfoObjectRequest& request)
{
    outResult = {};
    if (!request.ctx)
        return;

    TypeTableBuilder types(request.ctx);
    types.begin(); // writes the 4-byte type-stream signature, stripped below for the PDB TPI stream
    TypeTableBuilder ids(request.ctx);
    ids.begin();
    SourceFileIndices  files;
    InlineSitesBuilder inlineSites{.ctx = request.ctx, .types = &types, .ids = &ids, .files = &files};

    outResult.globalTypes.reserve(request.globals.size());
    for (const DebugInfoDataRecord& data : request.globals)
        outResult.globalTypes.push_back(types.typeIndexFor(data.typeRef, data.isConst));

    outResult.functions.resize(request.functions.size());
    for (size_t i = 0; i < request.functions.size(); ++i)
    {
        const DebugInfoFunctionRecord& function = request.functions[i];
        DebugInfoPdbFunction&          out      = outResult.functions[i];

        if (function.machineCode)
        {
            const FunctionLines lines = collectFunctionLines(*request.ctx, *function.machineCode, function.sourceFile);
            inlineSites.prepare(out.inlineSites, lines);
            out.lineBlocks.reserve(lines.blocks.size());
            for (const LineBlock& block : lines.blocks)
            {
                CodeViewLineBlock& lineBlock = out.lineBlocks.emplace_back();
                lineBlock.fileIndex          = files.insert(block.sourceFile);
                lineBlock.codeOffsets.reserve(block.entries.size());
                lineBlock.lines.reserve(block.entries.size());
                for (const LineEntry& entry : block.entries)
                {
                    lineBlock.codeOffsets.push_back(entry.codeOffset);
                    lineBlock.lines.push_back(entry.line);
                }
            }
        }

        std::vector<uint32_t> parameterTypeIndices;
        parameterTypeIndices.reserve(function.parameters.size());

        const auto addLocal = [&](const DebugInfoLocalRecord& local, const uint32_t typeIndex, const bool isParam) {
            const uint16_t cvReg = codeViewRegister(local.baseReg);
            if (!cvReg)
                return;
            out.locals.push_back({.name        = local.name,
                                  .typeIndex   = typeIndex,
                                  .frameOffset = static_cast<int32_t>(local.offset),
                                  .cvRegister  = cvReg,
                                  .isParam     = isParam});
        };

        for (const DebugInfoLocalRecord& parameter : function.parameters)
        {
            const uint32_t typeIndex = types.typeIndexFor(parameter.typeRef, parameter.isConst);
            parameterTypeIndices.push_back(typeIndex);
            addLocal(parameter, typeIndex, true);
        }
        for (const DebugInfoLocalRecord& local : function.locals)
            addLocal(local, types.typeIndexFor(local.typeRef, local.isConst), false);

        const uint32_t returnTypeIndex = function.returnTypeRef.isValid() ? types.typeIndexFor(function.returnTypeRef) : K_T_VOID;
        out.procTypeIndex              = types.appendProcedureType(returnTypeIndex, parameterTypeIndices);
        out.frameReg                   = frameProcBaseRegEncoding(function.frameBaseReg);
        out.frameFlags                 = K_CV_FRAMEPROC_FLAGS;
    }

    for (const auto& [typeIndex, typeName] : types.udtNames)
        outResult.udts.push_back({.name = typeName, .typeIndex = typeIndex});

    // The TPI stream stores records only; drop the 4-byte signature begin() wrote.
    SWC_ASSERT(types.bytes.size() >= sizeof(uint32_t));
    outResult.tpiRecords.assign(types.bytes.begin() + sizeof(uint32_t), types.bytes.end());
    outResult.tpiIndexEnd = types.nextTypeIndex;

    outResult.sourceFiles = std::move(files.files);

    const Utf8 primarySource       = primarySourcePath(request);
    const Utf8 buildCurrentDir     = buildInfoCurrentDirectory(request, primarySource);
    const Utf8 buildTool           = DebugPath::normalizedString(Os::getExeFullName());
    const Utf8 buildSourceFileName = DebugPath::buildInfoFileName(primarySource);
    fs::path   buildPdbPath        = request.objectPath;
    buildPdbPath.replace_extension(".pdb");
    const Utf8     buildPdbPathString = request.objectPath.empty() ? Utf8{} : DebugPath::normalizedString(buildPdbPath);
    const Utf8     buildCommandLine   = buildInfoCommandLine(*request.ctx);
    const uint32_t currentDirId       = ids.appendStringId(buildCurrentDir);
    const uint32_t buildToolId        = ids.appendStringId(buildTool);
    const uint32_t sourceFileId       = ids.appendStringId(buildSourceFileName);
    const uint32_t pdbFileId          = ids.appendStringId(buildPdbPathString);
    const uint32_t commandLineId      = ids.appendStringId(buildCommandLine);
    outResult.buildInfoIndex          = ids.appendBuildInfo({currentDirId, buildToolId, sourceFileId, pdbFileId, commandLineId});

    SWC_ASSERT(ids.bytes.size() >= sizeof(uint32_t));
    outResult.ipiRecords.assign(ids.bytes.begin() + sizeof(uint32_t), ids.bytes.end());
    outResult.ipiIndexEnd = ids.nextTypeIndex;
}

SWC_END_NAMESPACE();
