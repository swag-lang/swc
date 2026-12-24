// Chain braces every branch when one needs it.
#test
{
    const Source = """func f(a: s32)
                      {
                          if a > 0
                          {
                              x = 1
                              y = 2
                          }
                          else if a == 0 {
                              x = 4
                          }
                          else {
                              x = 3
                          }
                      }
                      """

    const Expected = """func f(a: s32)
                        {
                            if a > 0
                            {
                                x = 1
                                y = 2
                            }
                            else if a == 0
                            {
                                x = 4
                            }
                            else
                            {
                                x = 3
                            }
                        }
                        """

    requireFormat(Source, Expected, "style = swag")
}

// Chain keeps braces when every branch is one statement.
#test
{
    const Source = """func f(a: s32)
                      {
                          if a > 0
                          {
                              x = 1
                          }
                          else if a == 0 {
                              x = 4
                          }
                          else { x = 5 }
                      }
                      """

    const Expected = """func f(a: s32)
                        {
                            if a > 0
                            {
                                x = 1
                            }
                            else if a == 0
                            {
                                x = 4
                            }
                            else
                            {
                                x = 5
                            }
                        }
                        """

    requireFormat(Source, Expected, "style = swag")
}

// A failure handler owns its `else`, so the outer branch keeps its braces.
#test
{
    const Source = """func f(a: s32)
                      {
                          if a > 0
                          {
                              try g()
                          }
                          else
                          {
                              x = 3
                          }
                      }
                      """

    const Expected = """func f(a: s32)
                        {
                            if a > 0
                            {
                                try g()
                            }
                            else
                            {
                                x = 3
                            }
                        }
                        """

    requireFormat(Source, Expected, "style = swag")
}

// `let` belongs to the scope its braces open: neither branch can change
// form, so the chain stays as written.
#test
{
    const Source = """func f(a: s32)
                      {
                          if a > 0
                          {
                              let y = 1
                          }
                          else
                          {
                              let z = 2
                          }
                      }
                      """

    requireUnchanged(Source, "style = swag")
}

// Chain comment before else stays attached.
#test
{
    const Source = """func f(a: s32)
                      {
                          if a > 0
                          {
                              x = 1
                              y = 2
                          }

                          // Otherwise reset.
                          else
                          {
                              x = 3
                              y = 4
                          }
                      }
                      """

    const Expected = """func f(a: s32)
                        {
                            if a > 0
                            {
                                x = 1
                                y = 2
                            }
                            // Otherwise reset.
                            else
                            {
                                x = 3
                                y = 4
                            }
                        }
                        """

    requireFormat(Source, Expected, "style = swag")
}

// Guarded blocks use one layout.
#test
{
    const Source = """func f(a: s32)
                      {
                          if a == 0 {
                              return
                          }
                          if a == 1
                          {
                              return
                          }
                          if a == 2 {
                              return
                          }
                      }
                      """

    const Expected = """func f(a: s32)
                        {
                            if a == 0
                            {
                                return
                            }

                            if a == 1
                            {
                                return
                            }

                            if a == 2
                            {
                                return
                            }
                        }
                        """

    requireFormat(Source, Expected, "style = swag")
}

// Braced control bodies keep the style's canonical layout.
#test
{
    const Source = """func f(a: s32)
                      {
                          if a == 0 {
                              return
                          }
                          if a == 1
                          {
                              x = 1
                              return
                          }
                      }
                      """

    const Expected = """func f(a: s32)
                        {
                            if a == 0
                            {
                                return
                            }

                            if a == 1
                            {
                                x = 1
                                return
                            }
                        }
                        """

    requireFormat(Source, Expected, "style = swag")
}

// Closure statements expand together.
#test
{
    const Source = """func f()
                      {
                          api.first = func(x)->bool
                          {
                              let y = x + 1
                              return y > 2
                          }
                          api.second = func(x)->bool => x > 3
                          api.third = func(x) { print(x) }
                      }
                      """

    const Expected = """func f()
                        {
                            api.first = func(x)->bool
                            {
                                let y = x + 1
                                return y > 2
                            }

                            api.second = func(x)->bool
                            {
                                return x > 3
                            }

                            api.third = func(x)
                            {
                                print(x)
                            }
                        }
                        """

    requireFormat(Source, Expected, "style = swag")
}

// Closure statements compact together.
#test
{
    const Source = """func f()
                      {
                          api.first = func(x)->bool
                          {
                              return x > 2
                          }
                          api.second = func(x)->bool => x > 3
                          api.third = func(x)
                          {
                              print(x)
                          }
                      }
                      """

    const Expected = """func f()
                        {
                            api.first  = func(x)->bool => x > 2
                            api.second = func(x)->bool => x > 3
                            api.third  = func(x) { print(x) }
                        }
                        """

    requireFormat(Source, Expected, "style = swag")
}

// Closure items of one list expand together.
#test
{
    const Source = """func f()
                      {
                          host.set({
                              first: func(x)->bool
                              {
                                  let y = x + 1
                                  return y > 2
                              },
                              second: func(x) { print(x) }})
                      }
                      """

    const Expected = """func f()
                        {
                            host.set({
                                first: func(x)->bool
                                {
                                    let y = x + 1
                                    return y > 2
                                },
                                second: func(x)
                                {
                                    print(x)
                                }})
                        }
                        """

    requireFormat(Source, Expected, "style = swag")
}

// Explicit function grouping joins one line siblings.
#test
{
    const Source = """impl A
                      {
                          mtd count()->u64 => 5

                          // Drops everything.
                          mtd drop()
                          {
                              .free()
                          }

                          mtd size()->u64
                          {
                              return 4
                          }
                      }
                      """

    const Expected = """impl A
                        {
                            mtd count()->u64 => 5

                            // Drops everything.
                            mtd drop() { .free() }

                            mtd size()->u64 => 4
                        }
                        """

    const Style = """style = swag
                     uniform-function-bodies = across-blanks
                     """
    requireFormat(Source, Expected, Style)
}

// Methods of every size live side by side: a long one is no reason to
// expand its one-line neighbours, nor to join a short one.
#test
{
    const Source = """impl A
                      {
                          mtd count()->u64 => 5

                          mtd drop()
                          {
                              .free()
                          }

                          mtd reset()
                          {
                              .free()
                              .count = 0
                          }
                      }
                      """

    requireUnchanged(Source, "style = swag")
}

// Every family can be turned off.
#test
{
    const Source = """func f(a: s32)
                      {
                          if a > 0
                          {
                              x = 1
                              y = 2
                          }
                          else {
                              x = 3
                          }
                          if a == 0 {
                              return
                          }
                          if a == 1
                          {
                              return
                          }

                          api.first = func(x)->bool
                          {
                              let y = x + 1
                              return y > 2
                          }

                          api.second = func(x)->bool => x > 3
                      }
                      """

    const Expected = """func f(a: s32)
                        {
                            if a > 0
                            {
                                x = 1
                                y = 2
                            }
                            else
                            {
                                x = 3
                            }

                            if a == 0
                            {
                                return
                            }

                            if a == 1
                            {
                                return
                            }

                            api.first = func(x)->bool
                            {
                                let y = x + 1
                                return y > 2
                            }

                            api.second = func(x)->bool => x > 3
                        }
                        """

    const Style = """style = swag
                     uniform-guard-bodies = none
                     uniform-closure-bodies = none
                     uniform-function-bodies = none
                     """
    requireFormat(Source, Expected, Style)
}
