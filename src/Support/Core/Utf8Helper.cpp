#include "pch.h"
#include "Support/Core/Utf8Helper.h"
#include "Backend/Runtime.h"
#include "Compiler/Lexer/LangSpec.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

bool Utf8Helper::isAsciiWordCharacter(const char c)
{
    return (c >= 'a' && c <= 'z') ||
           (c >= 'A' && c <= 'Z') ||
           (c >= '0' && c <= '9') ||
           c == '_';
}

Runtime::String Utf8Helper::runtimeStringFromUtf8(const Utf8& value)
{
    if (value.empty())
        return {};

    return {
        .ptr    = value.c_str(),
        .length = value.length(),
    };
}

// Returns {next_ptr, code_point, bytes_consumed}.
// On error: {nullptr, 0, 0}.
std::tuple<const char8_t*, char32_t, uint32_t> Utf8Helper::decodeOneChar(const char8_t* cur, const char8_t* end)
{
    const char8_t* u = cur;
    const char8_t* e = end;

    if (u >= e)
        return {nullptr, 0, 0};

    const auto b0 = static_cast<uint8_t>(*u);

    if (b0 < 0x80)
    {
        return {u + 1, static_cast<uint32_t>(b0), 1};
    }

    // 2-byte: 110xxxxx 10xxxxxx (U+0080..U+07FF), no overlong (b0 >= 0xC2)
    if ((b0 & 0xE0) == 0xC0)
    {
        if (e - u < 2)
            return {nullptr, 0, 0};

        const uint8_t b1 = u[1];
        if (b0 < 0xC2 || (b1 & 0xC0) != 0x80)
            return {nullptr, 0, 0};

        const uint32_t wc = ((b0 & 0x1F) << 6) | (b1 & 0x3F);
        return {u + 2, wc, 2};
    }

    // 3-byte: 1110xxxx 10xxxxxx 10xxxxxx (U+0800..U+FFFF excluding surrogates)
    if ((b0 & 0xF0) == 0xE0)
    {
        if (e - u < 3)
            return {nullptr, 0, 0};

        const uint8_t b1 = u[1];
        const uint8_t b2 = u[2];
        if ((b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80)
            return {nullptr, 0, 0};
        if (b0 == 0xE0 && b1 < 0xA0)
            return {nullptr, 0, 0}; // overlong
        if (b0 == 0xED && b1 >= 0xA0)
            return {nullptr, 0, 0}; // surrogates

        const uint32_t wc = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F);
        return {u + 3, wc, 3};
    }

    // 4-byte: 11110xxx 10xxxxxx 10xxxxxx 10xxxxxx (U+10000..U+10FFFF)
    if ((b0 & 0xF8) == 0xF0)
    {
        if (e - u < 4)
            return {nullptr, 0, 0};

        const uint8_t b1 = u[1];
        const uint8_t b2 = u[2];
        const uint8_t b3 = u[3];
        if ((b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80)
            return {nullptr, 0, 0};
        if (b0 == 0xF0 && b1 < 0x90)
            return {nullptr, 0, 0}; // overlong
        if (b0 > 0xF4 || (b0 == 0xF4 && b1 > 0x8F))
            return {nullptr, 0, 0}; // > U+10FFFF

        const uint32_t wc = ((b0 & 0x07) << 18) | ((b1 & 0x3F) << 12) | ((b2 & 0x3F) << 6) | (b3 & 0x3F);
        return {u + 4, wc, 4};
    }

    return {nullptr, 0, 0};
}

const char8_t* Utf8Helper::decodeOneChar(const char8_t* cur, const char8_t* end, char32_t& c, uint32_t& offset)
{
    const auto result = decodeOneChar(cur, end);
    c                 = std::get<1>(result);
    offset            = std::get<2>(result);
    return std::get<0>(result);
}

uint32_t Utf8Helper::countChars(std::string_view str)
{
    int result = 0;
    for (size_t i = 0; i < str.size(); i++)
    {
        const auto* addr            = reinterpret_cast<const char8_t*>(str.data());
        const auto [ptr, wc, bytes] = decodeOneChar(addr + i, addr + str.size());
        if (ptr)
            i += bytes - 1;
        result++;
    }

    return result;
}

Utf8 Utf8Helper::toNiceSize(std::size_t size)
{
    static constexpr size_t KB = 1024;
    static constexpr size_t MB = KB * 1024;
    static constexpr size_t GB = MB * 1024;
    static constexpr size_t TB = GB * 1024;

    if (size == 1)
        return "1 byte";
    if (size < 1024)
        return std::format("{} bytes", size);
    if (size < MB)
        return formatFixedDecimal(static_cast<double>(size) / KB, 1) + " KB";
    if (size < GB)
        return formatFixedDecimal(static_cast<double>(size) / MB, 1) + " MB";
    if (size < TB)
        return formatFixedDecimal(static_cast<double>(size) / GB, 1) + " GB";
    return formatFixedDecimal(static_cast<double>(size) / TB, 1) + " TB";
}

Utf8 Utf8Helper::toNiceBigNumber(std::size_t number)
{
    std::string str = std::format("{}", number);

    // Insert separators from right to left
    int count = 0;
    for (auto it = str.rbegin(); it != str.rend(); ++it)
    {
        if (++count == 4)
        {
            str.insert(it.base(), '_');
            count = 1;
        }
    }

    return str;
}

Utf8 Utf8Helper::toNiceTime(double seconds)
{
    static constexpr double MICROSECOND = 0.000001;
    static constexpr double MILLISECOND = 0.001;
    static constexpr double MINUTE      = 60.0;

    if (seconds == 0.0)
        return "0s";

    // Microseconds (< 1ms)
    if (seconds < MILLISECOND)
    {
        auto us = static_cast<size_t>(seconds / MICROSECOND);
        return std::format("{} us", us);
    }

    // Milliseconds (< 1s)
    if (seconds < 1.0)
    {
        auto ms = static_cast<size_t>(seconds / MILLISECOND);
        return std::format("{} ms", ms);
    }

    // Seconds only (< 1min)
    if (seconds < MINUTE)
    {
        auto wholeSeconds = static_cast<size_t>(seconds);
        auto ms           = static_cast<size_t>((seconds - static_cast<double>(wholeSeconds)) / MILLISECOND);
        return std::format("{} s {} ms", wholeSeconds, ms);
    }

    // Minutes and seconds (>= 1 min)
    auto minutes          = static_cast<size_t>(seconds / MINUTE);
    auto remainingSeconds = static_cast<size_t>(seconds - (static_cast<double>(minutes) * MINUTE));
    return std::format("{} min {} s", minutes, remainingSeconds);
}

Utf8 Utf8Helper::formatFixedDecimal(const double value, const uint32_t precision, const bool showPositiveSign)
{
    static constexpr uint64_t POWERS_OF_TEN[] = {
        1,
        10,
        100,
        1'000,
        10'000,
        100'000,
        1'000'000,
        10'000'000,
        100'000'000,
        1'000'000'000,
    };

    SWC_ASSERT(precision < std::size(POWERS_OF_TEN));

    const bool negative = std::signbit(value);
    Utf8       result;
    if (negative)
        result += '-';
    else if (showPositiveSign)
        result += '+';

    if (std::isnan(value))
    {
        result += "nan";
        return result;
    }

    if (std::isinf(value))
    {
        result += "inf";
        return result;
    }

    const uint64_t scale     = POWERS_OF_TEN[precision];
    const double   magnitude = std::fabs(value);
    const double   maxScaled = static_cast<double>(std::numeric_limits<uint64_t>::max() - scale);
    if (magnitude > maxScaled / static_cast<double>(scale))
    {
        result += "overflow";
        return result;
    }

    const uint64_t scaledValue = static_cast<uint64_t>(std::round(magnitude * static_cast<double>(scale)));
    const uint64_t wholePart   = scaledValue / scale;
    const uint64_t decimalPart = scaledValue % scale;
    result += std::to_string(wholePart);

    if (precision)
    {
        result += '.';
        const Utf8 decimal = std::to_string(decimalPart);
        for (size_t index = decimal.size(); index < precision; ++index)
            result += '0';
        result += decimal;
    }

    return result;
}

Utf8 Utf8Helper::toLowerHex(std::span<const uint8_t> bytes)
{
    Utf8 result;
    result.reserve(bytes.size() * 2);
    for (const uint8_t value : bytes)
        result += std::format("{:02x}", value);
    return result;
}

Utf8 Utf8Helper::toLowerSnake(std::string_view s)
{
    Utf8 out;
    out.reserve(s.size() * 2);

    for (size_t i = 0; i < s.size(); ++i)
    {
        const char c = s[i];
        if (c >= 'A' && c <= 'Z')
        {
            if (i && out.back() != '_')
                out.push_back('_');
            out.push_back(static_cast<char>(c - 'A' + 'a'));
        }
        else
        {
            out.push_back(c);
        }
    }

    return out;
}

bool Utf8Helper::isHexToken(std::string_view token)
{
    if (token.size() < 3 || token[0] != '0' || (token[1] != 'x' && token[1] != 'X'))
        return false;

    for (size_t i = 2; i < token.size(); ++i)
    {
        if (!std::isxdigit(static_cast<unsigned char>(token[i])))
            return false;
    }

    return true;
}

namespace
{
    bool parseUInt(const LangSpec& langSpec, std::string_view s, size_t& p, int& out) noexcept
    {
        int  v   = 0;
        bool any = false;
        while (p < s.size() && langSpec.isDigit(static_cast<char8_t>(s[p])))
        {
            any = true;
            v   = v * 10 + (s[p] - '0');
            ++p;
        }

        if (!any)
            return false;

        out = v;
        return true;
    }
}

bool Utf8Helper::parseSignedOrAbs(const LangSpec& langSpec, std::string_view s, size_t& p, int& value, bool& hasSign) noexcept
{
    hasSign  = false;
    int sign = +1;

    if (p < s.size() && (s[p] == '+' || s[p] == '-'))
    {
        hasSign = true;
        sign    = (s[p] == '-') ? -1 : +1;
        ++p;

        int mag = 0;
        if (!parseUInt(langSpec, s, p, mag))
        {
            value = sign * 1; // implicit +/-1
            return true;
        }

        value = sign * mag;
        return true;
    }

    // No sign -> must be digits (absolute line)
    int absV = 0;
    if (!parseUInt(langSpec, s, p, absV))
        return false;

    value = absV;
    return true;
}

std::optional<Utf8> Utf8Helper::bestMatch(const std::string_view query, const std::vector<Utf8>& candidates)
{
    if (candidates.empty() || query.length() < 3)
        return std::nullopt;

    const size_t maxDist = std::max<size_t>(1, std::min<size_t>(3, query.length() / 3));

    size_t      bestDist = std::numeric_limits<size_t>::max();
    const Utf8* best     = nullptr;
    for (const Utf8& candidate : candidates)
    {
        const size_t distance = levenshtein(query, candidate);
        if (distance < bestDist)
        {
            bestDist = distance;
            best     = &candidate;
        }
    }

    if (!best || bestDist > maxDist)
        return std::nullopt;

    return *best;
}

std::optional<Utf8> Utf8Helper::uniqueBestMatch(const std::string_view query, const std::vector<Utf8>& candidates)
{
    const std::optional<Utf8> best = bestMatch(query, candidates);
    if (!best)
        return std::nullopt;

    // Another distinct name as close as the best one makes the repair a choice.
    const size_t bestDist = levenshtein(query, *best);
    for (const Utf8& candidate : candidates)
    {
        if (candidate != *best && levenshtein(query, candidate) == bestDist)
            return std::nullopt;
    }

    return best;
}

// whitespace helpers
std::string_view Utf8Helper::trimLeft(std::string_view s)
{
    while (!s.empty() && std::isspace(static_cast<unsigned char>(s.front())))
        s.remove_prefix(1);
    return s;
}

namespace
{
    std::string_view trimRight(std::string_view s)
    {
        while (!s.empty() && std::isspace(static_cast<unsigned char>(s.back())))
            s.remove_suffix(1);
        return s;
    }
}

std::string_view Utf8Helper::trim(std::string_view s)
{
    return trimRight(trimLeft(s));
}

std::vector<Utf8> Utf8Helper::splitLines(const std::string_view text)
{
    std::vector<Utf8> result;
    size_t            start = 0;
    while (start <= text.size())
    {
        size_t end = text.find_first_of("\r\n", start);
        if (end == std::string_view::npos)
            end = text.size();
        result.emplace_back(text.substr(start, end - start));
        if (end == text.size())
            break;
        if (text[end] == '\r' && end + 1 < text.size() && text[end + 1] == '\n')
            end++;
        start = end + 1;
    }
    return result;
}

uint32_t Utf8Helper::countLineBreaks(const std::string_view text)
{
    uint32_t count = 0;
    for (size_t i = 0; i < text.size(); ++i)
    {
        if (text[i] == '\n')
        {
            count++;
            continue;
        }

        if (text[i] != '\r')
            continue;

        count++;
        if (i + 1 < text.size() && text[i + 1] == '\n')
            i++;
    }

    return count;
}

Utf8 Utf8Helper::escapeHtml(const std::string_view text, const bool attribute)
{
    Utf8 result;
    result.reserve(text.size());
    for (const char c : text)
    {
        switch (c)
        {
            case '&':
                result += "&amp;";
                break;
            case '<':
                result += "&lt;";
                break;
            case '>':
                result += "&gt;";
                break;
            case '"':
                if (attribute)
                    result += "&quot;";
                else
                    result += c;
                break;
            default:
                result += c;
                break;
        }
    }
    return result;
}

Utf8 Utf8Helper::toTitle(const std::string_view text)
{
    Utf8 title = text;
    std::ranges::replace(title, '_', ' ');
    const std::unordered_set<std::string_view> exceptions = {"and", "or", "in", "the", "of", "a", "an", "but", "for", "nor", "on", "at", "by", "with", "to"};

    std::vector<Utf8>  words;
    std::istringstream stream(title);
    std::string        word;
    while (stream >> word)
        words.emplace_back(word);

    Utf8 result;
    for (size_t i = 0; i < words.size(); ++i)
    {
        Utf8 value = words[i];
        value.make_lower();
        if (i == 0 || i + 1 == words.size() || !exceptions.contains(value.view()))
            value.front() = static_cast<char>(std::toupper(static_cast<unsigned char>(value.front())));
        if (!result.empty())
            result += " ";
        result += value;
    }
    return result;
}

Utf8 Utf8Helper::normalizePathForCompare(const fs::path& path)
{
    Utf8 result{path.generic_string()};
#ifdef _WIN32
    result.make_lower();
#endif
    return result;
}

// ASCII-case-insensitive starts-with
bool Utf8Helper::startsWith(std::string_view s, std::string_view pfx, bool matchCase)
{
    if (s.size() < pfx.size())
        return false;
    for (size_t i = 0; i < pfx.size(); ++i)
    {
        char a = s[i], b = pfx[i];

        if (!matchCase)
        {
            if ('A' <= a && a <= 'Z')
                a = static_cast<char>(a - 'A' + 'a');
            if ('A' <= b && b <= 'Z')
                b = static_cast<char>(b - 'A' + 'a');
        }

        if (a != b)
            return false;
    }
    return true;
}

namespace
{
    // Return a substring of 's' spanning [charStart, charEnd] in *character* (code point) indices, 1-based inclusive.
    // Falls back to byte slicing when ASCII; otherwise walks UTF-8 safely.
    Utf8 substrChars(std::string_view s, uint32_t charStart, uint32_t charEnd)
    {
        if (charStart > charEnd || s.empty())
            return {};

        // Fast path for likely-ASCII: if sizes match, assume 1 byte per char.
        const bool asciiLikely = Utf8Helper::countChars(s) == s.size();
        if (asciiLikely)
        {
            const uint32_t start0 = (charStart ? charStart : 1) - 1;
            const uint32_t len    = charEnd - (charStart ? charStart : 1) + 1;
            const auto     ssz    = static_cast<uint32_t>(s.size());
            if (start0 >= ssz)
                return {};
            const uint32_t safeLen = std::min<uint32_t>(len, ssz - start0);
            return Utf8{s.substr(start0, safeLen)};
        }

        // UTF-8 safe path
        uint32_t cpIndex   = 1;
        size_t   startByte = Utf8::npos;
        size_t   endByte   = Utf8::npos;

        for (size_t i = 0; i < s.size();)
        {
            const auto c   = static_cast<char8_t>(s[i]);
            size_t     adv = 1;
            if ((c & 0x80) == 0x00)
                adv = 1;
            else if ((c & 0xE0) == 0xC0)
                adv = 2;
            else if ((c & 0xF0) == 0xE0)
                adv = 3;
            else if ((c & 0xF8) == 0xF0)
                adv = 4;

            if (cpIndex == charStart)
                startByte = i;
            if (cpIndex == charEnd + 1)
            {
                endByte = i;
                break;
            }

            i += adv;
            ++cpIndex;
        }
        if (startByte == Utf8::npos)
            return {};
        if (endByte == Utf8::npos)
            endByte = s.size();
        return Utf8{s.substr(startByte, endByte - startByte)};
    }
}

Utf8 Utf8Helper::truncate(std::string_view s, const TruncateOptions& options)
{
    if (s.empty())
        return {};

    Utf8           ellipsis   = options.ellipsis;
    const uint32_t totalChars = countChars(s);

    if (totalChars <= options.maxChars)
    {
        if (!options.forceEllipsis || ellipsis.empty())
            return Utf8{s};

        if (options.mode == TruncateMode::Start)
            return ellipsis + Utf8{s};

        Utf8 result{s};
        result += ellipsis;
        return result;
    }

    if (!options.maxChars)
        return ellipsis;

    switch (options.mode)
    {
        case TruncateMode::End:
        {
            Utf8 result = substrChars(s, 1, options.maxChars);
            result += ellipsis;
            return result;
        }

        case TruncateMode::Start:
        {
            Utf8 result = ellipsis;
            result += substrChars(s, totalChars - options.maxChars + 1, totalChars);
            return result;
        }

        case TruncateMode::Middle:
        {
            uint32_t keepLeftChars  = options.keepLeftChars;
            uint32_t keepRightChars = options.keepRightChars;

            if (!keepLeftChars && !keepRightChars)
            {
                keepLeftChars  = (options.maxChars + 1) / 2;
                keepRightChars = options.maxChars - keepLeftChars;
            }
            else if (!keepLeftChars)
            {
                keepRightChars = std::min(keepRightChars, options.maxChars);
                keepLeftChars  = options.maxChars - keepRightChars;
            }
            else
            {
                keepLeftChars                = std::min(keepLeftChars, options.maxChars);
                const uint32_t rightCapacity = options.maxChars - keepLeftChars;
                keepRightChars               = keepRightChars ? std::min(keepRightChars, rightCapacity) : rightCapacity;
            }

            Utf8 result = keepLeftChars ? substrChars(s, 1, keepLeftChars) : Utf8{};
            result += ellipsis;
            if (keepRightChars >= totalChars)
                result += Utf8{s};
            else if (keepRightChars)
                result += substrChars(s, totalChars - keepRightChars + 1, totalChars);
            return result;
        }

        default:
            SWC_UNREACHABLE();
    }
}

Utf8 Utf8Helper::addArticleAAn(std::string_view s)
{
    if (s.empty())
        return s;

    switch (std::tolower(s.front()))
    {
        case 'a':
        case 'e':
        case 'i':
        case 'o':
        case 'u':
            return Utf8("an ") + Utf8(s);
        default:
            return Utf8("a ") + Utf8(s);
    }
}

Utf8 Utf8Helper::countWithLabel(const size_t value, const std::string_view singular, const char* plural)
{
    const Utf8 label = std::format("{}{}", singular, (value == 1) ? "" : (plural ? plural : "s"));
    return std::format("{} {}", toNiceBigNumber(value), label);
}

size_t Utf8Helper::levenshtein(std::string_view a, std::string_view b)
{
    const size_t m = a.size();
    const size_t n = b.size();
    if (m == 0)
        return n;
    if (n == 0)
        return m;

    // Optimal string alignment: a swapped pair of adjacent letters ('gte' for 'get') counts as one
    // edit, the commonest typo there is.
    // The first row is assigned below; later rows are complete before either
    // recurrence reads them, including the transposition row after the first swap.
    auto prev2 = std::make_unique_for_overwrite<size_t[]>(n + 1);
    auto prev  = std::make_unique_for_overwrite<size_t[]>(n + 1);
    auto curr  = std::make_unique_for_overwrite<size_t[]>(n + 1);
    for (size_t j = 0; j <= n; j++)
        prev[j] = j;

    for (size_t i = 1; i <= m; i++)
    {
        curr[0] = i;
        for (size_t j = 1; j <= n; j++)
        {
            const size_t cost = (a[i - 1] == b[j - 1]) ? 0 : 1;
            curr[j]           = std::min({curr[j - 1] + 1, prev[j] + 1, prev[j - 1] + cost});
            if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1])
                curr[j] = std::min(curr[j], prev2[j - 2] + 1);
        }
        std::swap(prev2, prev);
        std::swap(prev, curr);
    }
    return prev[n];
}

SWC_END_NAMESPACE();
