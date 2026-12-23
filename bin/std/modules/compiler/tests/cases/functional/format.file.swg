// Nested control blocks indent.
#test
{
    const Source = """func run(flag: bool)
                      {
                       for y in 2 {
                        for x in 2 {
                         if flag {
                          break
                         }
                        }
                       }
                      }
                      """

    const Expected = """func run(flag: bool)
                        {
                            for y in 2 {
                                for x in 2 {
                                    if flag {
                                        break
                                    }
                                }
                            }
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     """
    requireFormat(Source, Expected, Style)
}

// If branch stops before else.
#test
{
    const Source = """func run(flag: bool)
                      {
                       if flag
                       {
                        signal += func|value = 1|(arg) { use(value, arg) }
                       }
                       else
                       {
                        signal += func|value = 2|(arg) { use(value, arg) }
                       }
                       finish()
                      }
                      """

    const Expected = """func run(flag: bool)
                        {
                            if flag
                            {
                                signal += func|value = 1|(arg) { use(value, arg) }
                            }
                            else
                            {
                                signal += func|value = 2|(arg) { use(value, arg) }
                            }
                            finish()
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     """
    requireFormat(Source, Expected, Style)
}

// Catch handler aligns and indents.
#test
{
    const Source = """func run(flag: bool)
                      {
                       if flag {
                        catch work() {
                         recover()
                        }
                       }
                       finish()
                      }
                      """

    const Expected = """func run(flag: bool)
                        {
                            if flag {
                                catch work() {
                                    recover()
                                }
                            }
                            finish()
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     """
    requireFormat(Source, Expected, Style)
}

// Inline destructuring is not a block.
#test
{
    const Source = """func run(point: {x, y: s32})
                      {
                       var first: s32
                       var second: s32
                       if true {
                        {x: first, y: second} = point
                       }
                       if false {
                        {
                            x: first, y: second
                        } = point
                       }
                       use(first)
                      }
                      """

    const Expected = """func run(point: {x, y: s32})
                        {
                            var first: s32
                            var second: s32
                            if true {
                                {x: first, y: second} = point
                            }
                            if false {
                                {
                                    x: first, y: second
                                } = point
                            }
                            use(first)
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     allow-short-blocks-on-single-line = empty
                     allow-short-if-statements-on-single-line = false
                     """
    requireFormat(Source, Expected, Style)
}

// Insert final newline.
#test
{
    const Source = "const X = 1"

    const Expected = "const X = 1\n"

    requireFormat(Source, Expected, "insert-final-newline = true")
}

// Trim leading blank lines.
#test
{
    const Source = """

                      const X = 1
                      """

    const Expected = "const X = 1\n"

    requireFormat(Source, Expected, "trim-leading-blank-lines = true")
}

// Trim leading blank lines disabled.
#test
{
    const Source = """
                      const X = 1
                      """

    requireUnchanged(Source, "trim-leading-blank-lines = false")
}

// Reserved identifiers are formattable.
#test
{
    const Source = """func foo()
                      {
                          __internalCall()
                      }
                      """

    requireUnchanged(Source, "")
}

// Indent inside parens enforces continuation.
#test
{
    const Source = """func foo()
                      {
                          bar(1,
                                      2)
                      }
                      func bar(a, b: s32) {}
                      """

    const Expected = """func foo()
                        {
                            bar(1,
                                2)
                        }
                        func bar(a, b: s32) {}
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     indent-inside-parens = true
                     """
    requireFormat(Source, Expected, Style)
}

// Align operands on wrapped condition.
#test
{
    const Source = """func foo(a, b: bool)
                      {
                          if a and
                                  b {
                              return
                             }
                      }
                      """

    const Expected = """func foo(a, b: bool)
                        {
                            if a and
                               b {
                                return
                            }
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     align-operands = true
                     """
    requireFormat(Source, Expected, Style)
}

// Where clause indent.
#test
{
    const Source = """func foo!{T}(x: T)
                              where T == s32
                      {
                          return
                      }
                      """

    const Expected = """func foo!{T}(x: T)
                            where T == s32
                        {
                            return
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     """
    requireFormat(Source, Expected, Style)
}

// Where block indent.
#test
{
    const Source = """func foo!{T}(x: T)
                          where
                      {
                          return T == s32
                      }
                      {
                          return
                      }
                      """

    const Expected = """func foo!{T}(x: T)
                            where
                            {
                                return T == s32
                            }
                        {
                            return
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     """
    requireFormat(Source, Expected, Style)
}

// End of line style lf.
#test
{
    const Source = "const X = 1\r\nconst Y = 2\r\n"

    const Expected = """const X = 1
                        const Y = 2
                        """

    requireFormat(Source, Expected, "end-of-line-style = lf")
}

// End of line style cr lf.
#test
{
    const Source = """const X = 1
                      const Y = 2
                      """

    const Expected = "const X = 1\r\nconst Y = 2\r\n"

    requireFormat(Source, Expected, "end-of-line-style = crlf")
}

// Trim trailing whitespace.
#test
{
    const Source = "const X = 1   \nconst Y = 2\t\n"

    const Expected = """const X = 1
                        const Y = 2
                        """

    requireFormat(Source, Expected, "preserve-trailing-whitespace = false")
}

// Blank line after using block.
#test
{
    const Source = """using A
                      using B
                      const X = 1
                      """

    const Expected = """using A
                        using B

                        const X = 1
                        """

    requireFormat(Source, Expected, "blank-line-after-using-block = always")
}

// Only multi-line definitions are separated: empty / one-line bodies and
// prototypes keep stacking as written.
#test
{
    const Source = """func foo() {}
                      func bar()
                      {
                          return
                      }
                      #[Swag.Inline]
                      func baz()
                      {
                          return
                      }
                      """

    const Expected = """func foo() {}

                        func bar()
                        {
                            return
                        }

                        #[Swag.Inline]
                        func baz()
                        {
                            return
                        }
                        """

    requireFormat(Source, Expected, "blank-line-before-function-definition = always")
}

// Indent style spaces normalizes tabs.
#test
{
    const Source = "func foo()\n{\n\treturn\n}\n"

    const Expected = """func foo()
                        {
                            return
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     """
    requireFormat(Source, Expected, Style)
}

// Indent style tabs.
#test
{
    const Source = """func foo()
                      {
                          return
                      }
                      """

    const Expected = "func foo()\n{\n\treturn\n}\n"

    const Style = """indent-style = tabs
                     indent-width = 4
                     """
    requireFormat(Source, Expected, Style)
}

// Reindent fixes bad indent.
#test
{
    const Source = """func foo(x: bool)
                      {
                        if x
                            {
                           return
                            }
                      }
                      """

    const Expected = """func foo(x: bool)
                        {
                            if x
                            {
                                return
                            }
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     """
    requireFormat(Source, Expected, Style)
}

// Else before nested if aligns.
#test
{
    const Source = """func foo(a: s32)
                      {
                          if a == 1 {
                              bar()
                          }
                          else if a == 2 {
                              bar()
                          }
                      }
                      """

    const Expected = """func foo(a: s32)
                        {
                            if a == 1 {
                                bar()
                            }
                            else if a == 2 {
                                bar()
                            }
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     """
    requireFormat(Source, Expected, Style)
}

// Indent namespace body off.
#test
{
    const Source = """namespace N
                      {
                          const X = 1
                      }
                      """

    const Expected = """namespace N
                        {
                        const X = 1
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     indent-namespace-body = false
                     """
    requireFormat(Source, Expected, Style)
}

// Indent case labels.
#test
{
    const Source = """func foo(x: s32)
                      {
                          switch x
                          {
                          case 1:
                              break
                          }
                      }
                      """

    const Expected = """func foo(x: s32)
                        {
                            switch x
                            {
                                case 1:
                                    break
                            }
                        }
                        """

    requireFormat(Source, Expected, "indent-style = spaces\nindent-width = 4\nindent-case-labels = true")
    requireFormat(Expected, Source, "indent-style = spaces\nindent-width = 4\nindent-case-labels = false")
}

// A tab is one level, whatever width the options give it.
#test
{
    const Source = "func foo()\n{\n  bar([1,\n    2])\n  if a\n  {\n    baz(1,\n     2)\n  }\n}\n"
    const Style  = "style = swag\nindent-style = tabs\nindent-width = 4\nargument-list-layout = vertical"
    var texts:     [2] String
    let file      = SourceFile.fromText("a.swg", Source)
    var formatter: Formatting.Formatter
    for width, i in ["4", "8"]
    {
        let style   = Format.toString("%\ntab-width = %", Style, width)
        var options = Formatting.Options{}
        expect options.load(style)
        texts[i] = String.from(formatter.format(ref file, ref options) orelse "")
    }

    Swag.require(texts[0] == texts[1])
    Swag.require(Utf8.contains(texts[0], "\n\t\tbaz("))
}
