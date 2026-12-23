// Bitwise chains inside cast.
#test
{
    const Source = """func read(bytes: [..] const u8)->u32
                      {
                          return cast(u32, (bytes[0] << 24 | bytes[1] << 16 | bytes[2] << 8 | bytes[3]))
                      }
                      """

    const Expected = """func read(bytes: [..] const u8)->u32
                        {
                            return cast(u32,
                                        (bytes[0] << 24 |
                                         bytes[1] << 16 |
                                         bytes[2] << 8 |
                                         bytes[3]))
                        }
                        """

    const Style = """style = swag
                     bitwise-chain-column-limit = 50
                     """
    requireFormat(Source, Expected, Style)
}

// Swag style uses default bitwise width.
#test
{
    const Source = "func probe()->u32 => firstOperandWithAnUnusuallyLongDescriptiveName | secondOperandWithAnUnusuallyLongDescriptiveName | thirdOperandWithAnUnusuallyLongDescriptiveName\n"

    const Expected = """func probe()->u32 => firstOperandWithAnUnusuallyLongDescriptiveName |
                                             secondOperandWithAnUnusuallyLongDescriptiveName |
                                             thirdOperandWithAnUnusuallyLongDescriptiveName
                        """

    requireFormat(Source, Expected, "style = swag")
}

// Bitwise chains honor operator position.
#test
{
    const Source = """func f()->u32
                      {
                          return firstLongOperand | secondLongOperand | thirdLongOperand
                      }
                      """

    const Expected = """func f()->u32
                        {
                            return firstLongOperand
                                   | secondLongOperand
                                   | thirdLongOperand
                        }
                        """

    requireFormat(Source, Expected, "bitwise-chain-column-limit = 30\nbreak-before-binary-operators = before")
    requireUnchanged(Source, "bitwise-chain-column-limit = 30\nbreak-before-binary-operators = none")
}

// Bitwise chains honor single line arguments.
#test
{
    const Source = """func f()
                      {
                          consume(firstLongOperand | secondLongOperand | thirdLongOperand)
                      }
                      """

    const Style = """bitwise-chain-column-limit = 30
                     force-single-line-argument-lists = true
                     """
    requireUnchanged(Source, Style)
}

// Bitwise chains preserve authored layout.
#test
{
    const Source = """func f()->u32
                      {
                          return firstLongOperand | secondLongOperand | thirdLongOperand |
                                 fourthLongOperand
                      }
                      """

    requireUnchanged(Source, "bitwise-chain-column-limit = 30")
}

// Bitwise chains honor single line conditions.
#test
{
    const Source = """func f()
                      {
                          let value = condition and (firstLongOperand | secondLongOperand | thirdLongOperand)
                      }
                      """

    const Style = """bitwise-chain-column-limit = 50
                     force-single-line-logical-expressions = true
                     """
    requireUnchanged(Source, Style)
}

// Bitwise chains leave short masks and tables.
#test
{
    const Source = """func f()
                      {
                          let short = 1 | 2 | 4
                          let mask = veryLongOperand & anotherLongOperand
                          let table = [11111111, 22222222, 33333333, 44444444]
                      }
                      """

    requireUnchanged(Source, "bitwise-chain-column-limit = 30")
}

// Bitwise chains can be disabled.
#test
{
    const Source = """func f()->u32
                      {
                          return firstLongOperand | secondLongOperand | thirdLongOperand
                      }
                      """

    const Style = """style = swag
                     bitwise-chain-column-limit = 0
                     """
    requireUnchanged(Source, Style)
}

// Bitwise chains ignore trailing comment width.
#test
{
    const Source = """func f()
                      {
                          let mask = a | b | c // A long explanation should not split a short expression.
                      }
                      """

    requireUnchanged(Source, "bitwise-chain-column-limit = 30")
}

// Bitwise chains in enum values.
#test
{
    const Source = """enum Flags
                      {
                          Combined = FirstLongOperand | SecondLongOperand | ThirdLongOperand
                      }
                      """

    const Expected = """enum Flags
                        {
                            Combined = FirstLongOperand |
                                       SecondLongOperand |
                                       ThirdLongOperand
                        }
                        """

    const Style = """style = swag
                     bitwise-chain-column-limit = 50
                     """
    requireFormat(Source, Expected, Style)
}

// Bitwise chains keep compact flags in long calls.
#test
{
    const Source = """func f()
                      {
                          consumeAnUnusuallyLongFunctionName(firstArgument, .Border | .CloseButton | .Resizable)
                      }
                      """

    const Style = """style = swag
                     bitwise-chain-column-limit = 50
                     """
    requireUnchanged(Source, Style)
}

// Bitwise chains in expression bodies.
#test
{
    const Source = "func f(value = 0)->u32 => firstLongOperand | secondLongOperand | thirdLongOperand\n"

    const Expected = """func f(value = 0)->u32 => firstLongOperand |
                                                  secondLongOperand |
                                                  thirdLongOperand
                        """

    const Style = """style = swag
                     bitwise-chain-column-limit = 50
                     """
    requireFormat(Source, Expected, Style)
}

// Swag style uses default logical width.
#test
{
    const Source = """func probe()->bool
                      {
                          return firstConditionWithAnExtremelyLongDescriptiveName and secondConditionWithAnExtremelyLongDescriptiveName and thirdConditionWithAnExtremelyLongDescriptiveName
                      }
                      """

    const Expected = """func probe()->bool
                        {
                            return firstConditionWithAnExtremelyLongDescriptiveName and
                                   secondConditionWithAnExtremelyLongDescriptiveName and
                                   thirdConditionWithAnExtremelyLongDescriptiveName
                        }
                        """

    requireFormat(Source, Expected, "style = swag")
}

// Logical chains honor operator position.
#test
{
    const Source = """func f()->bool
                      {
                          return firstLongCondition and secondLongCondition and thirdLongCondition
                      }
                      """

    const Expected = """func f()->bool
                        {
                            return firstLongCondition
                                   and secondLongCondition
                                   and thirdLongCondition
                        }
                        """

    requireFormat(Source, Expected, "style = swag\nlogical-chain-column-limit = 50\nlogical-operator-break-position = before")
}

// Logical chains honor explicit single line.
#test
{
    const Source = """func f()
                      {
                          consume(firstLongCondition and secondLongCondition and thirdLongCondition)
                      }
                      """

    requireUnchanged(Source, "style = swag\nlogical-chain-column-limit = 50\nforce-single-line-argument-lists = true")
    requireUnchanged(Source, "style = swag\nlogical-chain-column-limit = 50\nforce-single-line-argument-lists = false\nforce-single-line-logical-expressions = true")
    requireUnchanged(Source, "style = swag\nforce-single-line-argument-lists = false\nforce-single-line-logical-expressions = false\nlogical-chain-column-limit = 0")
}

// Logical chains leave short and mixed expressions.
#test
{
    const Source = """func f()
                      {
                          let short = a and b and c // A long explanation does not lengthen the chain.
                          let pair = firstLongCondition and secondLongCondition
                          let mixed = firstLongCondition or secondLongCondition and thirdLongCondition or fourthLongCondition
                          consumeAnUnusuallyLongFunctionName(firstArgument, a and b and c)
                      }
                      """

    requireUnchanged(Source, "logical-chain-column-limit = 30")
}

// Logical chains keep authored grouping.
#test
{
    const Source = """func f()->bool
                      {
                          return firstLongCondition and secondLongCondition and
                                 thirdLongCondition
                      }
                      """

    const Style = """style = swag
                     logical-operand-packing = preserve
                     logical-chain-column-limit = 30
                     """
    requireUnchanged(Source, Style)
}

// Logical chains inside call.
#test
{
    const Source = """func f()
                      {
                          consume(firstLongCondition and secondLongCondition and thirdLongCondition)
                      }
                      """

    const Expected = """func f()
                        {
                            consume(firstLongCondition and
                                    secondLongCondition and
                                    thirdLongCondition)
                        }
                        """

    const Style = """style = swag
                     logical-chain-column-limit = 50
                     """
    requireFormat(Source, Expected, Style)
}

// Logical chains keep parenthesized operands.
#test
{
    const Source = """func f()->bool
                      {
                          return firstLongCondition or (secondCondition and thirdCondition) or fourthLongCondition
                      }
                      """

    const Expected = """func f()->bool
                        {
                            return firstLongCondition or
                                   (secondCondition and thirdCondition) or
                                   fourthLongCondition
                        }
                        """

    const Style = """style = swag
                     logical-chain-column-limit = 50
                     """
    requireFormat(Source, Expected, Style)
}

// Multiline nested logical chain stays multiline.
#test
{
    const Source = """func f()->bool
                      {
                          return ready or (firstLongConditionInTheNestedBranch and secondLongConditionInTheNestedBranch and
                                           thirdLongConditionInTheNestedBranch)
                      }
                      """

    const Expected = """func f()->bool
                        {
                            return ready or
                                   (firstLongConditionInTheNestedBranch and
                                    secondLongConditionInTheNestedBranch and
                                    thirdLongConditionInTheNestedBranch)
                        }
                        """

    requireFormat(Source, Expected, "style = swag")
}

// Logical chains respect frozen source and comments.
#test
{
    const Source = """// swc-format off
                      func f()->bool { return firstLongCondition and secondLongCondition and thirdLongCondition }
                      // swc-format on
                      func g()->bool
                      {
                          return firstLongCondition and /* keep this reason here */ secondLongCondition and thirdLongCondition
                      }
                      """

    requireUnchanged(Source, "logical-chain-column-limit = 30")
}

// Breaks after comma.
#test
{
    const Source = """func foo(a: s32, b: s32, c: s32) {}
                      func bar()
                      {
                          foo(11111111, 22222222, 33333333)
                      }
                      """

    const Expected = """func foo(a: s32, b: s32, c: s32) {}
                        func bar()
                        {
                            foo(11111111, 22222222,
                                33333333)
                        }
                        """

    const Style = """column-limit = 36
                     continuation-indent-width = 4
                     """
    requireFormat(Source, Expected, Style)
}

// Force single line lists.
#test
{
    const Source = """func target(first: s32,
                                  second: s32,
                                  third: s32) {}
                      func run()
                      {
                          target(11111111,
                                 22222222,
                                 33333333)
                      }
                      """

    const Expected = """func target(first: s32, second: s32, third: s32) {}
                        func run()
                        {
                            target(11111111, 22222222, 33333333)
                        }
                        """

    const Style = """column-limit = 20
                     force-single-line-argument-lists = true
                     force-single-line-parameter-lists = true
                     source-selects-argument-layout = true
                     source-selects-parameter-layout = true
                     argument-list-layout = block
                     parameter-list-layout = block
                     bin-pack-arguments = one-per-line
                     bin-pack-parameters = one-per-line
                     """
    requireFormat(Source, Expected, Style)
}

// Formatter selects list line mode.
#test
{
    const Source = """func short(a: s32,
                                 b: s32) {}
                      func longTarget(firstValue: s32,
                                      secondValue: s32, thirdValue: s32) {}
                      func run()
                      {
                          short(1,
                                2)
                          longTarget(11111111,
                                     22222222, 33333333)
                      }
                      """

    const Expected = """func short(a: s32, b: s32) {}
                        func longTarget(
                            firstValue: s32,
                            secondValue: s32,
                            thirdValue: s32
                        ) {}
                        func run()
                        {
                            short(1, 2)
                            longTarget(
                                11111111,
                                22222222,
                                33333333
                            )
                        }
                        """

    const Style = """column-limit = 36
                     continuation-indent-width = 4
                     source-selects-argument-layout = false
                     source-selects-parameter-layout = false
                     argument-list-layout = block
                     parameter-list-layout = block
                     bin-pack-arguments = one-per-line
                     bin-pack-parameters = one-per-line
                     """
    requireFormat(Source, Expected, Style)
}

// Source selects single line lists.
#test
{
    const Source = """func target(first: s32, second: s32,
                                  third: s32) {}
                      func run()
                      {
                          target(11111111, 22222222,
                                 33333333)
                      }
                      """

    const Expected = """func target(first: s32, second: s32, third: s32) {}
                        func run()
                        {
                            target(11111111, 22222222, 33333333)
                        }
                        """

    const Style = """column-limit = 20
                     source-selects-argument-layout = true
                     source-selects-parameter-layout = true
                     argument-list-layout = block
                     parameter-list-layout = block
                     bin-pack-arguments = one-per-line
                     bin-pack-parameters = one-per-line
                     """
    requireFormat(Source, Expected, Style)
}

// Break long authored call and keep short or multiline calls.
#test
{
    const Source = """func target(first: s32, second: s32, third: s32) {}
                      func run()
                      {
                          target(1, 2, 3)
                          target(11111111, 22222222, 33333333)
                          let value = target(11111111, 22222222, 33333333)
                          target(11111111,
                                 22222222,
                                 33333333)
                      }
                      """

    const Expected = """func target(first: s32, second: s32, third: s32) {}
                        func run()
                        {
                            target(1, 2, 3)
                            target(
                                11111111,
                                22222222,
                                33333333
                            )
                            let value = target(
                                11111111,
                                22222222,
                                33333333
                            )
                            target(
                                11111111,
                                22222222,
                                33333333
                            )
                        }
                        """

    const Style = """source-selects-argument-layout = true
                     single-line-argument-column-limit = 30
                     argument-list-layout = block
                     bin-pack-arguments = one-per-line
                     """
    requireFormat(Source, Expected, Style)
}

// Source selects nested single line lists.
#test
{
    const Source = """func inner(a, b, c: s32) {}
                      func outer(a, b, c: s32) {}
                      func run()
                      {
                          outer(1, inner(2, 3,
                                         4), 5)
                      }
                      """

    const Expected = """func inner(a, b, c: s32) {}
                        func outer(a, b, c: s32) {}
                        func run()
                        {
                            outer(1, inner(2, 3, 4), 5)
                        }
                        """

    const Style = """column-limit = 20
                     force-single-line-parameter-lists = true
                     source-selects-argument-layout = true
                     argument-list-layout = block
                     bin-pack-arguments = one-per-line
                     """
    requireFormat(Source, Expected, Style)
}

// Hanging indent lists.
#test
{
    const Source = """func target(first: s32,
                                  second: s32, third: s32) {}
                      func run()
                      {
                          target(1,
                                 2, 3)
                      }
                      """

    const Expected = """func target(first: s32,
                            second: s32,
                            third: s32) {}
                        func run()
                        {
                            target(1,
                                2,
                                3)
                        }
                        """

    const Style = """continuation-indent-width = 4
                     source-selects-argument-layout = true
                     source-selects-parameter-layout = true
                     argument-list-layout = hanging-indent
                     parameter-list-layout = hanging-indent
                     bin-pack-arguments = one-per-line
                     bin-pack-parameters = one-per-line
                     """
    requireFormat(Source, Expected, Style)
}

// Hanging align lists.
#test
{
    const Source = """func target(first: s32,
                                  second: s32, third: s32) {}
                      func run()
                      {
                          target(1,
                                 2, 3)
                      }
                      """

    const Expected = """func target(first: s32,
                                    second: s32,
                                    third: s32) {}
                        func run()
                        {
                            target(1,
                                   2,
                                   3)
                        }
                        """

    const Style = """source-selects-argument-layout = true
                     source-selects-parameter-layout = true
                     argument-list-layout = hanging-align
                     parameter-list-layout = hanging-align
                     bin-pack-arguments = one-per-line
                     bin-pack-parameters = one-per-line
                     """
    requireFormat(Source, Expected, Style)
}

// Vertical lists.
#test
{
    const Source = """func target(first: s32,
                                  second: s32, third: s32) {}
                      func run()
                      {
                          target(1,
                                 2, 3)
                      }
                      """

    const Expected = """func target(
                            first: s32,
                            second: s32,
                            third: s32) {}
                        func run()
                        {
                            target(
                                1,
                                2,
                                3)
                        }
                        """

    const Style = """continuation-indent-width = 4
                     source-selects-argument-layout = true
                     source-selects-parameter-layout = true
                     argument-list-layout = vertical
                     parameter-list-layout = vertical
                     bin-pack-arguments = one-per-line
                     bin-pack-parameters = one-per-line
                     """
    requireFormat(Source, Expected, Style)
}

// Block lists.
#test
{
    const Source = """func target(first: s32,
                                  second: s32, third: s32) {}
                      func run()
                      {
                          target(1,
                                 2, 3)
                      }
                      """

    const Expected = """func target(
                            first: s32,
                            second: s32,
                            third: s32
                        ) {}
                        func run()
                        {
                            target(
                                1,
                                2,
                                3
                            )
                        }
                        """

    const Style = """continuation-indent-width = 4
                     source-selects-argument-layout = true
                     source-selects-parameter-layout = true
                     argument-list-layout = block
                     parameter-list-layout = block
                     bin-pack-arguments = one-per-line
                     bin-pack-parameters = one-per-line
                     """
    requireFormat(Source, Expected, Style)
}

// Force single line logical expressions.
#test
{
    const Source = """func test(a, b, c, d: bool)
                      {
                          if a and
                             b or
                             c and
                             d {
                              return
                          }
                      }
                      """

    const Expected = """func test(a, b, c, d: bool)
                        {
                            if a and b or c and d {
                                return
                            }
                        }
                        """

    const Style = """column-limit = 18
                     force-single-line-parameter-lists = true
                     force-single-line-logical-expressions = true
                     source-selects-logical-expression-layout = true
                     logical-expression-layout = hanging-align
                     logical-operator-break-position = before
                     logical-operand-packing = one-per-line
                     """
    requireFormat(Source, Expected, Style)
}

// Source selects single line logical expressions.
#test
{
    const Source = """func test(a, b, c, d: bool)
                      {
                          if a and b or
                             c and d {
                              return
                          }
                      }
                      """

    const Expected = """func test(a, b, c, d: bool)
                        {
                            if a and b or c and d {
                                return
                            }
                        }
                        """

    const Style = """column-limit = 18
                     force-single-line-parameter-lists = true
                     source-selects-logical-expression-layout = true
                     logical-expression-layout = hanging-align
                     logical-operator-break-position = before
                     logical-operand-packing = one-per-line
                     """
    requireFormat(Source, Expected, Style)
}

// Logical operators after.
#test
{
    const Source = """func test(a, b, c, d: bool)
                      {
                          if a and
                             b or c and d {
                              return
                             }
                      }
                      """

    const Expected = """func test(a, b, c, d: bool)
                        {
                            if a and
                               b or
                               c and d {
                                return
                               }
                        }
                        """

    const Style = """break-before-binary-operators = before
                     source-selects-logical-expression-layout = true
                     logical-expression-layout = hanging-align
                     logical-operator-break-position = after
                     logical-operand-packing = by-precedence
                     """
    requireFormat(Source, Expected, Style)
}

// Logical operators before.
#test
{
    const Source = """func test(a, b, c, d: bool)
                      {
                          if a and
                             b or c and d {
                              return
                             }
                      }
                      """

    const Expected = """func test(a, b, c, d: bool)
                        {
                            if a
                               and b
                               or c and d {
                                return
                               }
                        }
                        """

    const Style = """break-before-binary-operators = after
                     source-selects-logical-expression-layout = true
                     logical-expression-layout = hanging-align
                     logical-operator-break-position = before
                     logical-operand-packing = by-precedence
                     """
    requireFormat(Source, Expected, Style)
}

// Logical operands one per line.
#test
{
    const Source = """func test(a, b, c, d: bool)
                      {
                          if a and
                             b or c and d {
                              return
                             }
                      }
                      """

    const Expected = """func test(a, b, c, d: bool)
                        {
                            if a and
                               b or
                               c and
                               d {
                                return
                               }
                        }
                        """

    const Style = """source-selects-logical-expression-layout = true
                     logical-expression-layout = hanging-align
                     logical-operator-break-position = after
                     logical-operand-packing = one-per-line
                     """
    requireFormat(Source, Expected, Style)
}

// Logical hanging indent.
#test
{
    const Source = """func test(a, b, c, d: bool)
                      {
                          if a and
                             b or c and d {
                              return
                             }
                      }
                      """

    const Expected = """func test(a, b, c, d: bool)
                        {
                            if a and
                                b or
                                c and d {
                                return
                               }
                        }
                        """

    const Style = """continuation-indent-width = 4
                     source-selects-logical-expression-layout = true
                     logical-expression-layout = hanging-indent
                     logical-operator-break-position = after
                     logical-operand-packing = by-precedence
                     """
    requireFormat(Source, Expected, Style)
}

// Logical operands pack.
#test
{
    const Source = """func test(a, b, c, d: bool)
                      {
                          if a and
                             b or
                             c and
                             d {
                              return
                             }
                      }
                      """

    const Expected = """func test(a, b, c, d: bool)
                        {
                            if a and
                               b or c and d {
                                return
                               }
                        }
                        """

    const Style = """source-selects-logical-expression-layout = true
                     logical-expression-layout = hanging-align
                     logical-operator-break-position = after
                     logical-operand-packing = pack
                     """
    requireFormat(Source, Expected, Style)
}

// Formatter selects logical expression line mode.
#test
{
    const Source = """func test()
                      {
                          if true and
                             false {
                              return
                          }
                          if someVeryLongCondition() and
                             anotherVeryLongCondition() {
                              return
                          }
                      }
                      """

    const Expected = """func test()
                        {
                            if true and false {
                                return
                            }
                            if someVeryLongCondition() and
                               anotherVeryLongCondition() {
                                return
                            }
                        }
                        """

    const Style = """column-limit = 36
                     source-selects-logical-expression-layout = false
                     logical-expression-layout = hanging-align
                     logical-operator-break-position = after
                     logical-operand-packing = by-precedence
                     """
    requireFormat(Source, Expected, Style)
}

// Nested logical expressions.
#test
{
    const Source = """func test(a, b, c, d: bool)
                      {
                          if a and (b or c or
                                    d) or e {
                              return
                          }
                      }
                      """

    const Expected = """func test(a, b, c, d: bool)
                        {
                            if a and (b or c or d) or e {
                                return
                            }
                        }
                        """

    const Style = """column-limit = 18
                     force-single-line-parameter-lists = true
                     source-selects-logical-expression-layout = true
                     logical-expression-layout = hanging-align
                     logical-operator-break-position = after
                     logical-operand-packing = one-per-line
                     """
    requireFormat(Source, Expected, Style)
}

// Normalizes adversarial lists.
#test
{
    const Source = """func target(first:s32,

                       second :s32,third:s32)->s32
                      {
                       return first+second+third
                      }
                      func run()
                      {
                       let value=target(1,

                        2,3)
                       value=target(value,
                                   2,3)
                      }
                      """

    const Expected = """func target(first: s32,
                                    second: s32,
                                    third: s32)->s32
                        {
                            return first + second + third
                        }
                        func run()
                        {
                            let value = target(1,
                                               2,
                                               3)
                            value = target(value,
                                           2,
                                           3)
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     space-before-colon-in-declarations = false
                     space-after-colon-in-declarations = true
                     space-around-assignment-operator = true
                     space-around-binary-operators = true
                     space-before-comma = false
                     space-after-comma = true
                     source-selects-argument-layout = true
                     source-selects-parameter-layout = true
                     argument-list-layout = hanging-align
                     parameter-list-layout = hanging-align
                     bin-pack-arguments = one-per-line
                     bin-pack-parameters = one-per-line
                     """
    requireFormat(Source, Expected, Style)
}

// Normalizes adversarial logical expression.
#test
{
    const Source = """func test(a,b,c:bool)
                      {
                       if a
                                   and b or
                       c {
                        return
                          }
                      }
                      """

    const Expected = """func test(a, b, c: bool)
                        {
                            if a and
                               b or
                               c {
                                return
                            }
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     space-before-colon-in-declarations = false
                     space-after-colon-in-declarations = true
                     space-before-comma = false
                     space-after-comma = true
                     source-selects-logical-expression-layout = true
                     logical-expression-layout = hanging-align
                     logical-operator-break-position = after
                     logical-operand-packing = one-per-line
                     """
    requireFormat(Source, Expected, Style)
}

// Aligns multiline argument contents.
#test
{
    const Source = """func run()
                      {
                       call(1,
                       [
                         2,
                         3
                       ],
                       func()
                       {
                        work()
                        work()
                       })
                      }
                      """

    const Expected = """func run()
                        {
                            call(1,
                                 [
                                     2,
                                     3
                                 ],
                                 func()
                                 {
                                     work()
                                     work()
                                 })
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     source-selects-argument-layout = true
                     argument-list-layout = hanging-align
                     bin-pack-arguments = one-per-line
                     """
    requireFormat(Source, Expected, Style)
}

// Closure captures stay inside argument.
#test
{
    const Source = """func run()
                      {
                       call(surface, func|host = ref host, frames = select(ref count, 1)|(app)
                       {
                        use(host, frames)
                        if ready {
                         use(frames, app)
                        }
                       })
                      }
                      """

    const Expected = """func run()
                        {
                            call(surface,
                                 func|host = ref host, frames = select(ref count, 1)|(app)
                                 {
                                     use(host, frames)
                                     if ready {
                                         use(frames, app)
                                     }
                                 })
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     column-limit = 40
                     source-selects-argument-layout = true
                     argument-list-layout = hanging-align
                     bin-pack-arguments = one-per-line
                     """
    requireFormat(Source, Expected, Style)
}

// No wrap when disabled.
#test
{
    const Source = """func foo(a: s32, b: s32, c: s32) {}
                      func bar()
                      {
                          foo(11111111, 22222222, 33333333)
                      }
                      """

    requireUnchanged(Source, "column-limit = 0")
}

// Break before binary operators.
#test
{
    const Source = "const X = 1111 + 2222 + 3333 + 4444\n"

    const Expected = """const X = 1111 + 2222
                            + 3333 + 4444
                        """

    const Style = """column-limit = 24
                     continuation-indent-width = 4
                     break-before-binary-operators = before
                     """
    requireFormat(Source, Expected, Style)
}

// Bin pack lists.
#test
{
    const Source = """func target(first: s32,
                                  second: s32,
                                  third: s32) {}
                      func run()
                      {
                          target(1,
                                 2,
                                 3)
                      }
                      """

    const Expected = """func target(first: s32,
                            second: s32, third: s32) {}
                        func run()
                        {
                            target(1,
                                2, 3)
                        }
                        """

    const Style = """continuation-indent-width = 4
                     source-selects-argument-layout = true
                     source-selects-parameter-layout = true
                     argument-list-layout = hanging-indent
                     parameter-list-layout = hanging-indent
                     bin-pack-arguments = pack
                     bin-pack-parameters = pack
                     """
    requireFormat(Source, Expected, Style)
}

// Bin pack parameters one per line.
#test
{
    const Source = """func foo(aaaa: s32,
                               bbbb: s32, cccc: s32) {}
                      """

    const Expected = """func foo(aaaa: s32,
                                 bbbb: s32,
                                 cccc: s32) {}
                        """

    requireFormat(Source, Expected, "bin-pack-parameters = one-per-line")
}

// Bin pack arguments one per line.
#test
{
    const Source = """func foo(a: s32, b: s32, c: s32) {}
                      func bar()
                      {
                          foo(1,
                              2, 3)
                      }
                      """

    const Expected = """func foo(a: s32, b: s32, c: s32) {}
                        func bar()
                        {
                            foo(1,
                                2,
                                3)
                        }
                        """

    requireFormat(Source, Expected, "bin-pack-arguments = one-per-line")
}

// Greedy, and greedy on the right axis: the break that keeps the most
// structure is the shallowest and loosest-binding one that still fits, so
// the top-level `+` wins over the commas nested in its operands.
#test
{
    const Source = """func foo()
                      {
                          result = compute(alpha, beta) + compute(gamma, delta) + compute(epsilon, zeta)
                      }
                      """

    const Expected = """func foo()
                        {
                            result = compute(alpha, beta) +
                                compute(gamma, delta) +
                                compute(epsilon, zeta)
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     column-limit = 40
                     break-before-binary-operators = after
                     """
    requireFormat(Source, Expected, Style)
}

// Column limit aligns new operand lines in one pass.
#test
{
    const Source = """func foo()
                      {
                          result = compute(alpha, beta) + compute(gamma, delta) + compute(epsilon, zeta)
                      }
                      """

    const Expected = """func foo()
                        {
                            result = compute(alpha, beta) +
                                     compute(gamma, delta) +
                                     compute(epsilon, zeta)
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     column-limit = 40
                     align-operands = true
                     break-before-binary-operators = after
                     """
    requireFormat(Source, Expected, Style)
}

// Column limit breaks at the loosest operator.
#test
{
    const Source = """func foo()
                      {
                          if alpha > beta and gamma < delta and epsilon != zeta and eta == theta
                          {
                              run()
                          }
                      }
                      """

    const Expected = """func foo()
                        {
                            if alpha > beta and
                                gamma < delta and
                                epsilon != zeta and eta == theta
                            {
                                run()
                            }
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     column-limit = 40
                     break-before-binary-operators = after
                     """
    requireFormat(Source, Expected, Style)
}

// Every continuation of one statement sits at the same column: measuring
// from the line being broken would step one level right at every break.
#test
{
    const Source = """func foo()
                      {
                          render(surface, viewport, camera, lights, materials, options, timing)
                      }
                      """

    const Expected = """func foo()
                        {
                            render(surface, viewport, camera,
                                lights, materials, options,
                                timing)
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     column-limit = 40
                     """
    requireFormat(Source, Expected, Style)
}

// No bracket, so no hand-packed table to protect: the continuation lands at
// the canonical continuation indent whatever column the source put it at.
#test
{
    const Source = """func foo()
                      {
                         var x = 1 +
                                 2
                      }
                      """

    const Expected = """func foo()
                        {
                            var x = 1 +
                                2
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     """
    requireFormat(Source, Expected, Style)
}

// Inside a bracket the distance to the statement is the author's column
// layout: a hand-packed data table survives only because it is kept.
#test
{
    const Source = """func foo()
                      {
                         let table = [1, 2,
                                        3, 4]
                      }
                      """

    const Expected = """func foo()
                        {
                            let table = [1, 2,
                                           3, 4]
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     """
    requireFormat(Source, Expected, Style)
}

// Wrapped case values align under the first value.
#test
{
    const Source = """func foo(v: s32)
                      {
                          switch v
                          {
                          case 2,
                            4,
                                  6: Swag.assert(true)
                          }
                      }
                      """

    const Expected = """func foo(v: s32)
                        {
                            switch v
                            {
                            case 2,
                                 4,
                                 6: Swag.assert(true)
                            }
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     indent-case-labels = false
                     """
    requireFormat(Source, Expected, Style)
}

// Source selects literal layout.
#test
{
    const Source = """struct Point { x: s32, y: s32 }
                      func foo()
                      {
                          let values = [1, 2,
                                           3, 4]
                          let point = Point{x: 1,
                                                  y: 2}
                      }
                      """

    const Expected = """struct Point { x: s32, y: s32 }
                        func foo()
                        {
                            let values = [1,
                                          2,
                                          3,
                                          4]
                            let point = Point{x: 1,
                                              y: 2}
                        }
                        """

    const Style = """source-selects-literal-layout = true
                     literal-list-layout = hanging-align
                     bin-pack-literal-items = one-per-line
                     """
    requireFormat(Source, Expected, Style)
}

// Hug trailing table argument.
#test
{
    const Source = """func foo()
                      {
                          target(cxt,
                                 evt,
                                 [
                                     {1, 2},
                                     {3, 4}])
                      }
                      """

    const Expected = """func foo()
                        {
                            target(cxt, evt, [
                                {1, 2},
                                {3, 4}])
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     continuation-indent-width = 4
                     source-selects-argument-layout = true
                     argument-list-layout = hanging-align
                     bin-pack-arguments = one-per-line
                     hug-trailing-block-argument = true
                     """
    requireFormat(Source, Expected, Style)
}

// Hug trailing closure argument.
#test
{
    const Source = """func foo()
                      {
                          target(null,
                                 func(app)
                                 {
                                     app.step()
                                 })
                      }
                      """

    const Expected = """func foo()
                        {
                            target(null, func(app)
                            {
                                app.step()
                            })
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     continuation-indent-width = 4
                     source-selects-argument-layout = true
                     argument-list-layout = hanging-align
                     bin-pack-arguments = one-per-line
                     hug-trailing-block-argument = true
                     """
    requireFormat(Source, Expected, Style)
}

// Hug trailing block literal item.
#test
{
    const Source = """func foo()
                      {
                          let rules = [
                              first,
                              second,
                              [
                                  {1, 2},
                                  {3, 4}]]
                      }
                      """

    const Expected = """func foo()
                        {
                            let rules = [first, second, [
                                {1, 2},
                                {3, 4}]]
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     continuation-indent-width = 4
                     source-selects-literal-layout = true
                     literal-list-layout = hanging-align
                     hug-trailing-block-item = true
                     """
    requireFormat(Source, Expected, Style)
}

// Hug ignores enclosing call newline.
#test
{
    const Source = """func foo()
                      {
                          target({1, 2},
                                 {3, 4}
                          )
                          let compact = [{1, 2}, {3, 4}]
                      }
                      """

    const Expected = """func foo()
                        {
                            target({1, 2},
                                   {3, 4})
                            let compact = [{1, 2}, {3, 4}]
                        }
                        """

    requireFormat(Source, Expected, "style = swag")
}

// The first argument already owns a block, so the call has no single
// trailing block to hug and keeps the one-argument-per-line layout.
#test
{
    const Source = """func foo()
                      {
                          target([
                                     {1, 2},
                                     {3, 4}],
                                 [
                                     {5, 6}])
                      }
                      """

    const Expected = """func foo()
                        {
                            target([
                                       {1, 2},
                                       {3, 4}],
                                   [
                                       {5, 6}])
                        }
                        """

    const Style = """indent-style = spaces
                     indent-width = 4
                     continuation-indent-width = 4
                     source-selects-argument-layout = true
                     argument-list-layout = hanging-align
                     bin-pack-arguments = one-per-line
                     hug-trailing-block-argument = true
                     """
    requireFormat(Source, Expected, Style)
}

// Case values always and packing are independent.
#test
{
    const Source = """func f(v: s32)
                      {
                          switch v
                          {
                          case 1, 2, 3: consume(v)
                          }
                      }
                      """

    const Vertical = """func f(v: s32)
                        {
                            switch v
                            {
                            case 1,
                                 2,
                                 3:
                                consume(v)
                            }
                        }
                        """

    const Packed = """func f(v: s32)
                      {
                          switch v
                          {
                          case 1,
                               2, 3:
                              consume(v)
                          }
                      }
                      """

    requireFormat(Source, Vertical, "indent-style = spaces\nindent-case-labels = false\ncase-values-wrap = always\ncase-body-style = next-line\nbin-pack-case-values = one-per-line")
    requireFormat(Source, Packed, "indent-style = spaces\nindent-case-labels = false\ncase-values-wrap = always\ncase-body-style = next-line\nbin-pack-case-values = pack")
    requireFormat(Source, Packed, "indent-style = spaces\nindent-case-labels = false\ncase-values-wrap = always\ncase-body-style = next-line\nbin-pack-case-values = pack\ncase-values-column-limit = 100")
}

// Case values count indentation and colon.
#test
{
    const Source = """func f(v: s32)
                      {
                          switch v
                          {
                          case 1, 2, 3: aVeryLongBodyNameThatDoesNotTriggerValueWrapping(v)
                          }
                      }
                      """

    const Expected = """func f(v: s32)
                        {
                            switch v
                            {
                            case 1, 2,
                                 3: aVeryLongBodyNameThatDoesNotTriggerValueWrapping(v)
                            }
                        }
                        """

    requireUnchanged(Source, "indent-style = spaces\nindent-case-labels = false\ncase-values-wrap = column-limit\ncase-values-column-limit = 17\nbin-pack-case-values = pack")
    requireFormat(Source, Expected, "indent-style = spaces\nindent-case-labels = false\ncase-values-wrap = column-limit\nbin-pack-case-values = pack\ncase-values-column-limit = 16")
}

// Case values use expression boundaries.
#test
{
    const Source = """func f(v: s32)
                      {
                          switch v
                          {
                          case choose(1, 2), flag ? 3 : 4, 5 to 8 where enabled or ready:
                              consume(v)
                          }
                      }
                      """

    const Expected = """func f(v: s32)
                        {
                            switch v
                            {
                            case choose(1, 2),
                                 flag ? 3 : 4,
                                 5 to 8 where enabled or ready:
                                consume(v)
                            }
                        }
                        """

    const Style = """indent-style = spaces
                     indent-case-labels = false
                     case-values-wrap = always
                     bin-pack-case-values = one-per-line
                     """
    requireFormat(Source, Expected, Style)
}

// Case values include grouping and final call brackets.
#test
{
    const Source = """func f(v: s32)
                      {
                          switch v
                          {
                          case (flag ? 1 : 2), choose(3, 4):
                              consume(v)
                          }
                      }
                      """

    const Expected = """func f(v: s32)
                        {
                            switch v
                            {
                            case (flag ? 1 : 2),
                                 choose(3, 4):
                                consume(v)
                            }
                        }
                        """

    const Style = """indent-style = spaces
                     indent-case-labels = false
                     case-values-wrap = always
                     bin-pack-case-values = one-per-line
                     """
    requireFormat(Source, Expected, Style)
}

// Swag case values pack and keep short sibling bodies.
#test
{
    const Source = """func f(v: s32)
                      {
                          switch v
                          {
                          case firstDescriptiveName, secondDescriptiveName, thirdDescriptiveName, fourthDescriptiveName, fifthDescriptiveName, sixthDescriptiveName: consume(v)
                          case 0: consume(v)
                          }
                      }
                      """

    const Expected = """func f(v: s32)
                        {
                            switch v
                            {
                            case firstDescriptiveName, secondDescriptiveName, thirdDescriptiveName,
                                 fourthDescriptiveName, fifthDescriptiveName, sixthDescriptiveName:
                                consume(v)

                            case 0: consume(v)
                            }
                        }
                        """

    requireFormat(Source, Expected, "style = swag")
}

// Case values balance without adding lines.
#test
{
    const Source = """func f(v: s32)
                      {
                          switch v
                          {
                          case 1, 2, 3, 4:
                              consume(v)
                          }
                      }
                      """

    const Expected = """func f(v: s32)
                        {
                            switch v
                            {
                            case 1, 2,
                                 3, 4:
                                consume(v)
                            }
                        }
                        """

    requireFormat(Source, Expected, "indent-style = spaces\nindent-case-labels = false\ncase-values-wrap = column-limit\ncase-values-column-limit = 17\nbin-pack-case-values = balanced")
    requireFormat(Source, Expected, "indent-style = spaces\nindent-case-labels = false\nbin-pack-case-values = balanced\ncase-values-wrap = always\ncase-values-column-limit = 0")
}

// Case values balance counts width rather than values.
#test
{
    const Source = """func f(v: s32)
                      {
                          switch v
                          {
                          case 1, 2, 3, 4, 5, aVeryLongValueName:
                              consume(v)
                          }
                      }
                      """

    const Expected = """func f(v: s32)
                        {
                            switch v
                            {
                            case 1, 2, 3, 4, 5,
                                 aVeryLongValueName:
                                consume(v)
                            }
                        }
                        """

    const Style = """indent-style = spaces
                     indent-case-labels = false
                     case-values-wrap = always
                     case-values-column-limit = 40
                     bin-pack-case-values = balanced
                     """
    requireFormat(Source, Expected, Style)
}

// Long bitwise chains have one operand on each line.
#test
{
    for op in ["|", "&", "^"]
    {
        let source   = Format.toString("func f()->u32\n{\n    return firstLongOperand % secondLongOperand % thirdLongOperand\n}\n", op, op)
        let expected = Format.toString("func f()->u32\n{\n    return firstLongOperand %\n           secondLongOperand %\n           thirdLongOperand\n}\n", op, op)
        requireFormat(source, expected, "bitwise-chain-column-limit = 50")
    }
}

// Long logical chains have one operand on each line.
#test
{
    for op in ["and", "or"]
    {
        let source   = Format.toString("func f()->bool\n{\n    return firstLongCondition % secondLongCondition % thirdLongCondition\n}\n", op, op)
        let expected = Format.toString("func f()->bool\n{\n    return firstLongCondition %\n           secondLongCondition %\n           thirdLongCondition\n}\n", op, op)
        requireFormat(source, expected, "style = swag\nlogical-chain-column-limit = 50")
    }
}

// Without a column limit, a long line stays and a wrapped call moves with its bracket.
#test
{
    const Source = """func foo()
                      {
                          result = compute(alpha, beta) + compute(gamma, delta) + compute(epsilon, zeta)
                          other = compute(a,
                                          b)
                      }
                      """

    const Expected = """func foo()
                        {
                            result = compute(alpha, beta) + compute(gamma, delta) + compute(epsilon, zeta)
                            other  = compute(a,
                                             b)
                        }
                        """

    requireFormat(Source, Expected, "style = swag")
}

// The rows of a table are not a block to hug.
#test
{
    for declaration in ["let rows =", "let rows: [2] Point ="]
    {
        for comma in ["", ","]
        {
            let source   = Format.toString("func foo()\n{\n    % [\n        {1, 2},\n        {3, 4}%\n    ]\n}\n", declaration, comma)
            let expected = Format.toString("func foo()\n{\n    % [\n        {1, 2},\n        {3, 4}]\n}\n", declaration)
            requireFormat(source, expected, "style = swag")
        }
    }
}

// The values of a `case` have their own limit.
#test
{
    for kind in ["", "#static "]
    {
        let source   = Format.toString("func f(v: s32)\n{\n    %switch v\n    {\n    case firstLongName, secondLongName, thirdLongName, fourthLongName:\n        consume(v)\n    }\n}\n", kind)
        let expected = Format.toString("func f(v: s32)\n{\n    %switch v\n    {\n    case firstLongName, secondLongName,\n         thirdLongName, fourthLongName:\n        consume(v)\n    }\n}\n", kind)
        const Style = "indent-style = spaces\nindent-case-labels = false\nbin-pack-case-values = pack\n"
        for limit in [44, 0]
        {
            for wrap in ["column-limit", "preserve"]
            {
                let style = Format.toString("%case-values-wrap = %\ncase-values-column-limit = %", Style, wrap, limit)
                requireFormat(source, limit != 0 and wrap == "column-limit" ? expected : source, style)
            }
        }
    }
}

// Values with a comment or in a disabled region keep their lines.
#test
{
    const Style = "case-values-wrap = always\nbin-pack-case-values = one-per-line"
    requireUnchanged("func f(v: s32)\n{\n    switch v\n    {\n    case 1, /* Shared group. */ 2, 3: consume(v)\n    }\n}\n", Style)
    requireUnchanged("func f(v: s32)\n{\n    switch v\n    {\n    // swc-format off\n    case 1, 2, 3: consume(v)\n    // swc-format on\n    }\n}\n", Style)
}

// A table on one line wraps in a linear time, and its rows line up.
#test
{
    var source: String
    source += "const A = [0"
    for i in 1 until 50000
    {
        source += Format.toString(", %", i % 10)
    }

    source += "]\n"
    var options = Formatting.Options{}
    expect options.load("column-limit = 80\nsource-selects-literal-layout = preserve")
    let file = SourceFile.fromText("a.swg", source)
    var formatter: Formatting.Formatter
    let text = formatter.format(ref file, ref options) orelse ""
    Swag.require(Utf8.startsWith(text, "const A = [0, 1, 2"))
    for line in Tokenize.split(text, '\n'_u8)
    {
        Swag.require(line.count <= 80 and (line[0] == 'c' or Utf8.startsWith(line, "           ")))
    }
}
