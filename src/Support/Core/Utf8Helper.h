#pragma once
#include "Support/Core/Utf8.h"

SWC_BEGIN_NAMESPACE();

class LangSpec;

namespace Utf8Helper
{
    template<typename T>
    bool parseIntegerValue(std::string_view value, T& result)
    {
        const char* first       = value.data();
        const char* last        = first + value.size();
        const auto [ptr, error] = std::from_chars(first, last, result);
        return !value.empty() && error == std::errc{} && ptr == last;
    }

    enum class TruncateMode : uint8_t
    {
        End,
        Start,
        Middle,
    };

    struct TruncateOptions
    {
        uint32_t         maxChars       = 0;
        TruncateMode     mode           = TruncateMode::End;
        uint32_t         keepLeftChars  = 0;
        uint32_t         keepRightChars = 0;
        std::string_view ellipsis       = "...";
        bool             forceEllipsis  = false;
    };

    Runtime::String                                runtimeStringFromUtf8(const Utf8& value);
    std::tuple<const char8_t*, char32_t, uint32_t> decodeOneChar(const char8_t* cur, const char8_t* end);
    const char8_t*                                 decodeOneChar(const char8_t* cur, const char8_t* end, char32_t& c, uint32_t& offset);
    uint32_t                                       countChars(std::string_view str);
    Utf8                                           substrChars(std::string_view s, uint32_t charStart, uint32_t charEnd);
    Utf8                                           truncate(std::string_view s, const TruncateOptions& options);

    Utf8 toNiceSize(size_t size);
    Utf8 toNiceBigNumber(std::size_t number);
    Utf8 toNiceTime(double seconds);
    Utf8 formatFixedDecimal(double value, uint32_t precision, bool showPositiveSign = false);
    Utf8 toLowerSnake(std::string_view s);
    Utf8 toLowerHex(std::span<const uint8_t> bytes);
    bool isHexToken(std::string_view token);
    bool isAsciiWordCharacter(char c);
    bool parseUInt(const LangSpec& langSpec, std::string_view s, size_t& p, int& out) noexcept;
    bool parseSignedOrAbs(const LangSpec& langSpec, std::string_view s, size_t& p, int& value, bool& hasSign) noexcept;

    size_t              levenshtein(std::string_view a, std::string_view b);
    std::optional<Utf8> bestMatch(std::string_view query, const std::vector<Utf8>& candidates);

    // The best match only when no other distinct candidate is as close: a repair that is not a choice.
    std::optional<Utf8> uniqueBestMatch(std::string_view query, const std::vector<Utf8>& candidates);

    std::string_view  trimLeft(std::string_view s);
    std::string_view  trimRight(std::string_view s);
    std::string_view  trim(std::string_view s);
    std::vector<Utf8> splitLines(std::string_view text);
    uint32_t          countLineBreaks(std::string_view text);
    Utf8              escapeHtml(std::string_view text, bool attribute = false);
    Utf8              toTitle(std::string_view text);
    Utf8              normalizePathForCompare(const fs::path& path);
    bool              startsWith(std::string_view s, std::string_view pfx, bool matchCase = false);
    Utf8              addArticleAAn(std::string_view s);

    template<typename R, typename V>
    Utf8 join(const R& values, std::string_view separator, V valueFn)
    {
        Utf8 result;
        bool first = true;
        for (const auto& value : values)
        {
            if (!first)
                result += separator;
            result += valueFn(value);
            first = false;
        }

        return result;
    }

    template<typename R>
    Utf8 join(const R& values, std::string_view separator)
    {
        return join(values, separator, [](const auto& value) -> decltype(auto) { return value; });
    }

    Utf8 countWithLabel(size_t value, std::string_view singular, const char* plural = nullptr);
}

SWC_END_NAMESPACE();
