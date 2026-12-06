#include "pch.h"
#include "Compiler/Lexer/SourceCodeRange.h"
#include "Compiler/Lexer/SourceView.h"
#include "Main/Command/CommandLine.h"
#include "Main/TaskContext.h"
#include "Support/Core/Utf8Helper.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    uint32_t calculateColumn(const TaskContext& ctx, const char8_t* content, uint32_t lineStart, uint32_t offset)
    {
        const uint32_t tabSize = ctx.cmdLine().tabSize;
        uint32_t       column  = 1; // Columns are 1-based

        const auto* ptr = content + lineStart;
        const auto* end = content + offset;

        while (ptr < end)
        {
            if (*ptr == '\t')
            {
                // Tab advances to the next multiple of tabSize
                column = ((column - 1) / tabSize + 1) * tabSize + 1;
                ptr++;
            }
            else if (*ptr < 0x80)
            {
                // One-byte character: the common case needs no decoding.
                column++;
                ptr++;
            }
            else
            {
                // Each UTF-8 character counts as one column
                auto [next, wc, n] = Utf8Helper::decodeOneChar(ptr, end);
                if (!next)
                    ptr++;
                else
                    ptr = next;

                column++;
            }
        }

        return column;
    }
}

void SourceCodeRange::fromOffset(const TaskContext& ctx, const SourceView& view, uint32_t inOffset, uint32_t inLen)
{
    // A zero-length range denotes a source position, including the position after the
    // final byte. EOF diagnostics still need their file, line, and column.
    const size_t sourceSize = view.stringView().size();
    if (inOffset > sourceSize || inLen > sourceSize - inOffset)
        return;

    srcView = &view;
    offset  = inOffset;
    len     = inLen;

    const auto& lines = view.lines();
    if (lines.empty())
        return;

    // The preceding line start identifies the line containing this byte offset.
    auto it = std::ranges::upper_bound(lines, inOffset);

    if (it == lines.begin())
    {
        // Offset is before the first line start
        line   = 1 + view.lineOffset();
        column = calculateColumn(ctx, reinterpret_cast<const char8_t*>(view.stringView().data()), 0, inOffset);
    }
    else
    {
        --it;

        const size_t   lineIndex       = std::distance(lines.begin(), it);
        const uint32_t lineStartOffset = *it;

        // Lines and columns are one-based.
        line   = static_cast<uint32_t>(lineIndex + 1) + view.lineOffset();
        column = calculateColumn(ctx, reinterpret_cast<const char8_t*>(view.stringView().data()), lineStartOffset, inOffset);
    }
}

uint32_t SourceCodeRange::endLine(const TaskContext& ctx) const
{
    SWC_UNUSED(ctx);
    if (!srcView || !len)
        return line;

    const uint32_t endOffset = offset + len - 1;
    const auto&    lines     = srcView->lines();
    if (endOffset >= srcView->stringView().size() || lines.empty())
        return 0;

    // This query needs only the line; do not decode UTF-8 or expand tabs for a column.
    const auto it = std::ranges::upper_bound(lines, endOffset);
    if (it == lines.begin())
        return 1 + srcView->lineOffset();

    return static_cast<uint32_t>(std::distance(lines.begin(), it)) + srcView->lineOffset();
}

SWC_END_NAMESPACE();
