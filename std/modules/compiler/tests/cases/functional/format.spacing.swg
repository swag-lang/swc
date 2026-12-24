// Space after comma.
#test
{
    const Source = """func foo(a: s32,b: s32,c: s32) {}
                      func bar()
                      {
                          foo(1,2 ,3)
                      }
                      """

    const Expected = """func foo(a: s32, b: s32, c: s32) {}
                        func bar()
                        {
                            foo(1, 2, 3)
                        }
                        """

    const Style = """space-after-comma = true
                     space-before-comma = false
                     """
    requireFormat(Source, Expected, Style)
}

// Normalize horizontal whitespace.
#test
{
    const Source = """private enum   AuditMode { First }
                      func   add(first  : s32, second:s32)->s32
                      {
                          return  first  +  second
                      }
                      """

    const Expected = """private enum AuditMode { First }
                        func add(first: s32, second: s32)->s32
                        {
                            return first + second
                        }
                        """

    const Style = """normalize-horizontal-whitespace = true
                     space-before-colon-in-declarations = false
                     space-after-colon-in-declarations = true
                     space-around-binary-operators = true
                     space-after-comma = true
                     space-before-comma = false
                     """
    requireFormat(Source, Expected, Style)
}

// Named argument colons.
#test
{
    const Source = """struct Point { x: s32, y: s32 }
                      func make()
                      {
                          let point = Point{x:1,y:2}
                      }
                      """

    const Expected = """struct Point { x: s32, y: s32 }
                        func make()
                        {
                            let point = Point{x: 1, y: 2}
                        }
                        """

    const Style = """space-before-colon-in-named-arguments = false
                     space-after-colon-in-named-arguments = true
                     space-after-comma = true
                     """
    requireFormat(Source, Expected, Style)
}

// A `true` spacing option inserts missing blanks but never shrinks wider
// runs: those are manual alignment.
#test
{
    const Source = """func bar()
                      {
                          var x:    s32 = 0
                          var yy    =    1
                      }
                      """

    const Style = """space-after-colon-in-declarations = true
                     space-around-assignment-operator = true
                     space-after-comma = true
                     """
    requireUnchanged(Source, Style)
}

// No space after comma.
#test
{
    const Source = """func bar()
                      {
                          var x = [1, 2, 3]
                      }
                      """

    const Expected = """func bar()
                        {
                            var x = [1,2,3]
                        }
                        """

    requireFormat(Source, Expected, "space-after-comma = false")
}

// Space around assignment.
#test
{
    const Source = """func bar()
                      {
                          var x=1
                          x+=2
                      }
                      """

    const Expected = """func bar()
                        {
                            var x = 1
                            x += 2
                        }
                        """

    requireFormat(Source, Expected, "space-around-assignment-operator = true")
}

// No space around assignment.
#test
{
    const Source = "const X = 1\n"

    const Expected = "const X=1\n"

    requireFormat(Source, Expected, "space-around-assignment-operator = false")
}

// Space around binary operators.
#test
{
    const Source = """const X = 1+2*3
                      const Y = X<8
                      """

    const Expected = """const X = 1 + 2 * 3
                        const Y = X < 8
                        """

    requireFormat(Source, Expected, "space-around-binary-operators = true")
}

// No space around binary operators.
#test
{
    const Source = "const X = 1 + 2 * 3\n"

    const Expected = "const X = 1+2*3\n"

    requireFormat(Source, Expected, "space-around-binary-operators = false")
}

// Space around arrow.
#test
{
    const Source = """func foo()->s32
                      {
                          return 1
                      }
                      """

    const Expected = """func foo() -> s32
                        {
                            return 1
                        }
                        """

    requireFormat(Source, Expected, "space-around-arrow = true")
    requireFormat(Expected, Source, "space-around-arrow = false")
}

// Fat arrow.
#test
{
    const Source = "func foo(x: s32)=>x + 1\n"

    const Expected = "func foo(x: s32) => x + 1\n"

    requireFormat(Source, Expected, "space-around-fat-arrow = true")
    requireFormat(Expected, Source, "space-around-fat-arrow = false")
}

// Colon in declarations.
#test
{
    const Source = """func bar()
                      {
                          var x:s32 = 0
                          var y : s32 = 0
                      }
                      """

    const Expected = """func bar()
                        {
                            var x: s32 = 0
                            var y: s32 = 0
                        }
                        """

    const Style = """space-before-colon-in-declarations = false
                     space-after-colon-in-declarations = true
                     """
    requireFormat(Source, Expected, Style)
}

// Colon in base clause.
#test
{
    const Source = "enum E:u32 { A }\n"

    const Expected = "enum E: u32 { A }\n"

    const Style = """space-before-colon-in-base-clause = false
                     space-after-colon-in-declarations = true
                     """
    requireFormat(Source, Expected, Style)
}

// Inside parentheses.
#test
{
    const Source = """func foo(a: s32) {}
                      func bar()
                      {
                          foo(1)
                      }
                      """

    const Expected = """func foo( a: s32 ) {}
                        func bar()
                        {
                            foo( 1 )
                        }
                        """

    requireFormat(Source, Expected, "space-inside-parentheses = true")
    requireFormat(Expected, Source, "space-inside-parentheses = false")
}

// In empty parentheses.
#test
{
    const Source = "func foo() {}\n"

    const Expected = "func foo( ) {}\n"

    requireFormat(Source, Expected, "space-in-empty-parentheses = true")
    requireFormat(Expected, Source, "space-in-empty-parentheses = false")
}

// Inside brackets.
#test
{
    const Source = """func bar()
                      {
                          var a = [1, 2]
                          var b = a[0]
                      }
                      """

    const Expected = """func bar()
                        {
                            var a = [ 1, 2 ]
                            var b = a[ 0 ]
                        }
                        """

    requireFormat(Source, Expected, "space-inside-brackets = true")
    requireFormat(Expected, Source, "space-inside-brackets = false")
}

// Cast arguments.
#test
{
    const Source = """func bar()
                      {
                          var x = cast(s64,12)
                      }
                      """

    const Expected = """func bar()
                        {
                            var x = cast(s64, 12)
                        }
                        """

    requireFormat(Source, Expected, "space-after-comma = true")
    requireFormat(Expected, Source, "space-after-comma = false")
}

// After keyword.
#test
{
    const Source = """func bar(x: bool)
                      {
                          if(x) { return; }
                      }
                      """

    const Expected = """func bar(x: bool)
                        {
                            if (x) { return; }
                        }
                        """

    requireFormat(Source, Expected, "space-after-keyword = true")
    requireFormat(Expected, Source, "space-after-keyword = false")
}

// The option removes the blank after a unary SYMBOL. The logical negation is the
// keyword 'not', and a keyword always keeps the blank that separates it from its
// operand: gluing it would spell an identifier.
#test
{
    const Source = """func bar(v: bool)
                      {
                          var x = - 1
                          var y = ~ 1
                          var z = not v
                      }
                      """

    const Expected = """func bar(v: bool)
                        {
                            var x = -1
                            var y = ~1
                            var z = not v
                        }
                        """

    requireFormat(Source, Expected, "space-after-unary-operator = false")
}

// 'deref' and 'ref' are words: unary-operator spacing leaves their single blank alone,
// including before a parenthesized operand.
#test
{
    const Source = """func bar(p: *s32)
                      {
                          var x = deref p
                          deref p = 1
                          var y = deref cast(*u32, p)
                          var z = ref (x)
                      }
                      """

    requireUnchanged(Source, "space-after-unary-operator = true")
}

// A postfix '!' expression starts with its operand. When that operand is 'me', the
// keyword is a receiver, not the error policy, and gains no space after it; a
// prefix policy keyword in front of the same chain keeps its own.
#test
{
    const Source = """impl A
                      {
                          mtd f()
                          {
                              let cap = unwrap me.capture
                              let font = unwrap me.font().regular
                              let size = ref me.bar.items[0]!.size
                              let item = unwrap try me.bar.load()
                          }
                      }
                      """

    requireUnchanged(Source, "space-after-keyword = true")
    requireUnchanged(Source, "space-after-keyword = true\nnormalize-horizontal-whitespace = true")
}

// Swag forbids a blank before call / declaration parentheses, so the
// option only drives the parenthesized condition of control statements.
#test
{
    const Source = """func bar(x: bool)
                      {
                          if (x) { return; }
                      }
                      """

    const Expected = """func bar(x: bool)
                        {
                            if(x) { return; }
                        }
                        """

    requireFormat(Source, Expected, "space-before-parentheses = never")
    requireFormat(Expected, Source, "space-before-parentheses = control-statements")
}

// Inside braces of literals.
#test
{
    const Source = """struct Point { x: s32, y: s32 }
                      func bar()
                      {
                          var p = Point{1, 2}
                      }
                      """

    const Expected = """struct Point { x: s32, y: s32 }
                        func bar()
                        {
                            var p = Point{ 1, 2 }
                        }
                        """

    requireFormat(Source, Expected, "space-inside-braces = true")
}

// Fail closes a function type not an operand.
#test
{
    const Source = "#assert(#nameof(#type func(s32)->s32 fail) == \"x\")\n"

    const Expected = "#assert(#nameof(#type func(s32)->s32 fail) == \"x\")\n"

    requireFormat(Source, Expected, "space-around-binary-operators = true")
}
