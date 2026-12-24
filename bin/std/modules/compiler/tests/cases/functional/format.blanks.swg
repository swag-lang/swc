// Max consecutive empty lines unlimited.
#test
{
    const Source = """func foo()
                      {
                          a = 1




                          b = 2
                      }
                      """

    requireUnchanged(Source, "max-consecutive-empty-lines = 0")
}

// Max consecutive empty lines collapses.
#test
{
    const Source = """func foo()
                      {
                          a = 1




                          b = 2
                      }
                      """

    const Expected = """func foo()
                        {
                            a = 1


                            b = 2
                        }
                        """

    requireFormat(Source, Expected, "max-consecutive-empty-lines = 2")
}

// Max consecutive empty lines one.
#test
{
    const Source = """func foo()
                      {
                          a = 1



                          b = 2
                      }
                      """

    const Expected = """func foo()
                        {
                            a = 1

                            b = 2
                        }
                        """

    requireFormat(Source, Expected, "max-consecutive-empty-lines = 1")
}

// After opening brace never.
#test
{
    const Source = """func foo()
                      {


                          a = 1
                      }
                      """

    const Expected = """func foo()
                        {
                            a = 1
                        }
                        """

    const Style = """blank-line-after-opening-brace = never
                     max-consecutive-empty-lines = 0
                     """
    requireFormat(Source, Expected, Style)
}

// After opening brace preserve.
#test
{
    const Source = """func foo()
                      {


                          a = 1
                      }
                      """

    const Style = """blank-line-after-opening-brace = preserve
                     max-consecutive-empty-lines = 0
                     """
    requireUnchanged(Source, Style)
}

// After opening brace always.
#test
{
    const Source = """func foo()
                      {
                          a = 1
                      }
                      """

    const Expected = """func foo()
                        {

                            a = 1
                        }
                        """

    requireFormat(Source, Expected, "blank-line-after-opening-brace = always")
}

// Before closing brace never.
#test
{
    const Source = """func foo()
                      {
                          a = 1


                      }
                      """

    const Expected = """func foo()
                        {
                            a = 1
                        }
                        """

    const Style = """blank-line-before-closing-brace = never
                     max-consecutive-empty-lines = 0
                     """
    requireFormat(Source, Expected, Style)
}

// Before closing brace preserve.
#test
{
    const Source = """func foo()
                      {
                          a = 1


                      }
                      """

    const Style = """blank-line-before-closing-brace = preserve
                     max-consecutive-empty-lines = 0
                     """
    requireUnchanged(Source, Style)
}

// Before closing brace always.
#test
{
    const Source = """func foo()
                      {
                          a = 1
                      }
                      """

    const Expected = """func foo()
                        {
                            a = 1

                        }
                        """

    requireFormat(Source, Expected, "blank-line-before-closing-brace = always")
}

// Around access blocks always.
#test
{
    const Source = """struct Record
                      {
                          public
                          {
                              first: s32
                          }
                          cached: bool
                          public
                          {
                              value: s32
                              readonly
                              {
                                  count: s32
                              }
                          }
                      }
                      """

    const Expected = """struct Record
                        {
                            public
                            {
                                first: s32
                            }

                            cached: bool

                            public
                            {
                                value: s32

                                readonly
                                {
                                    count: s32
                                }
                            }
                        }
                        """

    const Style = """blank-line-before-access-block = always
                     blank-line-after-access-block = always
                     """
    requireFormat(Source, Expected, Style)
}

// Access block keeps its comment.
#test
{
    const Source = """struct Record
                      {
                          cached: bool
                          // The fields set once the record is attached.
                          late
                          {
                              owner: *Record
                          }
                      }
                      """

    const Expected = """struct Record
                        {
                            cached: bool

                            // The fields set once the record is attached.
                            late
                            {
                                owner: *Record
                            }
                        }
                        """

    requireFormat(Source, Expected, "blank-line-before-access-block = always")
}

// Around access blocks never.
#test
{
    const Source = """struct Record
                      {

                          public
                          {
                              first: s32
                          }

                          cached: bool

                          readonly
                          {
                              count: s32
                          }

                      }
                      """

    const Expected = """struct Record
                        {
                            public
                            {
                                first: s32
                            }
                            cached: bool
                            readonly
                            {
                                count: s32
                            }
                        }
                        """

    const Style = """blank-line-before-access-block = never
                     blank-line-after-access-block = never
                     max-consecutive-empty-lines = 0
                     """
    requireFormat(Source, Expected, Style)
}

// Around access blocks preserve.
#test
{
    const Source = """struct Record
                      {
                          cached: bool

                          public
                          {
                              value: s32
                          }

                          tail: bool
                      }
                      """

    const Style = """blank-line-before-access-block = preserve
                     blank-line-after-access-block = preserve
                     max-consecutive-empty-lines = 0
                     """
    requireUnchanged(Source, Style)
}

// Trim trailing newlines collapses to one.
#test
{
    const Source = """func foo()
                      {
                          a = 1
                      }



                      """

    const Expected = """func foo()
                        {
                            a = 1
                        }
                        """

    const Style = """trim-trailing-newlines = true
                     max-consecutive-empty-lines = 0
                     """
    requireFormat(Source, Expected, Style)
}

// Trim trailing newlines disabled.
#test
{
    const Source = """func foo()
                      {
                          a = 1
                      }



                      """

    const Style = """trim-trailing-newlines = false
                     max-consecutive-empty-lines = 0
                     """
    requireUnchanged(Source, Style)
}

// Combined block edges.
#test
{
    const Source = """func foo()
                      {


                          a = 1


                          b = 2


                      }
                      """

    const Expected = """func foo()
                        {
                            a = 1


                            b = 2
                        }
                        """

    const Style = """blank-line-after-opening-brace = never
                     blank-line-before-closing-brace = never
                     max-consecutive-empty-lines = 0
                     """
    requireFormat(Source, Expected, Style)
}

// Before function always.
#test
{
    const Source = """func foo()
                      {
                          a = 1
                      }
                      func bar()
                      {
                          b = 2
                      }
                      """

    const Expected = """func foo()
                        {
                            a = 1
                        }

                        func bar()
                        {
                            b = 2
                        }
                        """

    requireFormat(Source, Expected, "blank-line-before-function-definition = always")
}

// Before function keeps doc comment attached.
#test
{
    const Source = """func foo()
                      {
                          a = 1
                      }
                      // Doc for bar.
                      #[Swag.Inline]
                      func bar()
                      {
                          b = 2
                      }
                      """

    const Expected = """func foo()
                        {
                            a = 1
                        }

                        // Doc for bar.
                        #[Swag.Inline]
                        func bar()
                        {
                            b = 2
                        }
                        """

    requireFormat(Source, Expected, "blank-line-before-function-definition = always")
}

// Before function keeps short forms stacked.
#test
{
    const Source = """interface IFoo
                      {
                          mtd one()
                          mtd two()
                      }
                      func square(x: s32) => x * x
                      func cube(x: s32) => x * x * x
                      """

    requireUnchanged(Source, "blank-line-before-function-definition = always")
}

// Before type always.
#test
{
    const Source = """struct Point
                      {
                          x: f32
                      }
                      enum Kind
                      {
                          One
                      }
                      """

    const Expected = """struct Point
                        {
                            x: f32
                        }

                        enum Kind
                        {
                            One
                        }
                        """

    requireFormat(Source, Expected, "blank-line-before-type-definition = always")
}

// Before comment block always.
#test
{
    const Source = """func foo()
                      {
                          a = 1
                          // Second part.
                          b = 2
                      }
                      """

    const Expected = """func foo()
                        {
                            a = 1

                            // Second part.
                            b = 2
                        }
                        """

    requireFormat(Source, Expected, "blank-line-before-comment-block = always")
}

// Before comment block keeps block start and runs.
#test
{
    const Source = """func foo()
                      {
                          // First comment: right after the brace.
                          // Second line of the same block.
                          a = 1
                      }
                      """

    requireUnchanged(Source, "blank-line-before-comment-block = always")
}

// Before comment block keeps inline body start.
#test
{
    const Source = """func foo(ready: bool)
                      {
                          if ready {

                              // First comment in the inline body.
                              work()
                          }
                      }
                      """

    const Expected = """func foo(ready: bool)
                        {
                            if ready {
                                // First comment in the inline body.
                                work()
                            }
                        }
                        """

    const Style = """blank-line-before-comment-block = always
                     blank-line-after-opening-brace = never
                     """
    requireFormat(Source, Expected, Style)
}

// After global block inserts blank.
#test
{
    const Source = """#global private
                      const A = 1
                      """

    const Expected = """#global private

                        const A = 1
                        """

    requireFormat(Source, Expected, "blank-line-after-global-block = always")
}

// After global then using blocks.
#test
{
    const Source = """#global private
                      using Alpha
                      using Beta
                      const A = 1
                      """

    const Expected = """#global private

                        using Alpha
                        using Beta

                        const A = 1
                        """

    const Style = """blank-line-after-global-block = always
                     blank-line-after-using-block = always
                     """
    requireFormat(Source, Expected, Style)
}

// Between cases multi line.
#test
{
    const Source = """func foo(x: s32)
                      {
                          switch x
                          {
                          case 1: bar()
                          case 2: bar()
                          case 3:
                              bar()
                              bar()
                          case 4: bar()
                          }
                      }
                      func bar() {}
                      """

    const Expected = """func foo(x: s32)
                        {
                            switch x
                            {
                            case 1: bar()
                            case 2: bar()

                            case 3:
                                bar()
                                bar()

                            case 4: bar()
                            }
                        }
                        func bar() {}
                        """

    requireFormat(Source, Expected, "blank-line-between-cases = multi-line")
}

// Between cases never removes blanks.
#test
{
    const Source = """func foo(x: s32)
                      {
                          switch x
                          {
                          case 1: bar()

                          case 2: bar()
                          }
                      }
                      func bar() {}
                      """

    const Expected = """func foo(x: s32)
                        {
                            switch x
                            {
                            case 1: bar()
                            case 2: bar()
                            }
                        }
                        func bar() {}
                        """

    requireFormat(Source, Expected, "blank-line-between-cases = never")
}

// After standalone closing brace always.
#test
{
    const Source = """func foo(x: bool)
                      {
                          if x
                          {
                              a = 1
                          }
                          b = 2
                      }
                      """

    const Expected = """func foo(x: bool)
                        {
                            if x
                            {
                                a = 1
                            }

                            b = 2
                        }
                        """

    requireFormat(Source, Expected, "blank-line-after-standalone-closing-brace = always")
}

// After standalone closing brace never.
#test
{
    const Source = """func foo(x: bool)
                      {
                          if x
                          {
                              a = 1
                          }

                          b = 2
                      }
                      """

    const Expected = """func foo(x: bool)
                        {
                            if x
                            {
                                a = 1
                            }
                            b = 2
                        }
                        """

    requireFormat(Source, Expected, "blank-line-after-standalone-closing-brace = never")
}

// After standalone closing brace preserve.
#test
{
    const Source = """func foo(x: bool)
                      {
                          if x
                          {
                              a = 1
                          }

                          b = 2
                      }
                      """

    requireUnchanged(Source, "blank-line-after-standalone-closing-brace = preserve")
}

// After standalone closing brace keeps else attached.
#test
{
    const Source = """func foo(x: bool)
                      {
                          if x
                          {
                              a = 1
                          }
                          else
                          {
                              b = 2
                          }
                      }
                      """

    requireUnchanged(Source, "blank-line-after-standalone-closing-brace = always")
}
