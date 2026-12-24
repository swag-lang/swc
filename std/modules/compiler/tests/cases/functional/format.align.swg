// Consecutive assignments.
#test
{
    const Source = """func foo()
                      {
                          var a = 0
                          var bb = 0
                          a = 1
                          bb = 22
                      }
                      """

    const Expected = """func foo()
                        {
                            var a = 0
                            var bb = 0
                            a  = 1
                            bb = 22
                        }
                        """

    requireFormat(Source, Expected, "align-consecutive-assignments = consecutive")
}

// Consecutive aliases.
#test
{
    const Source = """alias A      = u8
                      alias Longer = u16
                      alias X = u32
                      """

    const Expected = """alias A      = u8
                        alias Longer = u16
                        alias X      = u32
                        """

    const Style = """normalize-horizontal-whitespace = true
                     align-consecutive-aliases = consecutive
                     """
    requireFormat(Source, Expected, Style)
}

// Aliases across attributes and blank lines.
#test
{
    const Source = """#[Swag.Strict]
                      public alias A = u8

                      #[Swag.Strict]
                      public alias LongerName = u16
                      """

    const Expected = """#[Swag.Strict]
                        public alias A          = u8

                        #[Swag.Strict]
                        public alias LongerName = u16
                        """

    const Style = """normalize-horizontal-whitespace = true
                     align-consecutive-aliases = across-blanks
                     """
    requireFormat(Source, Expected, Style)
}

// Assignments break on indentation.
#test
{
    const Source = """func foo(index: s32)
                      {
                          if index != 0 {
                              len = append(len, 1)
                          }
                          len     = append(len, 2)
                          len     = append(len, 3)
                      }
                      """

    const Expected = """func foo(index: s32)
                        {
                            if index != 0 {
                                len = append(len, 1)
                            }
                            len = append(len, 2)
                            len = append(len, 3)
                        }
                        """

    requireFormat(Source, Expected, "align-consecutive-assignments = consecutive")
}

// Assignments break on blank line.
#test
{
    const Source = """func foo()
                      {
                          var a = 0
                          var bbb = 0
                          a = 1

                          bbb = 22
                      }
                      """

    requireUnchanged(Source, "align-consecutive-assignments = consecutive")
}

// Assignments across blanks.
#test
{
    const Source = """func foo()
                      {
                          var a = 0
                          var bbb = 0
                          a = 1

                          bbb = 22
                      }
                      """

    const Expected = """func foo()
                        {
                            var a = 0
                            var bbb = 0
                            a   = 1

                            bbb = 22
                        }
                        """

    requireFormat(Source, Expected, "align-consecutive-assignments = across-blanks")
}

// Consecutive declarations.
#test
{
    const Source = """func foo()
                      {
                          var x: s32 = 0
                          var yyy: f64 = 0
                      }
                      """

    const Expected = """func foo()
                        {
                            var x:   s32 = 0
                            var yyy: f64 = 0
                        }
                        """

    requireFormat(Source, Expected, "align-consecutive-declarations = consecutive")
}

// Control declarations break declaration groups.
#test
{
    const Source = """func foo()
                      {
                          let afterPage    = 1
                          if let nextPages = find(afterPage) where nextPages.contains(afterPage)
                          {
                          }
                      }
                      """

    const Expected = """func foo()
                        {
                            let afterPage = 1
                            if let nextPages = find(afterPage) where nextPages.contains(afterPage)
                            {
                            }
                        }
                        """

    const Style = """normalize-horizontal-whitespace = true
                     align-consecutive-declarations = consecutive
                     align-declaration-initializers = true
                     """
    requireFormat(Source, Expected, Style)
}

// Consecutive constants.
#test
{
    const Source = """const A = 1
                      const BBB = 22
                      """

    const Expected = """const A   = 1
                        const BBB = 22
                        """

    requireFormat(Source, Expected, "align-consecutive-constants = consecutive")
}

// Struct fields.
#test
{
    const Source = """struct S
                      {
                          x: s32
                          yyy: f64
                      }
                      """

    const Expected = """struct S
                        {
                            x:   s32
                            yyy: f64
                        }
                        """

    requireFormat(Source, Expected, "align-struct-fields = consecutive")
}

// Tagged union cases.
#test
{
    const Source = """struct S
                      {
                          using shape: union(Kind)
                          {
                              case .Circle: radius: f32
                              case .Rect, .Square: size: {w, h: f32}
                          }
                      }
                      """

    const Expected = """struct S
                        {
                            using shape: union(Kind)
                            {
                                case .Circle:        radius: f32
                                case .Rect, .Square: size:   {w, h: f32}
                            }
                        }
                        """

    requireFormat(Source, Expected, "align-struct-fields = consecutive")
}

// Enum values.
#test
{
    const Source = """enum E
                      {
                          A = 1
                          BBB = 2
                      }
                      """

    const Expected = """enum E
                        {
                            A   = 1
                            BBB = 2
                        }
                        """

    requireFormat(Source, Expected, "align-enum-values = consecutive")
}

// None removes alignment.
#test
{
    const Source = """const A   = 1
                      const BBB = 22
                      """

    const Expected = """const A = 1
                        const BBB = 22
                        """

    requireFormat(Source, Expected, "align-consecutive-constants = none")
}

// Trailing comments.
#test
{
    const Source = """func foo()
                      {
                          var a = 0 // one
                          var bb = 0    // two
                      }
                      """

    const Expected = """func foo()
                        {
                            var a = 0      // one
                            var bb = 0     // two
                        }
                        """

    const Style = """align-trailing-comments = true
                     trailing-comment-min-spaces = 5
                     """
    requireFormat(Source, Expected, Style)
}

// Trailing comments break on indentation.
#test
{
    const Source = """func foo(x: bool)
                      {
                          if x {
                              a = 1 // nested
                          }
                          longer = 2 // outer one
                          b = 3 // outer two
                      }
                      """

    const Expected = """func foo(x: bool)
                        {
                            if x {
                                a = 1     // nested
                            }
                            longer = 2     // outer one
                            b = 3          // outer two
                        }
                        """

    const Style = """align-trailing-comments = true
                     trailing-comment-min-spaces = 5
                     """
    requireFormat(Source, Expected, Style)
}

// Trailing comments ignore long outliers.
#test
{
    const Source = """const A = 1 // Small entry.
                      const Long = someFunctionWithManyArguments(1, 2, 3) // Long entry.
                      const B = 22 // Another small entry.
                      """

    const Expected = """const A = 1   // Small entry.
                        const Long = someFunctionWithManyArguments(1, 2, 3)  // Long entry.
                        const B = 22  // Another small entry.
                        """

    const Style = """align-trailing-comments = true
                     trailing-comment-min-spaces = 2
                     align-outlier-gap = 8
                     """
    requireFormat(Source, Expected, Style)
}

// Trailing comment column limit keeps one space.
#test
{
    const Source = """const A = 1 // First.
                      const B = 22 // Second.
                      """

    const Expected = """const A = 1  // First.
                        const B = 22 // Second.
                        """

    const Style = """align-trailing-comments = true
                     trailing-comment-min-spaces = 5
                     trailing-comment-max-column = 10
                     """
    requireFormat(Source, Expected, Style)
}

// Trailing comments normalized.
#test
{
    const Source = """func foo()
                      {
                          var a = 0      // one
                          var bb = 0     // two
                      }
                      """

    const Expected = """func foo()
                        {
                            var a = 0 // one
                            var bb = 0 // two
                        }
                        """

    const Style = """align-trailing-comments = false
                     trailing-comment-min-spaces = 1
                     """
    requireFormat(Source, Expected, Style)
}

// Fat arrows consecutive.
#test
{
    const Source = """func square(x: s32) => x * x
                      func longerName(x: s32) => x + 1
                      """

    const Expected = """func square(x: s32)     => x * x
                        func longerName(x: s32) => x + 1
                        """

    requireFormat(Source, Expected, "align-fat-arrows = consecutive")
}

// Fat arrows break on plain function.
#test
{
    const Source = """func square(x: s32) => x * x
                      func plain()
                      {
                          return
                      }
                      func cube(x: s32) => x * x * x
                      """

    requireUnchanged(Source, "align-fat-arrows = consecutive")
}

// Singleton tightens stale padding.
#test
{
    const Source = """struct S
                      {
                          aaaa: s32
                          bb:   s32

                          // isolated field keeps no stale manual padding
                          lone:            s32
                      }
                      """

    const Expected = """struct S
                        {
                            aaaa: s32
                            bb:   s32

                            // isolated field keeps no stale manual padding
                            lone: s32
                        }
                        """

    requireFormat(Source, Expected, "align-struct-fields = consecutive")
}

// Struct fields with type qualifiers.
#test
{
    const Source = """struct Wnd {}
                      struct EditView
                      {
                          using wnd: Wnd
                          main: *Wnd
                          capture: maybe *Wnd
                          zoom: f32 = 1
                          inPlaceEdit: bool
                      }
                      """

    const Expected = """struct Wnd {}
                        struct EditView
                        {
                            using wnd:   Wnd
                            main:        *Wnd
                            capture:     maybe *Wnd
                            zoom:        f32 = 1
                            inPlaceEdit: bool
                        }
                        """

    requireFormat(Source, Expected, "align-struct-fields = consecutive")
}

// Mixed typed / untyped / initialized fields line up in two columns: the
// type column (after `:`) and the initializer column (`=`).
#test
{
    const Source = """struct GameInfo
                      {
                          gameStatus: String
                          whiteTurn = true
                          castle: bool = true
                          priseEnPassant = -1
                          possibleMoves: Array
                          selectedCell = -1
                      }
                      """

    const Expected = """struct GameInfo
                        {
                            gameStatus:    String
                            whiteTurn           = true
                            castle:        bool = true
                            priseEnPassant      = -1
                            possibleMoves: Array
                            selectedCell        = -1
                        }
                        """

    const Style = """align-struct-fields = consecutive
                     align-struct-field-initializers = true
                     """
    requireFormat(Source, Expected, Style)
}

// Without the grid option, the untyped field still fragments the type
// groups: each colon field is a singleton tightened to one space.
#test
{
    const Source = """struct S
                      {
                          aaaa: s32
                          b = 1
                          cc: s32
                      }
                      """

    const Expected = """struct S
                        {
                            aaaa: s32
                            b = 1
                            cc: s32
                        }
                        """

    requireFormat(Source, Expected, "align-struct-fields = consecutive")
}

// Declaration grid initializers.
#test
{
    const Source = """func foo()
                      {
                          var x: s32 = 0
                          var yyy = 1
                          var z: bool = true
                      }
                      """

    const Expected = """func foo()
                        {
                            var x: s32  = 0
                            var yyy     = 1
                            var z: bool = true
                        }
                        """

    const Style = """align-consecutive-declarations = consecutive
                     align-declaration-initializers = true
                     """
    requireFormat(Source, Expected, Style)
}

// Constants align the value by default; the grid option adds the type
// column so `const NAME: Type = value` lines up on both `:` and `=`.
#test
{
    const Source = """const A: s32 = 1
                      const BBB = 22
                      const C: bool = true
                      """

    const Expected = """const A: s32  = 1
                        const BBB     = 22
                        const C: bool = true
                        """

    const Style = """align-consecutive-constants = consecutive
                     align-constant-types = true
                     """
    requireFormat(Source, Expected, Style)
}

// Qualified constant grid types.
#test
{
    const Source = """private const A: s32 = 1
                      private const BBB = 22
                      private const C: bool = true
                      """

    const Expected = """private const A: s32  = 1
                        private const BBB     = 22
                        private const C: bool = true
                        """

    const Style = """align-consecutive-constants = consecutive
                     align-constant-types = true
                     """
    requireFormat(Source, Expected, Style)
}

// Qualified declaration prefixes.
#test
{
    const Source = """private var x: s32 = 0
                      private var yyy = 1
                      private var z: bool = true

                      struct S
                      {
                          public a: s32
                          public longer: u64
                      }

                      private func square(x: s32) => x * x
                      private func longerName(x: s32) => x + 1
                      """

    const Expected = """private var x: s32  = 0
                        private var yyy     = 1
                        private var z: bool = true

                        struct S
                        {
                            public a:      s32
                            public longer: u64
                        }

                        private func square(x: s32)     => x * x
                        private func longerName(x: s32) => x + 1
                        """

    const Style = """align-consecutive-declarations = consecutive
                     align-declaration-initializers = true
                     align-struct-fields = consecutive
                     align-fat-arrows = consecutive
                     """
    requireFormat(Source, Expected, Style)
}

// Case bodies consecutive.
#test
{
    const Source = """func foo(x: s32)->s32
                      {
                          switch x
                          {
                          case 1: return 8
                          case 100: return 192
                          default: return 0
                          }
                      }
                      """

    const Expected = """func foo(x: s32)->s32
                        {
                            switch x
                            {
                            case 1:   return 8
                            case 100: return 192
                            default:  return 0
                            }
                        }
                        """

    requireFormat(Source, Expected, "align-case-bodies = consecutive")
}

// Array columns.
#test
{
    const Source = """const T = [
                          { "a", 1 },
                          { "bbb", 22 },
                      ]
                      """

    const Expected = """const T = [
                            { "a",   1 },
                            { "bbb", 22 },
                        ]
                        """

    requireFormat(Source, Expected, "align-array-columns = true")
}

// Array columns skips ragged rows.
#test
{
    const Source = """const T = [
                          { "a", 1 },
                          { "bbb" },
                      ]
                      """

    requireUnchanged(Source, "align-array-columns = true")
}

// Padding the `=` pushes `func(` five columns right; the wrapped parameter
// line has to travel with it instead of staying at the source column.
#test
{
    const Source = """alias LongerName = u8
                      alias Short = func(a: u8, b: u8,
                                         c: u8)
                      """

    const Expected = """alias LongerName = u8
                        alias Short      = func(a: u8, b: u8,
                                                c: u8)
                        """

    const Style = """indent-style = spaces
                     normalize-horizontal-whitespace = true
                     align-consecutive-aliases = consecutive
                     align-after-open-bracket = true
                     """
    requireFormat(Source, Expected, Style)
}

// After open bracket uses literal brace.
#test
{
    const Source = """func foo()
                      {
                          add({a: 1,
                          b: 2})
                      }
                      """

    const Expected = """func foo()
                        {
                            add({a: 1,
                                 b: 2})
                        }
                        """

    const Style = """indent-style = spaces
                     align-after-open-bracket = true
                     """
    requireFormat(Source, Expected, Style)
}

// The `[` ends its line, so it carries no item to align with: the rows
// keep the statement's continuation indent instead of marching right.
#test
{
    const Source = """const T = [
                          1, 2,
                          3, 4]
                      """

    const Style = """indent-style = spaces
                     align-after-open-bracket = true
                     """
    requireUnchanged(Source, Style)
}

// The wrapped operand belongs to the argument list, not to the statement:
// anchoring it on `bar` would pull it out of the call.
#test
{
    const Source = """func foo()
                      {
                          bar(aaa,
                              bbb ==
                              ccc)
                      }
                      """

    const Style = """indent-style = spaces
                     align-operands = true
                     """
    requireUnchanged(Source, Style)
}

// Operands outside bracket anchor on statement.
#test
{
    const Source = """func foo()
                      {
                          let x = aaa ==
                          bbb
                      }
                      """

    const Expected = """func foo()
                        {
                            let x = aaa ==
                                    bbb
                        }
                        """

    const Style = """indent-style = spaces
                     align-operands = true
                     """
    requireFormat(Source, Expected, Style)
}

// A constraint's `where` leads its clause like a control keyword: the wrapped
// conditions line up under the first one, not under the keyword.
#test
{
    const Source = """func foo!{op: u32}()
                          where op == 1 or
                          op == 2
                      {
                      }
                      """

    const Expected = """func foo!{op: u32}()
                            where op == 1 or
                                  op == 2
                        {
                        }
                        """

    const Style = """indent-style = spaces
                     align-operands = true
                     """
    requireFormat(Source, Expected, Style)
}

// Outlier gap leaves long line alone.
#test
{
    const Source = """func foo()
                      {
                          a = 1
                          bb = 2
                          thisNameIsFarLongerThanTheOthers = 3
                      }
                      """

    const Expected = """func foo()
                        {
                            a  = 1
                            bb = 2
                            thisNameIsFarLongerThanTheOthers = 3
                        }
                        """

    const Style = """align-consecutive-assignments = consecutive
                     align-outlier-gap = 16
                     """
    requireFormat(Source, Expected, Style)
}

// Every step is inside the allowed gap, so the whole run is one table even
// though the first and last names are far apart.
#test
{
    const Source = """func foo()
                      {
                          a = 1
                          aaaaaaaaaa = 2
                          aaaaaaaaaaaaaaaaaaaa = 3
                      }
                      """

    const Expected = """func foo()
                        {
                            a                    = 1
                            aaaaaaaaaa           = 2
                            aaaaaaaaaaaaaaaaaaaa = 3
                        }
                        """

    const Style = """align-consecutive-assignments = consecutive
                     align-outlier-gap = 16
                     """
    requireFormat(Source, Expected, Style)
}

// A pair that only stands next to each other keeps its column; the two
// lines isolated at either end of the group are left with one space.
#test
{
    const Source = """func foo()
                      {
                          a = 1
                          someMiddleName = 2
                          someMiddleNam = 3
                          andThisOneIsTheLongestNameOfThemAll = 4
                      }
                      """

    const Expected = """func foo()
                        {
                            a = 1
                            someMiddleName = 2
                            someMiddleNam  = 3
                            andThisOneIsTheLongestNameOfThemAll = 4
                        }
                        """

    const Style = """align-consecutive-assignments = consecutive
                     align-outlier-gap = 8
                     """
    requireFormat(Source, Expected, Style)
}

// The blank-line cap is applied when the gap is rendered, so a run of three
// that comes out as one must not break the group on the way there.
#test
{
    const Source = """alias Short = s32



                      alias LongerName = s32
                      """

    const Expected = """alias Short      = s32

                        alias LongerName = s32
                        """

    const Style = """align-consecutive-aliases = across-blanks
                     max-consecutive-empty-lines = 1
                     """
    requireFormat(Source, Expected, Style)
}

// `internal` alone on a line is the first half of the field below it, so the
// three fields are one column, not three groups of one.
#test
{
    const Source = """struct Mixed
                      {
                          internal
                          hash: u32
                          readonly
                          key: u64
                          other: f32
                      }
                      """

    const Expected = """struct Mixed
                        {
                            internal
                            hash:  u32
                            readonly
                            key:   u64
                            other: f32
                        }
                        """

    requireFormat(Source, Expected, "align-struct-fields = consecutive")
}

// Alignment pads `let col` after wrapping has already placed the arguments
// under the open parenthesis. The wrapped lines have to move with it, or the
// file only settles on the next run of the formatter.
#test
{
    const Source = """func foo()
                      {
                          let alpha = 1
                          let col = make(a,
                      b, c)
                      }
                      """

    const Expected = """func foo()
                        {
                            let alpha = 1
                            let col   = make(a,
                                             b,
                                             c)
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     align-consecutive-declarations = consecutive
                     align-declaration-initializers = true
                     bin-pack-arguments = one-per-line
                     argument-list-layout = hanging-align
                     """
    requireFormat(Source, Expected, Style)
}
