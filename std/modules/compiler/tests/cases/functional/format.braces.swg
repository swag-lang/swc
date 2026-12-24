// Allman moves brace to own line.
#test
{
    const Source = """func foo() {
                          return
                      }
                      """

    const Expected = """func foo()
                        {
                            return
                        }
                        """

    requireFormat(Source, Expected, "brace-style = allman")
}

// One statement per line.
#test
{
    const Source = """func foo()
                      {
                          var first = 1;var second = 2
                          first += 1; second += 2
                      }
                      """

    const Expected = """func foo()
                        {
                            var first = 1
                            var second = 2
                            first += 1
                            second += 2
                        }
                        """

    const Style = """one-statement-per-line = true
                     remove-redundant-semicolons = true
                     """
    requireFormat(Source, Expected, Style)
}

// Tagged union case stays on one line.
#test
{
    const Source = """union U(Kind)
                      {
                          case .A: a: s32
                          case .B, .C: b: {w, h: f32}
                      }
                      """

    requireUnchanged(Source, "one-struct-field-per-line = true")
}

// Using field prefix stays together.
#test
{
    const Source = """struct Derived
                      {
                          using
                          base: Base
                          value: s32
                      }
                      """

    const Expected = """struct Derived
                        {
                            using base: Base
                            value:      s32
                        }
                        """

    const Style = """one-struct-field-per-line = true
                     align-struct-fields = consecutive
                     """
    requireFormat(Source, Expected, Style)
}

// One enum value per line.
#test
{
    const Source = """enum AuditMode { First, Second
                          Third, Fourth }
                      """

    const Expected = """enum AuditMode {
                            First
                            Second
                            Third
                            Fourth
                        }
                        """

    const Style = """one-enum-value-per-line = true
                     allow-short-enums-on-single-line = never
                     """
    requireFormat(Source, Expected, Style)
}

// Enum keeps authored groups.
#test
{
    const Source = """enum Filter
                      {
                          Blur, Soften

                          Sobel, Laplacian

                          // Supplied by the caller.
                          Custom
                      }
                      """

    const Expected = """enum Filter
                        {
                            Blur
                            Soften

                            Sobel
                            Laplacian

                            // Supplied by the caller.
                            Custom
                        }
                        """

    requireFormat(Source, Expected, "one-enum-value-per-line = true")
}

// Short braced control bodies split.
#test
{
    const Source = """func foo(flag: bool)
                      {
                          if flag { return; }
                          while flag { return; }
                      }
                      """

    const Expected = """func foo(flag: bool)
                        {
                            if flag {
                                return;
                            }
                            while flag {
                                return;
                            }
                        }
                        """

    const Style = """allow-short-if-statements-on-single-line = false
                     allow-short-loops-on-single-line = false
                     """
    requireFormat(Source, Expected, Style)
}

// Destructuring patterns stay inline and indent as statements.
#test
{
    const Source = """func foo()
                      {
                              let {a, b} = value
                              var {x: left, y: right} = value
                              const {x: first} = value
                              {a, b} = value
                              {x: a, y: b} = value
                      }
                      """

    const Expected = """func foo()
                        {
                            let {a, b} = value
                            var {x: left, y: right} = value
                            const {x: first} = value
                            {a, b} = value
                            {x: a, y: b} = value
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     allow-short-blocks-on-single-line = never
                     align-consecutive-assignments = none
                     align-consecutive-declarations = none
                     align-consecutive-constants = none
                     """
    requireFormat(Source, Expected, Style)
}

// Tuples and nested record patterns.
#test
{
    const Source = """func foo()
                      {
                              let (a, b) = value
                              var (x, {y: left}) = value
                              const (first,) = value
                              (a, b) = value
                              ({x: left}, (first, second)) = value
                              let single = (42,)
                              var pair: (s32, s32) = (1, 2)
                      }
                      """

    const Expected = """func foo()
                        {
                            let (a, b) = value
                            var (x, {y: left}) = value
                            const (first,) = value
                            (a, b) = value
                            ({x: left}, (first, second)) = value
                            let single = (42,)
                            var pair: (s32, s32) = (1, 2)
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     allow-short-blocks-on-single-line = never
                     align-consecutive-assignments = none
                     align-consecutive-declarations = none
                     align-consecutive-constants = none
                     """
    requireFormat(Source, Expected, Style)
}

// Attach joins brace.
#test
{
    const Source = """func foo()
                      {
                          return
                      }
                      """

    const Expected = """func foo() {
                            return
                        }
                        """

    requireFormat(Source, Expected, "brace-style = attach")
}

// Allman on control blocks.
#test
{
    const Source = """func foo(x: bool)
                      {
                          if x {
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

    requireFormat(Source, Expected, "brace-style = allman")
}

// Break before else.
#test
{
    const Source = """func foo(x: bool)
                      {
                          if x
                          {
                              return
                          } else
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
                            else
                            {
                                return
                            }
                        }
                        """

    requireFormat(Source, Expected, "break-before-else = true")
}

// Join else to brace.
#test
{
    const Source = """func foo(x: bool)
                      {
                          if x
                          {
                              return
                          }
                          else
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
                            } else
                            {
                                return
                            }
                        }
                        """

    requireFormat(Source, Expected, "break-before-else = false")
}

// Compact empty braces.
#test
{
    const Source = """func foo()
                      {
                      }
                      """

    const Expected = "func foo() {}\n"

    requireFormat(Source, Expected, "compact-empty-braces = true")
}

// Short functions never splits.
#test
{
    const Source = """func bar() {}
                      func foo() { bar() }
                      """

    const Expected = """func bar() {}
                        func foo() {
                            bar()
                        }
                        """

    requireFormat(Source, Expected, "allow-short-functions-on-single-line = never")
}

// Short functions never keeps empty.
#test
{
    const Source = "func foo() {}\n"

    requireUnchanged(Source, "allow-short-functions-on-single-line = never")
}

// Source selects definition layout.
#test
{
    const Source = """enum InlineEnum { A, Longer }
                      enum BlockEnum { A,
                          Longer }
                      struct InlineStruct { x: s32, longer: s32 }
                      struct BlockStruct { x: s32,
                          longer: s32 }
                      struct MultiNameStruct { const Before = 1
                          x, y: s32,
                          z: s32 }
                      var inlineTuple: { x: s32, y: s32 }
                      func inline() { first(); second() }
                      func block()
                      { first() }
                      """

    const Expected = """enum InlineEnum { A, Longer }
                        enum BlockEnum
                        {
                            A
                            Longer
                        }
                        struct InlineStruct { x: s32, longer: s32 }
                        struct BlockStruct
                        {
                            x: s32
                            longer: s32
                        }
                        struct MultiNameStruct
                        {
                            const Before = 1
                            x, y: s32
                            z: s32
                        }
                        var inlineTuple: { x: s32, y: s32 }
                        func inline() { first(); second() }
                        func block()
                        {
                            first()
                        }
                        """

    const Style = """brace-style = allman
                     allow-short-enums-on-single-line = source
                     allow-short-structs-on-single-line = source
                     allow-short-functions-on-single-line = source
                     one-enum-value-per-line = true
                     one-struct-field-per-line = true
                     one-statement-per-line = true
                     remove-redundant-semicolons = true
                     """
    requireFormat(Source, Expected, Style)
}

// Short blocks inline joins.
#test
{
    const Source = """func foo(x: bool)
                      {
                          if x
                          {
                              bar()
                          }
                      }
                      func bar() {}
                      """

    const Expected = """func foo(x: bool)
                        {
                            if x { bar() }
                        }
                        func bar() {}
                        """

    requireFormat(Source, Expected, "allow-short-blocks-on-single-line = inline")
}

// Short if never splits.
#test
{
    const Source = """func foo(x: bool)
                      {
                          if x { bar() }
                      }
                      func bar() {}
                      """

    const Expected = """func foo(x: bool)
                        {
                            if x {
                                bar()
                            }
                        }
                        func bar() {}
                        """

    requireFormat(Source, Expected, "allow-short-if-statements-on-single-line = false")
}

// Short loops join.
#test
{
    const Source = """func foo()
                      {
                          for i in 3
                          {
                              bar()
                          }
                      }
                      func bar() {}
                      """

    const Expected = """func foo()
                        {
                            for i in 3 { bar() }
                        }
                        func bar() {}
                        """

    requireFormat(Source, Expected, "allow-short-loops-on-single-line = true")
}

// Short enums split.
#test
{
    const Source = "enum E { A }\n"

    const Expected = """enum E {
                            A
                        }
                        """

    requireFormat(Source, Expected, "allow-short-enums-on-single-line = never")
}

// Short case splits.
#test
{
    const Source = """func foo(x: s32)
                      {
                          switch x
                          {
                          case 1: bar()
                          default: bar()
                          }
                      }
                      func bar() {}
                      """

    const Expected = """func foo(x: s32)
                        {
                            switch x
                            {
                            case 1:
                                bar()
                            default:
                                bar()
                            }
                        }
                        func bar() {}
                        """

    requireFormat(Source, Expected, "case-body-style = next-line")
}

// Short case joins.
#test
{
    const Source = """func foo(x: s32)
                      {
                          switch x
                          {
                          case 1:
                              bar()
                          }
                      }
                      func bar() {}
                      """

    const Expected = """func foo(x: s32)
                        {
                            switch x
                            {
                            case 1: bar()
                            }
                        }
                        func bar() {}
                        """

    requireFormat(Source, Expected, "case-body-style = same-line")
}

// Case uniform joins jump table.
#test
{
    const Source = """func foo(x: s32)->s32
                      {
                          switch x
                          {
                          case 1:
                              return 8
                          case 2:
                              return 16
                          default:
                              return 0
                          }
                      }
                      """

    const Expected = """func foo(x: s32)->s32
                        {
                            switch x
                            {
                            case 1: return 8
                            case 2: return 16
                            default: return 0
                            }
                        }
                        """

    requireFormat(Source, Expected, "case-body-style = uniform")
}

// Uniform keeps commented case families compact.
#test
{
    const Source = """func foo(x: s32)->s32
                      {
                          switch x
                          {
                          // First family
                          case 1: return 8
                          case 2: return 16

                          // Second family
                          // The next label owns both header lines.
                          case 3: return 32
                          default: return 0
                          }
                      }
                      """

    requireUnchanged(Source, "case-body-style = uniform")
}

// Uniform keeps case family paragraphs.
#test
{
    const Source = """func foo(x: s32)->s32
                      {
                          switch x
                          {
                          // First family
                          case 1: return 8
                          case 2: return 16

                          // Second family
                          // The next label owns both header lines.
                          case 3: return 32
                          default: return 0
                          }
                      }
                      """

    const Style = """case-body-style = uniform
                     blank-line-between-cases = multi-line
                     blank-line-before-comment-block = always
                     """
    requireUnchanged(Source, Style)
}

// Uniform preserves body comment boundary.
#test
{
    const Source = """func foo(x: s32)->s32
                      {
                          switch x
                          {
                          case 1: return 8
                              // Explain the preceding operation.
                          case 2: return 16
                          }
                          return 0
                      }
                      """

    const Expected = """func foo(x: s32)->s32
                        {
                            switch x
                            {
                            case 1:
                                return 8
                                // Explain the preceding operation.
                            case 2:
                                return 16
                            }
                            return 0
                        }
                        """

    requireFormat(Source, Expected, "case-body-style = uniform")
}

// Uniform preserves trailing comment boundary.
#test
{
    const Source = """func foo(x: s32)->s32
                      {
                          switch x
                          {
                          case 1: return 8 // Keep this note.
                          case 2: return 16
                          }
                          return 0
                      }
                      """

    const Expected = """func foo(x: s32)->s32
                        {
                            switch x
                            {
                            case 1:
                                return 8 // Keep this note.
                            case 2:
                                return 16
                            }
                            return 0
                        }
                        """

    requireFormat(Source, Expected, "case-body-style = uniform")
}

// Case uniform expands mixed switch.
#test
{
    const Source = """func foo(x: s32)->s32
                      {
                          switch x
                          {
                          case 1: return 8
                          case 2:
                              bar()
                              return 16
                          }
                          return 0
                      }
                      func bar() {}
                      """

    const Expected = """func foo(x: s32)->s32
                        {
                            switch x
                            {
                            case 1:
                                return 8
                            case 2:
                                bar()
                                return 16
                            }
                            return 0
                        }
                        func bar() {}
                        """

    requireFormat(Source, Expected, "case-body-style = uniform")
}

// Static if chain aligns and breaks.
#test
{
    const Source = """#static if X
                      {
                          const A = 1
                      } else if Y
                      {
                          const A = 2
                      }
                          else
                      {
                          const A = 3
                      }
                      """

    const Expected = """#static if X
                        {
                            const A = 1
                        }
                        else if Y
                        {
                            const A = 2
                        }
                        else
                        {
                            const A = 3
                        }
                        """

    const Style = """brace-style = allman
                     break-before-else = true
                     indent-style = spaces
                     indent-width = 4
                     """
    requireFormat(Source, Expected, Style)
}

// Static control.
#test
{
    const Source = """func foo()
                      {
                          #static if X
                          {
                              return 1
                          } else if Y
                          {
                              return 2
                          } else
                          {
                              return 3
                          }
                          #static switch 2 {
                          case 1: return 1
                          case 2: return 2
                          default: return 3
                          }
                      }
                      """

    const Expected = """func foo()
                        {
                            #static if X
                            {
                                return 1
                            }
                            else if Y
                            {
                                return 2
                            }
                            else
                            {
                                return 3
                            }
                            #static switch 2
                            {
                            case 1: return 1
                            case 2: return 2
                            default: return 3
                            }
                        }
                        """

    const Style = """brace-style = allman
                     break-before-else = true
                     case-body-style = uniform
                     """
    requireFormat(Source, Expected, Style)
}

// Static if single line chain stays inline.
#test
{
    const Source = "#static if X { const A = 1 } else if Y { const A = 2 } else { const A = 3 }\n"

    const Style = """brace-style = allman
                     break-before-else = true
                     """
    requireUnchanged(Source, Style)
}

// Multi line block content leaves brace lines.
#test
{
    const Source = """func foo(x: bool)
                      {
                          #static if SOME {
                              if x
                              {
                                  return
                              }
                          }
                          if x { a()
                              b() }
                      }
                      func a() {}
                      func b() {}
                      """

    const Expected = """func foo(x: bool)
                        {
                            #static if SOME
                            {
                                if x
                                {
                                    return
                                }
                            }
                            if x
                            {
                                a()
                                b()
                            }
                        }
                        func a() {}
                        func b() {}
                        """

    requireFormat(Source, Expected, "brace-style = allman")
}

// Allman on static if blocks.
#test
{
    const Source = """func foo(x: bool)
                      {
                          #static if SOME {
                              return
                          }
                      }
                      """

    const Expected = """func foo(x: bool)
                        {
                            #static if SOME
                            {
                                return
                            }
                        }
                        """

    requireFormat(Source, Expected, "brace-style = allman")
}

// Short structs keep tuple types.
#test
{
    const Source = """func foo()->{ x: f32, y: f32 }
                      {
                          var result: #returntype
                          return result
                      }
                      var g: { a: s32, b: s32 }
                      """

    requireUnchanged(Source, "allow-short-structs-on-single-line = never")
}

// Short structs still split declarations.
#test
{
    const Source = "struct Point { x: f32, y: f32 }\n"

    const Expected = """struct Point {
                            x: f32, y: f32
                        }
                        """

    requireFormat(Source, Expected, "allow-short-structs-on-single-line = never")
}

// Short functions keep closure arguments.
#test
{
    const Source = """func foo()
                      {
                          bar(func(x: s32) { baz(x) })
                          bar(func|v = 1|(x: s32) { baz(v) })
                      }
                      func bar(cb: func(s32)) {}
                      func baz(x: s32) {}
                      """

    requireUnchanged(Source, "allow-short-functions-on-single-line = never")
}

// Short blocks keep initializer literals.
#test
{
    const Source = """struct Box!{T}
                      {
                          values: [2] T
                      }
                      func foo()
                      {
                          var a = Box!{s32}{values: [21, 34]}
                          var b = struct { field: u16 }{field: 12_u16}
                      }
                      """

    const Style = """allow-short-blocks-on-single-line = never
                     allow-short-structs-on-single-line = never
                     """
    requireUnchanged(Source, Style)
}

// Short functions inline keeps closure bodies.
#test
{
    const Source = """func foo()
                      {
                          bar(func(x: s32)
                          {
                              baz(x)
                          })
                      }
                      func bar(cb: func(s32)) {}
                      func baz(x: s32) {}
                      """

    requireUnchanged(Source, "allow-short-functions-on-single-line = inline")
}

// Remove redundant semicolons.
#test
{
    const Source = """interface IFoo
                      {
                          mtd one();
                          mtd two()->bool fail;
                      }
                      func foo()
                      {
                          a = 1;
                          b = 2; c = 3;
                      }
                      """

    const Expected = """interface IFoo
                        {
                            mtd one()
                            mtd two()->bool fail
                        }
                        func foo()
                        {
                            a = 1
                            b = 2; c = 3
                        }
                        """

    requireFormat(Source, Expected, "remove-redundant-semicolons = true")
}

// Remove condition parentheses.
#test
{
    const Source = """func foo(x: bool)
                      {
                          if (x) {
                              return
                          }
                          if (x) and x {
                              return
                          }
                      }
                      """

    const Expected = """func foo(x: bool)
                        {
                            if x {
                                return
                            }
                            if (x) and x {
                                return
                            }
                        }
                        """

    requireFormat(Source, Expected, "remove-condition-parentheses = true")
}

// Break before where.
#test
{
    const Source = """func foo!{T}(x: T) where T == s32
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

    requireFormat(Source, Expected, "break-before-where = true")
}

// Short closures never splits.
#test
{
    const Source = """func foo()
                      {
                          bar(func() { baz() })
                      }
                      func bar(cb: func()) {}
                      func baz() {}
                      """

    const Expected = """func foo()
                        {
                            bar(func() {
                                baz()
                            })
                        }
                        func bar(cb: func()) {}
                        func baz() {}
                        """

    requireFormat(Source, Expected, "allow-short-closures-on-single-line = never")
}

// Whether the call inside an arm is wrapped is the wrapping pass's decision,
// taken after this one: an arm holding a single statement counts as short
// whatever line the source broke it on. The blank between the arms then has
// to be decided on the layout wrapping actually produced.
#test
{
    const Source = """func bar(v: s32)
                      {
                          switch v
                          {
                          case 1: doIt(a,
                      b)
                          case 2: doOther(x)
                          }
                      }
                      """

    const Expected = """func bar(v: s32)
                        {
                            switch v
                            {
                            case 1: doIt(a,
                                         b)

                            case 2: doOther(x)
                            }
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     indent-case-labels = false
                     case-body-style = uniform
                     blank-line-between-cases = multi-line
                     bin-pack-arguments = one-per-line
                     argument-list-layout = hanging-align
                     """
    requireFormat(Source, Expected, Style)
}

// A `{ ... }` body is not a short arm, and no later pass can make it one.
#test
{
    const Source = """func baz(v: s32)
                      {
                          switch v
                          {
                          case 1: if v > 0
                              {
                                  doIt(a)
                              }
                          case 2: doOther(x)
                          }
                      }
                      """

    const Expected = """func baz(v: s32)
                        {
                            switch v
                            {
                            case 1:
                                if v > 0
                                {
                                    doIt(a)
                                }

                            case 2:
                                doOther(x)
                            }
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     indent-case-labels = false
                     indent-case-blocks = true
                     case-body-style = uniform
                     blank-line-between-cases = multi-line
                     """
    requireFormat(Source, Expected, Style)
}

// Semicolon pushed to end of line by wrapping is removed.
#test
{
    const Source = """func qux()
                      {
                          call(one,
                      two);
                      }
                      """

    const Expected = """func qux()
                        {
                            call(one,
                                 two)
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     remove-redundant-semicolons = true
                     bin-pack-arguments = one-per-line
                     argument-list-layout = hanging-align
                     """
    requireFormat(Source, Expected, Style)
}

// The braces of a type are not a definition body: expanding them into a
// block and dropping the separator commas rewrites the type.
#test
{
    const Source = """var id: HashTable!{string, Array!{{ count: u32,
                      name: string }}}
                      """

    const Expected = """var id: HashTable!{string, Array!{{ count: u32,
                            name: string }}}
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     brace-style = allman
                     one-struct-field-per-line = true
                     allow-short-structs-on-single-line = source
                     align-after-open-bracket = true
                     """
    requireFormat(Source, Expected, Style)
}

// The clauses of a signature, one per line.
#test
{
    const Source = """func longest(a, b: string)->string where result from a or b where a keeps b where ends .x where ends any Pool.items
                      {
                          return a
                      }
                      """

    const Expected = """func longest(a, b: string)->string
                            where result from a or b
                            where a keeps b
                            where ends .x
                            where ends any Pool.items
                        {
                            return a
                        }
                        """

    requireFormat(Source, Expected, "break-before-where = true")
}
