#pragma once

#include "Support/Core/ByteArray.h"
#include "Support/Math/Helpers.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

// The owning debug result supplies the file table; each writer assigns its checksum offsets.
struct CodeViewLineBlock
{
    uint32_t              fileIndex = 0;
    std::vector<uint32_t> codeOffsets;
    std::vector<uint32_t> lines;
};

struct CodeViewInlineLocation
{
    uint32_t fileIndex                                       = 0;
    uint32_t line                                            = 0;
    bool     operator==(const CodeViewInlineLocation&) const = default;
};

struct CodeViewInlineRange
{
    uint32_t               start = 0;
    uint32_t               end   = 0;
    CodeViewInlineLocation location;
};

struct CodeViewInlineSite
{
    uint32_t                         inlinee = 0;
    uint32_t                         parent  = 0; // 1-based within the function's inline sites; zero denotes the procedure.
    CodeViewInlineLocation           declaration;
    std::vector<CodeViewInlineRange> ranges;
};

// CodeView constants shared by the object writer, section merger, and PDB builder.
namespace CodeViewRecords
{
    constexpr uint32_t K_CV_SIGNATURE_C13  = 4;
    constexpr uint32_t K_CV_TYPE_SIGNATURE = 4;

    constexpr uint32_t K_DEBUG_S_SYMBOLS      = 0xF1;
    constexpr uint32_t K_DEBUG_S_LINES        = 0xF2;
    constexpr uint32_t K_DEBUG_S_STRINGTABLE  = 0xF3;
    constexpr uint32_t K_DEBUG_S_FILECHKSMS   = 0xF4;
    constexpr uint32_t K_DEBUG_S_INLINEELINES = 0xF6;

    constexpr uint16_t K_S_END            = 0x0006;
    constexpr uint16_t K_S_FRAMEPROC      = 0x1012;
    constexpr uint16_t K_S_OBJNAME        = 0x1101;
    constexpr uint16_t K_S_COMPILE3       = 0x113C;
    constexpr uint16_t K_S_UDT            = 0x1108;
    constexpr uint16_t K_S_LDATA32        = 0x110C;
    constexpr uint16_t K_S_GDATA32        = 0x110D;
    constexpr uint16_t K_S_REGREL32       = 0x1111;
    constexpr uint16_t K_S_GPROC32_ID     = 0x1147;
    constexpr uint16_t K_S_BUILDINFO      = 0x114C;
    constexpr uint16_t K_S_INLINESITE     = 0x114D;
    constexpr uint16_t K_S_INLINESITE_END = 0x114E;
    constexpr uint16_t K_S_PROC_ID_END    = 0x114F;

    constexpr uint16_t K_LF_MODIFIER  = 0x1001;
    constexpr uint16_t K_LF_POINTER   = 0x1002;
    constexpr uint16_t K_LF_PROCEDURE = 0x1008;
    constexpr uint16_t K_LF_ARGLIST   = 0x1201;
    constexpr uint16_t K_LF_FIELDLIST = 0x1203;
    constexpr uint16_t K_LF_INDEX     = 0x1404;
    constexpr uint16_t K_LF_ARRAY     = 0x1503;
    constexpr uint16_t K_LF_STRUCTURE = 0x1505;
    constexpr uint16_t K_LF_MEMBER    = 0x150D;
    constexpr uint16_t K_LF_FUNC_ID   = 0x1601;
    constexpr uint16_t K_LF_BUILDINFO = 0x1603;
    constexpr uint16_t K_LF_STRING_ID = 0x1605;

    constexpr uint16_t K_CV_CFL_AMD64 = 0x00D0;
    constexpr uint32_t K_CV_CFL_CXX   = 0x01; // S_COMPILE3 language byte: C++.

    enum class InlineAnnotation : uint8_t
    {
        Padding                       = 0,
        ChangeCodeOffset              = 3,
        ChangeCodeLength              = 4,
        ChangeFile                    = 5,
        ChangeLineOffset              = 6,
        ChangeCodeOffsetAndLineOffset = 11,
    };

    constexpr uint32_t K_MAX_INLINE_ANNOTATION_OPERAND = 0x1FFFFFFFu;
    // Leave room inside the symbol record for its kind, scope offsets, inlinee ID and padding.
    constexpr size_t K_MAX_INLINE_ANNOTATIONS = UINT16_MAX - 17;

    inline void appendInlineAnnotation(ByteArray& bytes, const InlineAnnotation kind, const uint32_t value)
    {
        SWC_ASSERT(value <= K_MAX_INLINE_ANNOTATION_OPERAND);
        bytes.pushBack(static_cast<std::byte>(kind));
        if (value < 0x80)
        {
            bytes.pushBack(static_cast<std::byte>(value));
            return;
        }
        if (value < 0x4000)
        {
            bytes.pushBack(static_cast<std::byte>(0x80 | (value >> 8)));
            bytes.pushBack(static_cast<std::byte>(value & 0xFF));
            return;
        }

        bytes.appendBe32(0xC0000000u | value);
    }

    inline bool encodeInlineAnnotations(ByteArray& annotations, const CodeViewInlineSite& site, const std::span<const uint32_t> checksumOffsets)
    {
        uint32_t previousOffset = 0;
        uint32_t previousEnd    = 0;
        uint32_t previousFile   = checksumOffsets[site.declaration.fileIndex];
        uint32_t previousLine   = site.declaration.line;

        SWC_ASSERT(!site.ranges.empty());
        for (const CodeViewInlineRange& range : site.ranges)
        {
            SWC_ASSERT(previousEnd <= range.start && range.start < range.end);
            const uint32_t file = checksumOffsets[range.location.fileIndex];
            if (range.end > K_MAX_INLINE_ANNOTATION_OPERAND || file > K_MAX_INLINE_ANNOTATION_OPERAND || annotations.size() > K_MAX_INLINE_ANNOTATIONS)
                return false;

            if (previousEnd && range.start > previousEnd)
            {
                appendInlineAnnotation(annotations, InlineAnnotation::ChangeCodeLength, previousEnd - previousOffset);
                previousOffset = previousEnd;
            }
            if (file != previousFile)
                appendInlineAnnotation(annotations, InlineAnnotation::ChangeFile, file);
            if (!previousEnd || range.location.line != previousLine)
            {
                const int32_t  delta   = static_cast<int32_t>(range.location.line) - static_cast<int32_t>(previousLine);
                const uint32_t encoded = delta < 0 ? (static_cast<uint32_t>(-delta) << 1) | 1u : static_cast<uint32_t>(delta) << 1;
                appendInlineAnnotation(annotations, InlineAnnotation::ChangeLineOffset, encoded);
            }
            appendInlineAnnotation(annotations, InlineAnnotation::ChangeCodeOffset, range.start - previousOffset);
            previousOffset = range.start;
            previousEnd    = range.end;
            previousFile   = file;
            previousLine   = range.location.line;
        }
        appendInlineAnnotation(annotations, InlineAnnotation::ChangeCodeLength, previousEnd - previousOffset);
        return annotations.size() <= K_MAX_INLINE_ANNOTATIONS;
    }

    struct InlineSymbolWriter
    {
        void append(ByteArray& bytes, const std::span<const CodeViewInlineSite> sites, const uint32_t procedureOffset) const
        {
            if (sites.empty())
                return;

            std::vector<std::vector<uint32_t>> children(sites.size() + 1);
            for (uint32_t index = 0; index < sites.size(); ++index)
            {
                SWC_ASSERT(sites[index].parent <= index);
                children[sites[index].parent].push_back(index);
            }
            for (const uint32_t root : children.front())
                appendSite(bytes, sites, children, root, procedureOffset);
        }

        void appendSite(ByteArray& bytes, const std::span<const CodeViewInlineSite> sites, const std::span<const std::vector<uint32_t>> children, const uint32_t index, const uint32_t parentOffset) const
        {
            const CodeViewInlineSite& site = sites[index];
            ByteArray                 annotations;
            if (!encodeInlineAnnotations(annotations, site, checksumOffsets))
                return;

            const uint32_t start = static_cast<uint32_t>(bytes.size());
            bytes.appendLe16(0);
            bytes.appendLe16(K_S_INLINESITE);
            bytes.appendLe32(symbolStreamBase ? symbolStreamBase + parentOffset : 0);
            bytes.appendLe32(0); // Linked PDBs fill in this scope's end record below.
            bytes.appendLe32(site.inlinee);
            bytes.append(annotations);
            const uint32_t size = Math::alignUpU32(static_cast<uint32_t>(bytes.size()) - start, 4);
            bytes.resize(start + size, std::byte{0});
            bytes.writeLe16(start, static_cast<uint16_t>(size - sizeof(uint16_t)));

            for (const uint32_t child : children[index + 1])
                appendSite(bytes, sites, children, child, start);
            if (symbolStreamBase)
                bytes.writeLe32(start + 8, symbolStreamBase + static_cast<uint32_t>(bytes.size()));
            bytes.appendLe16(2);
            bytes.appendLe16(K_S_INLINESITE_END);
        }

        std::span<const uint32_t> checksumOffsets;
        uint32_t                  symbolStreamBase = 0; // Zero for relocatable objects; PDB offsets include the C13 signature.
    };

    inline void appendInlineeLines(ByteArray& bytes, const std::map<uint32_t, CodeViewInlineLocation>& definitions, const std::span<const uint32_t> checksumOffsets)
    {
        if (definitions.empty())
            return;

        bytes.appendLe32(K_DEBUG_S_INLINEELINES);
        bytes.appendLe32(static_cast<uint32_t>(sizeof(uint32_t) * (1 + 3 * definitions.size())));
        bytes.appendLe32(0); // Normal signature, with no supplemental file list.
        for (const auto& [inlinee, declaration] : definitions)
        {
            bytes.appendLe32(inlinee);
            bytes.appendLe32(checksumOffsets[declaration.fileIndex]);
            bytes.appendLe32(declaration.line);
        }
    }
}

SWC_END_NAMESPACE();
