#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Code

using Core

// Compound operators the scan reads as one punctuation token.
const ArrowOperator     = '→'_rune     // `->`
const FatArrowOperator  = '⇒'_rune     // `=>`
const QualifierOperator = '∷'_rune     // `::`

// Syntax families whose declarations are recognized the same way.
enum SymbolFamily
{
    Swag
    CLike          // C and C++.
    Managed        // C# and Java.
    JavaScript     // JavaScript and TypeScript.
    Go
    Rust
    Python
    Kotlin
    Swift
    Php
}

enum SymbolTokenKind
{
    Word
    Literal
    Punctuation
    Group     // A bracketed run, kept as one token of the declaration around it.
}

// One token of a declaration. Its text borrows the decoded source.
struct SymbolToken
{
    kind:    SymbolTokenKind
    char:    rune     // The punctuation, or the bracket that opens a group.
    text:    string = ""
    first:   u64             // Position in the decoded source.
    start:   u64             // Byte offset in the file.
    indent:  u32             // Column where the line of the token starts.
    leads:   bool            // Whether it is the first token of its line.
    label:   bool            // Whether it leads its line and a colon follows it.
    pointee: string = ""     // First word after a pointer mark opening a group, as in `(*callback)`.
}

impl SymbolToken
{
    mtd const isWord(text: string)->bool      => .kind == .Word and .text == text
    mtd const isPunctuation(char: rune)->bool => .kind == .Punctuation and .char == char
    mtd const isGroup(char: rune)->bool       => .kind == .Group and .char == char
}

// What the body of a declaration may hold.
enum SymbolScopeKind
{
    Body      // Statements.
    Space     // File level, or a namespace.
    Type      // Members of a type.
}

// What one statement declares.
struct Declaration
{
    found:     bool
    title:     String
    name:      SymbolToken = {}
    body:      SymbolScopeKind     // What its braces hold, meaningful without a symbol too.
    prototype: bool     // Whether a definition elsewhere replaces it.
    named:     bool     // Whether a name follows the body, as in a C type definition.
}

// The tokens of one statement and what is known of its place when it ends or opens a brace.
struct DeclarationHead
{
    family:     SymbolFamily
    language:   SourceLanguage
    source:     string
    tokens:     Array!{SymbolToken}
    container:  SymbolScopeKind
    owner:      string     // Title of the enclosing symbol.
    brace:      bool       // Whether a brace opens after the tokens.
    terminated: bool       // Whether a semicolon ends them.
    typeGroup:  bool       // Whether they stand in a parenthesized Go type list.
}

private const Missing = Swag.U64.Max

// Keywords that open a named scope in C and C++. A header is read as C whichever it holds, so
// both languages share them.
private const TypeKeywords = ["struct", "union", "enum", "class", "namespace"]

func isAnyWord(word: string, words: [..] const string)->bool
{
    for candidate in words where candidate == word
    {
        return true
    }

    return false
}

private func isMacroName(name: string)->bool
{
    var letters = 0_u64
    for byte in name
    {
        if not Latin1.isUpper(byte) and not Latin1.isDigit(byte) and byte != '_'
        {
            return false
        }

        if Latin1.isUpper(byte)
        {
            letters += 1
        }
    }

    return letters > 1
}

impl DeclarationHead
{
    // Recognizes the declaration these tokens make. Its scope is set even when nothing is named.
    mtd declare()->Declaration
        where .tokens keeps me
        where ends .tokens
    {
        switch #complete .family
        {
        case .Swag:       return .declareSwag()
        case .CLike:      return .declareC()
        case .Managed:    return .declareManaged()
        case .JavaScript: return .declareJavaScript()
        case .Go:         return .declareGo()
        case .Rust:       return .declareRust()
        case .Python:     return .declarePython()
        case .Kotlin:     return .declareKotlin()
        case .Swift:      return .declareSwift()
        case .Php:        return .declarePhp()
        }
    }
}

// Reading helpers shared by the families.
private impl DeclarationHead
{
    mtd const kindAt(at: u64, kind: SymbolTokenKind)->bool => at < .tokens.count and .tokens[at].kind == kind
    mtd const isWord(at: u64)->bool => .kindAt(at, .Word)
    mtd const isWord(at: u64, text: string)->bool          => at < .tokens.count and .tokens[at].isWord(text)
    mtd const isPunctuation(at: u64, char: rune)->bool     => at < .tokens.count and .tokens[at].isPunctuation(char)
    mtd const isGroup(at: u64, char: rune)->bool           => at < .tokens.count and .tokens[at].isGroup(char)

    // Returns the first `char` punctuation from `from`, or `Missing`.
    mtd const find(char: rune, from = 0_u64)->u64
    {
        for at in from until .tokens.count where .tokens[at].isPunctuation(char)
        {
            return at
        }

        return Missing
    }

    // Returns the first word of `words` from `from`, or `Missing`.
    mtd const findWord(words: [..] const string, from = 0_u64)->u64
    {
        for at in from until .tokens.count where .tokens[at].kind == .Word and isAnyWord(.tokens[at].text, words)
        {
            return at
        }

        return Missing
    }

    // Returns the source from the token at `first` to the one before `end`.
    mtd const text(first, end: u64)->string
    {
        if first >= end or first >= .tokens.count
        {
            return ""
        }

        let last = ref .tokens[Math.min(end, .tokens.count) - 1]
        return .source[.tokens[first].first until last.first + last.text.count]
    }

    mtd const nameOf(at: u64, body = SymbolScopeKind.Body, suffix: string = "")->Declaration
    {
        let name  = .tokens[at]
        var title = String.from(name.text)
        title += suffix
        return {found: true, title: title, name: name, body: body}
    }

    mtd const functionAt(at: u64)->Declaration => .nameOf(at, .Body, "()")

    // Returns the token after an angle-bracketed list opening at `at`, or `at` without one.
    mtd const skipAngles(at: u64)->u64
    {
        if not .isPunctuation(at, '<')
        {
            return at
        }

        var depth = 0_u64
        for index in at until .tokens.count
        {
            if .isPunctuation(index, '<')
            {
                depth += 1
            }
            else if .isPunctuation(index, '>')
            {
                depth -= 1
                if depth == 0
                {
                    return index + 1
                }
            }
        }

        return at
    }

    // Skips annotations such as `@Name(...)`, `#[...]` and `#![...]` from `from`.
    mtd const skipAttributes(from: u64)->u64
    {
        var at = from
        while at < .tokens.count
        {
            if .isPunctuation(at, '#') and .isGroup(at + 1, '[')
            {
                at += 2
            }
            else if .isPunctuation(at, '#') and .isPunctuation(at + 1, '!') and .isGroup(at + 2, '[')
            {
                at += 3
            }
            else if .isPunctuation(at, '@') and .isWord(at + 1) and not .isWord(at + 1, "interface")
            {
                at += 2
                while .isPunctuation(at, '.') and .isWord(at + 1)
                {
                    at += 2
                }

                if .isGroup(at, '(')
                {
                    at += 1
                }
            }
            else
            {
                break
            }
        }

        return at
    }

    // Skips the words of `modifiers` that another part of the declaration follows.
    mtd const skipModifiers(from: u64, modifiers: [..] const string)->u64
    {
        var at = .skipAttributes(from)
        while .isWord(at) and isAnyWord(.tokens[at].text, modifiers)
        {
            at = .skipAttributes(at + 1)
        }

        return at
    }
}

private impl DeclarationHead
{
    mtd declareSwag()->Declaration
    {
        let at = .skipModifiers(0, ["public", "private", "internal", "readonly", "late"])
        if at == .tokens.count
        {
            // An access block groups declarations without naming them.
            return {body: at ? .Space : .Body}
        }

        if not .isWord(at)
        {
            return {}
        }

        switch .tokens[at].text
        {
        case "#test", "#run", "#main", "#premain", "#init", "#drop":
            return .brace and at + 1 == .tokens.count ? .nameOf(at) : Declaration{}

        case "func", "mtd":
            let name = .skipModifiers(at + 1, ["const", "impl"])
            return .isWord(name) ? .functionAt(name) : Declaration{}

        case "struct", "union", "enum", "interface":
            return .isWord(at + 1) ? .nameOf(at + 1, .Type) : Declaration{body: .Type}

        case "attr", "alias":
            return .isWord(at + 1) ? .nameOf(at + 1) : Declaration{}

        case "namespace":
            return .isWord(at + 1) ? .titled(at + 1, .text(at + 1, .tokens.count), .Space) : Declaration{body: .Space}

        case "impl":
            let end = Math.min(.findWord(["where", "when"], at), .tokens.count)
            return .isWord(at + 1) ? .titled(at + 1, .text(at, end), .Type) : Declaration{body: .Type}
        }

        return {}
    }

    mtd const titled(at: u64, title: string, body: SymbolScopeKind)->Declaration
    {
        return {found: true, title: title, name: .tokens[at], body: body}
    }

    mtd declareRust()->Declaration
    {
        var at = .skipAttributes(0)
        while .isWord(at) and isAnyWord(.tokens[at].text, ["pub", "unsafe", "async", "const", "extern", "default"])
        {
            at += 1
            while .isGroup(at, '(') or .kindAt(at, .Literal)
            {
                at += 1
            }
        }

        if at and at == .tokens.count and .brace
        {
            return {body: .Space}
        }

        if not .isWord(at)
        {
            return {}
        }

        switch .tokens[at].text
        {
        case "fn":
            return .isWord(at + 1) ? .functionAt(at + 1) : Declaration{}

        case "struct", "enum", "trait", "union":
            return .isWord(at + 1) ? .nameOf(at + 1, .Type) : Declaration{}

        case "mod":
            return .brace and .isWord(at + 1) ? .nameOf(at + 1, .Space) : Declaration{}

        case "type":
            return .isWord(at + 1) ? .nameOf(at + 1) : Declaration{}

        case "impl":
            let end = Math.min(.findWord(["where", "when"], at), .tokens.count)
            return at + 1 < end ? .titled(at + 1, .text(at, end), .Type) : Declaration{}

        case "macro_rules":
            return .isPunctuation(at + 1, '!') and .isWord(at + 2) ? .nameOf(at + 2, .Body, "!") : Declaration{}
        }

        return {}
    }

    mtd declareGo()->Declaration
    {
        // Returns the type a method belongs to: the last word of its receiver, without type parameters.
        func receiverType(receiver: string)->string
        {
            let inner = receiver[1 until Math.max(receiver.count, 2) - 1]
            let open  = Math.min(Utf8.indexOf(inner, '['_rune), inner.count)
            var end   = open
            while end and Latin1.isSpace(inner[end - 1])
            {
                end -= 1
            }

            var first = end
            while first and not Latin1.isSpace(inner[first - 1]) and inner[first - 1] != '*'
            {
                first -= 1
            }

            return inner[first until end]
        }

        if .isWord(0, "func")
        {
            if .isGroup(1, '(') and .isWord(2) and .isGroup(3, '(')
            {
                let title = Format.toString("%.%()", receiverType(.tokens[1].text), .tokens[2].text)
                return .titled(2, title, .Body)
            }

            return .isWord(1) ? .functionAt(1) : Declaration{}
        }

        let at = .isWord(0, "type") ? 1_u64 : 0_u64
        if (at or .typeGroup) and .isWord(at)
        {
            return .nameOf(at, .Type)
        }

        // The methods an interface asks for have no keyword.
        return .container == .Type and .isWord(0) and .isGroup(1, '(') and not .brace ? .functionAt(0) : Declaration{}
    }

    mtd declarePython()->Declaration
    {
        let at = .isWord(0, "async") ? 1_u64 : 0_u64
        if .isWord(at + 1)
        {
            if .isWord(at, "def")
            {
                return .functionAt(at + 1)
            }

            if .isWord(at, "class")
            {
                return .nameOf(at + 1, .Type)
            }
        }

        return {}
    }

    // Reports whether the value starting at `from` is a function: an arrow function, whose
    // parameters come first, or a function expression.
    mtd const isFunctionValue(from: u64)->bool
    {
        var at = .isWord(from, "async") and not .isPunctuation(from + 1, FatArrowOperator) ? from + 1 : from
        if .isWord(at, "function")
        {
            return true
        }

        at = .skipAngles(at)
        if not .isWord(at) and not .isGroup(at, '(')
        {
            return false
        }

        return .isPunctuation(at + 1, FatArrowOperator) or
               (.isPunctuation(at + 1, ':') and
                .isGroup(at, '(') and
                .find(FatArrowOperator, at) != Missing)
    }

    mtd declareJavaScript()->Declaration
    {
        const Modifiers = ["export", "default", "declare", "abstract", "async", "public", "private",
                           "protected", "static", "readonly", "override", "get", "set", "accessor"]
        var at = .skipAttributes(0)

        // `get()` is a method named like a modifier: only a name after it makes it one.
        while .isWord(at) and
              isAnyWord(.tokens[at].text, Modifiers) and
              (.isWord(at + 1) or
               .isPunctuation(at + 1, '#') or
               .isPunctuation(at + 1, '*') or
               .isPunctuation(at + 1, '@'))
        {
            at = .skipAttributes(at + 1)
        }

        if .isWord(at, "const") and .isWord(at + 1, "enum")
        {
            at += 1
        }

        if .isWord(at) and .container != .Type
        {
            switch .tokens[at].text
            {
            case "function":
                let name = .isPunctuation(at + 1, '*') ? at + 2 : at + 1
                return .isWord(name) ? .functionAt(name) : Declaration{}

            case "class", "interface", "enum":
                let named = .isWord(at + 1) and not .isWord(at + 1, "extends")
                return named ? .nameOf(at + 1, .Type) : Declaration{body: .Type}

            case "namespace", "module":
                if .brace and (.isWord(at + 1) or .kindAt(at + 1, .Literal))
                {
                    return .titled(at + 1, .text(at + 1, .tokens.count), .Space)
                }

            case "type":
                if .isWord(at + 1) and (.isPunctuation(at + 2, '=') or .isPunctuation(at + 2, '<'))
                {
                    return .nameOf(at + 1)
                }

            case "const", "let", "var":
                let equals = .find('=', at)
                return .isWord(at + 1) and equals != Missing and .isFunctionValue(equals + 1) ? .functionAt(at + 1) : Declaration{}
            }

            return {}
        }

        if .container != .Type
        {
            return {}
        }

        let generator = .isPunctuation(at, '*')
        if generator or .isPunctuation(at, '#')
        {
            at += generator and .isPunctuation(at + 1, '#') ? 2 : 1
        }

        if not .isWord(at)
        {
            return {}
        }

        let equals = .find('=', at)
        if .isGroup(.skipAngles(at + 1), '(') or (equals != Missing and .isFunctionValue(equals + 1))
        {
            return .functionAt(at)
        }

        return {}
    }
}

// Kotlin, Swift and PHP name every declaration with a keyword.
private impl DeclarationHead
{
    mtd declareKotlin()->Declaration
    {
        const Modifiers = ["public", "private", "protected", "internal", "override", "open", "abstract", "final", "suspend", "inline",
                           "operator", "infix", "tailrec", "external", "actual", "expect", "data", "sealed", "enum", "annotation",
                           "value", "inner", "companion", "const", "lateinit"]
        let at = .skipModifiers(0, Modifiers)
        if not .isWord(at)
        {
            return {}
        }

        switch .tokens[at].text
        {
        case "fun":
            if .isWord(at + 1, "interface")
            {
                return .isWord(at + 2) ? .nameOf(at + 2, .Type) : Declaration{body: .Type}
            }

            // The name ends before the parameters, after the type an extension adds it to.
            let first = .skipAngles(at + 1)
            for index in first until .tokens.count where .isGroup(index + 1, '(') and .isWord(index)
            {
                var title = String.from(.text(first, index + 1))
                title += "()"
                return .titled(index, title, .Body)
            }

        case "class", "interface", "object":
            if .isWord(at + 1)
            {
                return .nameOf(at + 1, .Type)
            }

            // A companion object goes without a name.
            if at and .isWord(at - 1, "companion")
            {
                return .titled(at, "companion object", .Type)
            }

            return {body: .Type}

        case "typealias":
            return .isWord(at + 1) ? .nameOf(at + 1) : Declaration{}
        }

        return {}
    }

    mtd declareSwift()->Declaration
    {
        const Modifiers = ["public", "private", "fileprivate", "internal", "package", "open", "final", "static", "override", "mutating",
                           "nonmutating", "required", "convenience", "indirect", "dynamic", "nonisolated", "isolated", "distributed"]

        // `private(set)` restricts a modifier, and `class` is one before a member.
        var at = .skipModifiers(0, Modifiers)
        while .isGroup(at, '(') or (.isWord(at, "class") and (.isWord(at + 1, "func") or .isWord(at + 1, "var")))
        {
            at = .skipModifiers(at + 1, Modifiers)
        }

        if not .isWord(at)
        {
            return {}
        }

        switch .tokens[at].text
        {
        case "func":

            // An operator is written with punctuation, which runs up to the parameters.
            for index in at + 2 until .tokens.count where .isGroup(index, '(')
            {
                let end   = .isWord(at + 1) ? at + 2 : index
                var title = String.from(.text(at + 1, end))
                title += "()"
                return .titled(at + 1, title, .Body)
            }

        case "init", "deinit", "subscript":
            if .container == .Type
            {
                return .nameOf(at, .Body, .tokens[at].text == "deinit" ? "" : "()")
            }

        case "class", "struct", "enum", "protocol", "actor":
            return .isWord(at + 1) ? .nameOf(at + 1, .Type) : Declaration{}

        case "extension":
            let end = Math.min(.find(':', at), .findWord(["where"], at), .tokens.count)
            return .isWord(at + 1) ? .titled(at + 1, .text(at, end), .Type) : Declaration{}

        case "typealias":
            return .isWord(at + 1) ? .nameOf(at + 1) : Declaration{}
        }

        return {}
    }

    mtd declarePhp()->Declaration
    {
        let at = .skipModifiers(0, ["public", "private", "protected", "static", "abstract", "final", "readonly"])
        if not .isWord(at)
        {
            return {}
        }

        switch .tokens[at].text
        {
        case "function":
            let name = .isPunctuation(at + 1, '&') ? at + 2 : at + 1
            return .isWord(name) and .isGroup(name + 1, '(') ? .functionAt(name) : Declaration{}

        case "class", "interface", "trait", "enum":
            let named = .isWord(at + 1) and not .isWord(at + 1, "extends") and not .isWord(at + 1, "implements")
            return named ? .nameOf(at + 1, .Type) : Declaration{body: .Type}

        case "namespace":
            return .isWord(at + 1) ? .titled(at + 1, .text(at + 1, .tokens.count), .Space) : Declaration{body: .Space}
        }

        return {}
    }
}

// C, C++, C# and Java name a function only by its shape: a name before the first parameter list.
private impl DeclarationHead
{
    // Folds an operator name into one word, then drops the angle-bracketed lists and the
    // annotations, whose brackets would be taken for parameters.
    mtd simplify()
    {
        const Attributes = ["__attribute__", "__declspec", "alignas", "_Alignas", "decltype", "typeof",
                            "__typeof__", "noexcept", "explicit", "requires", "asm", "__asm__", "throw"]
        var result: Array!{SymbolToken}
        var at    = 0_u64
        let count = .tokens.count
        while at < count
        {
            if .isWord(at, "operator")
            {
                var end = at + 1
                if .isGroup(end, '(') and .isGroup(end + 1, '(')
                {
                    end += 1
                }
                else
                {
                    while end < count and not .isGroup(end, '(')
                    {
                        end += 1
                    }
                }

                var name = .tokens[at]
                name.text = .text(at, end)
                result.add(name)
                at = end
                continue
            }

            let managedAttribute = .family == .Managed and .isGroup(at, '[') and result.isEmpty()
            let nativeAttribute  = .family == .CLike and .isGroup(at, '[') and not .isWord(at - (at ? 1 : 0))
            let next = .family == .Managed and .isPunctuation(at, '@') ? .skipAttributes(at) : .skipAngles(at)
            if managedAttribute or nativeAttribute
            {
                at += 1
            }
            else if next != at
            {
                at = next
            }
            else
            {
                result.add(.tokens[at])
                at += .isWord(at) and isAnyWord(.tokens[at].text, Attributes) and .isGroup(at + 1, '(') ? 2 : 1
            }
        }

        .tokens = result
    }

    // Returns the first token of the name ending at `at`, with its qualifiers and destructor mark.
    mtd const qualifiedStart(at: u64)->u64
    {
        var first = at
        for
        {
            if first and .isPunctuation(first - 1, '~')
            {
                first -= 1
            }
            else if first > 1 and .isPunctuation(first - 1, QualifierOperator) and .isWord(first - 2)
            {
                first -= 2
            }
            else
            {
                return first
            }
        }
    }

    // Returns the name before the parameter list, or `Missing`.
    //
    // A macro call can come first, as in `SEC("x") int probe(...)`, so a later name with a type
    // before it wins. A trailing macro such as `__acquires(lock)` follows the parameters directly.
    mtd const functionName()->u64
    {
        const Reserved = ["if", "for", "while", "switch", "return", "catch", "else", "do", "sizeof", "new", "using",
                          "lock", "foreach", "static_assert", "_Static_assert", "synchronized", "defined"]
        var result = Missing
        for at in .tokens.count
        {
            // Initializers follow a colon, and a default or a deleted body an equals sign.
            if .isPunctuation(at, ':') or
               .isPunctuation(at, '=') or
               .isPunctuation(at, FatArrowOperator)
            {
                break
            }

            if not .isWord(at) or not .isGroup(at + 1, '(') or isAnyWord(.tokens[at].text, Reserved)
            {
                continue
            }

            if result == Missing
            {
                result = at
                if .family == .Managed
                {
                    break
                }

                continue
            }

            let first = .qualifiedStart(at)
            let name  = .tokens[at].text
            let macro = isMacroName(name) or Utf8.startsWith(name, "__")
            let typed = .isWord(first - 1) or
                        .isPunctuation(first - 1, '*') or
                        .isPunctuation(first - 1, '&')
            let trailing = .isWord(first - 1) and
                           isAnyWord(.tokens[first - 1].text, ["const", "noexcept", "override", "final", "volatile"])
            if not macro and ((typed and not trailing) or .tokens[first].leads)
            {
                result = at
            }
        }

        return result
    }

    // Reports whether a type stands before the name starting at `end`.
    mtd const hasType(end: u64)->bool
    {
        const Modifiers = ["public", "private", "protected", "internal", "static", "virtual", "inline", "extern", "const",
                           "constexpr", "consteval", "explicit", "friend", "abstract", "final", "override", "sealed", "async",
                           "unsafe", "partial", "native", "synchronized", "default", "template", "new", "register"]
        for at in end where .isWord(at) and not isAnyWord(.tokens[at].text, Modifiers)
        {
            return true
        }

        return false
    }

    mtd declareC()->Declaration
    {
        .simplify()
        if .container == .Body
        {
            return {}
        }

        if .isWord(0, "extern") and .kindAt(1, .Literal) and .tokens.count == 2
        {
            return {body: .Space}
        }

        let name = .functionName()
        if not .brace and .isWord(0, "typedef")
        {
            return .declareTypedef()
        }

        if .isWord(0, "using")
        {
            return .isWord(1) and .isPunctuation(2, '=') ? .nameOf(1) : Declaration{}
        }

        // A macro call without a semicolon can stand before a type, or between it and its name.
        let keyword = .findWord(TypeKeywords)
        let space   = .brace and .isWord(keyword, "namespace")
        let macro   = .brace and
                      keyword != Missing and
                      name != Missing and
                      isMacroName(.tokens[name].text) and
                      (name < keyword or .isWord(name + 2))
        if name != Missing and not space and not macro
        {
            return .declareNativeFunction(name)
        }

        // Without parameters, only a type with a body declares anything.
        if not .brace or .find('=') != Missing
        {
            return {}
        }

        if keyword == Missing
        {
            return {}
        }

        if space
        {
            if not .isWord(keyword + 1)
            {
                return {body: .Space}
            }

            var end = keyword + 2
            while .isPunctuation(end, QualifierOperator) and .isWord(end + 1)
            {
                end += 2
            }

            return .titled(keyword + 1, .text(keyword + 1, end), .Space)
        }

        // The name is the last word before the bases, after any export macro.
        var last = Missing
        let end  = Math.min(.find(':', keyword), .tokens.count)
        for at in keyword + 1 until end where .isWord(at) and not isAnyWord(.tokens[at].text, ["final", "class", "struct"])
        {
            last = at
        }

        if last != Missing
        {
            return .nameOf(last, .Type)
        }

        // The name of a type definition comes after the body. Until then the keyword stands for it.
        return {found: true, name: .tokens[keyword], body: .Type, named: .isWord(0, "typedef")}
    }

    mtd declareTypedef()->Declaration
    {
        for at in .tokens.count where .isGroup(at, '(') and .tokens[at].pointee.count
        {
            return .titled(at, .tokens[at].pointee, .Body)
        }

        let name = .functionName()
        if name != Missing
        {
            return .nameOf(name)
        }

        for at in reversed(.tokens.count) where at and .isWord(at) and not Utf8.startsWith(.tokens[at].text, "__")
        {
            return .nameOf(at)
        }

        return {}
    }

    mtd declareNativeFunction(name: u64)->Declaration
    {
        let first     = .qualifiedStart(name)
        let qualified = name > 1 and .isPunctuation(name - 1, QualifierOperator)
        let typed     = .hasType(first)
        if .find('=') < name
        {
            return {}
        }

        if not .brace
        {
            // A call to a macro or the declaration of a function pointer has the same punctuation.
            let special = first != name or
                          .tokens[name].text == .owner or
                          Utf8.startsWith(.tokens[name].text, "operator")
            let member = .container == .Type and special
            if not .terminated or
               qualified or
               .tokens[name + 1].pointee.count or
               .isWord(0, "friend") or
               not (typed or member)
            {
                return {}
            }
        }

        // `TEST(Suite, Case)` is told from its neighbours by its arguments.
        if not typed and not qualified and isMacroName(.tokens[name].text)
        {
            return .titled(name, .text(name, name + 2), .Body)
        }

        var result: #returntype
        result.found     = true
        result.title     = Format.toString("%()", .text(first, name + 1))
        result.name      = .tokens[name]
        result.prototype = not .brace and .container != .Type
        return result
    }

    mtd declareManaged()->Declaration
    {
        .simplify()
        if .container == .Body
        {
            return {}
        }

        let sharp    = .language == .CSharp
        let name     = .functionName()
        let keywords = sharp ? ["class", "struct", "interface", "enum", "record", "namespace"] : ["class", "interface", "enum", "record", "", ""]
        let keyword  = .findWord(keywords)
        if keyword != Missing and .isWord(keyword + 1) and (name == Missing or keyword < name)
        {
            if .isWord(keyword, "namespace")
            {
                return .titled(keyword + 1, .text(keyword + 1, .tokens.count), .Space)
            }

            let typeName = .isWord(keyword, "record") and
                           isAnyWord(.tokens[keyword + 1].text, ["class", "struct"]) ? keyword + 2 : keyword + 1
            return .isWord(typeName) and (.brace or .isWord(keyword, "record")) ? .nameOf(typeName, .Type) : Declaration{}
        }

        let equals = .find('=')
        if name != Missing
        {
            let named = .hasType(name) or .tokens[name].text == .owner
            let place = .container == .Type or (sharp and (.brace or .isWord(0, "delegate") or .isWord(1, "delegate")))
            return equals > name and named and place and .findWord(["new", "return", "throw"]) >= name ? .functionAt(name) : Declaration{}
        }

        // A property has a type and a name, then its accessors or its expression.
        let end = Math.min(.find(FatArrowOperator), .tokens.count)
        if sharp and
           .container == .Type and
           equals == Missing and
           end > 1 and
           .isWord(end - 1) and
           (.brace or end < .tokens.count) and
           .hasType(end - 1)
        {
            return .nameOf(end - 1)
        }

        return {}
    }
}
