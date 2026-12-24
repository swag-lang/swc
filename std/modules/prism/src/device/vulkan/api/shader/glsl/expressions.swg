#global internal
#global namespace Vulkan.Shader.Glsl

using Core

private const OperatorCount = cast(u32, TokenKind.OrOr) - cast(u32, TokenKind.Plus) + 1

// By operator from `Plus`, how tightly it binds.
private const Precedences: [OperatorCount] u8 = [
    10, 10, 11, 11, 11,     // + - * / %
    9, 9,                   // << >>
    8, 8, 8, 8,             // < > <= >=
    7, 7,                   // == !=
    6, 5, 4,                // & ^ |
    3, 2, 1                 // && ^^ ||
    ]

// By operator from `Plus`: the instructions for floats, signed integers, unsigned integers and
// bools. `Nop` marks an operator the type does not have.
private const BinaryOps: [OperatorCount][4] SpvOp = [
    [.FAdd, .IAdd, .IAdd, .Nop],
    [.FSub, .ISub, .ISub, .Nop],
    [.FMul, .IMul, .IMul, .Nop],
    [.FDiv, .SDiv, .UDiv, .Nop],
    [.Nop, .SMod, .UMod, .Nop],
    [.Nop, .ShiftLeftLogical, .ShiftLeftLogical, .Nop],
    [.Nop, .ShiftRightArithmetic, .ShiftRightLogical, .Nop],
    [.FOrdLessThan, .SLessThan, .ULessThan, .Nop],
    [.FOrdGreaterThan, .SGreaterThan, .UGreaterThan, .Nop],
    [.FOrdLessThanEqual, .SLessThanEqual, .ULessThanEqual, .Nop],
    [.FOrdGreaterThanEqual, .SGreaterThanEqual, .UGreaterThanEqual, .Nop],
    [.FOrdEqual, .IEqual, .IEqual, .LogicalEqual],
    [.FUnordNotEqual, .INotEqual, .INotEqual, .LogicalNotEqual],
    [.Nop, .BitwiseAnd, .BitwiseAnd, .Nop],
    [.Nop, .BitwiseXor, .BitwiseXor, .Nop],
    [.Nop, .BitwiseOr, .BitwiseOr, .Nop],
    [.Nop, .Nop, .Nop, .LogicalAnd],
    [.Nop, .Nop, .Nop, .LogicalNotEqual],
    [.Nop, .Nop, .Nop, .LogicalOr]]

// By compound assignment from `PlusEqual`, its operator.
private const AssignedOperators: [?] TokenKind = [
    TokenKind.Plus, .Minus, .Star, .Slash, .Percent, .LeftShift, .RightShift, .Ampersand, .Caret, .Pipe]

// Returns the place of a binary operator in the tables, and a large number for another token.
#[Swag.Inline]
private func operatorIndex(op: TokenKind)->u32
{
    return cast(u32, op) - #wrap cast(u32, TokenKind.Plus)
}

private func binaryOp(op: TokenKind, scalar: Scalar)->SpvOp
{
    let column = isFloating(scalar) ? 0_u32 : scalar == .Bool ? 3_u32 : isSigned(scalar) ? 1_u32 : 2_u32
    return BinaryOps[operatorIndex(op)][column]
}

// The value of a variable before and after `++` or `--`.
private struct Stepped
{
    original: Operand
    changed:  Operand
}

// The kinds of tokens that are an expression by themselves, and the ones that end an expression.
private const LeafTokens = #run tokenMask([.Identifier, .IntLiteral, .UIntLiteral, .FloatLiteral, .BoolLiteral])
private const EndTokens  = #run tokenMask([.Comma, .RightParen, .RightBracket, .Semicolon])

private func tokenMask(kinds: [..] const TokenKind)->u64
{
    var result = 0_u64
    for kind in kinds
    {
        result |= 1_u64 << cast(u32, kind)
    }

    return result
}

impl Body
{
    // Parses `a, b`: the value is that of the last expression.
    #[Swag.Propagate]
    mtd parseExpression()->Operand fail
    {
        var result = .parseAssignment()
        while .accept(.Comma)
        {
            result = .parseAssignment()
        }

        return result
    }

    // Parses an expression without a comma, assignments included.
    #[Swag.Propagate]
    mtd parseAssignment()->Operand fail
    {
        // A name or a literal alone, as most arguments and indices are, needs no operator.
        let kind   = cast(u32, .kind())
        let after  = cast(u32, .kindAt(1))
        let isLeaf = ((LeafTokens >> kind) & (EndTokens >> after) & 1) != 0
        if isLeaf
        {
            return .parsePrimary()
        }

        const Weight = 4_u32
        .enter(Weight)
        defer .depth -= Weight
        let left = .parseConditional()
        let op   = .kind()
        if op < .Equal or op > .OrEqual
        {
            return left
        }

        let line = .line()
        .advance()
        .checkWritable(left)

        if op == .Equal
        {
            let right = .loaded(.convert(.parseAssignment(), left.type))
            .checkAssignable(left)
            .store(left, right)
            return right
        }

        let right    = .loaded(.parseAssignment())
        let place    = .resolved(left)
        let assigned = AssignedOperators[cast(u32, op) - cast(u32, TokenKind.PlusEqual)]
        let result   = .assignedBinary(assigned, .loaded(place), right, line)
        .store(place, result)
        return result
    }

    // Applies the operator of a compound assignment: only the right side is converted.
    #[Swag.Propagate]
    private mtd assignedBinary(op: TokenKind, left, right: Operand, line: u32)->Operand fail
    {
        var converted = right
        let isShift   = op == .LeftShift or op == .RightShift
        if not isShift and isNumeric(left.type) and isNumeric(right.type)
        {
            converted = .convert(right, withScalar(right.type, scalarOf(left.type)))
        }

        let result = .binary(op, left, converted, line)
        if result.type != left.type
        {
            fail .error(line,
                        Format.toString("'=' : cannot convert from '%' to '%'", .typeName(result.type), .typeName(left.type)))
        }

        return result
    }

    // Returns a place whose address is computed once, for a read then a write.
    mtd resolved(place: Operand)->Operand
        where ends any FunctionIr.code.words
        where ends any FunctionIr.decorations
        where ends any TypeTable.types
    {
        if not place.indexCount
        {
            return place
        }

        var result = place
        result.id         = .address(place)
        result.indexCount = 0
        return result
    }

    // Fails when a type cannot be written, such as an image.
    private mtd const checkAssignable(place: Operand) fail
    {
        if not isNumeric(place.type) and .types.isOpaque(place.type)
        {
            fail .error(place.line, "l-value required (can't modify an opaque type)")
        }
    }

    // Parses `a ? b : c` and the binary operators.
    #[Swag.Propagate]
    private mtd parseConditional()->Operand fail
    {
        let condition = .parseBinary(1)
        return .kind() == .Question ? .parseChoice(condition) : condition
    }

    // Compiles the two sides of `? :`. Only the chosen one runs, unless both are plain names or
    // constants: OpSelect then takes them.
    #[Swag.Propagate]
    private mtd parseChoice(condition: Operand)->Operand fail
    {
        let line = .line()
        .advance()
        if condition.type != TypeBool
        {
            fail .error(line, "boolean expression expected before '?'")
        }

        let conditionId = .load(condition)
        let isLive      = not .dead
        let headBlock   = .block
        let trueLabel   = .code.newId()
        let falseLabel  = .code.newId()
        let mergeLabel  = .code.newId()

        let headAt = .code.code.words.count
        .emitVoid(.SelectionMerge, [mergeLabel, 0])
        .terminate(.BranchConditional, [conditionId, trueLabel, falseLabel])
        .openBlock(trueLabel, isLive, true)

        let trueAt       = .code.code.words.count
        var whenTrue     = .parseExpression()
        let isTrueSimple = isPlainName(whenTrue) and .code.code.words.count == trueAt
        let trueLoaded   = whenTrue.kind == .Void ? whenTrue : .loaded(whenTrue)
        let trueEnd      = .code.code.words.count
        let trueBlock    = .block
        .branch(mergeLabel)
        .openBlock(falseLabel, isLive, true)
        .expectToken(.Colon)

        let falseAt   = .code.code.words.count
        var whenFalse = .parseAssignment()
        let isSimple  = isTrueSimple and isPlainName(whenFalse) and .code.code.words.count == falseAt

        if (whenTrue.kind == .Void) != (whenFalse.kind == .Void)
        {
            fail .error(line, "'?:' : the two sides have different types")
        }

        if whenTrue.kind == .Void
        {
            .branch(mergeLabel)
            .openBlock(mergeLabel, isLive, true)
            return .noValue(line)
        }

        let type = .commonType(whenTrue.type, whenFalse.type)
        if type == TypeVoid or (not isNumeric(type) and .types.isOpaque(type))
        {
            fail .error(line,
                        Format.toString("'?:' : wrong operand types '%' and '%'",
                                        .typeName(whenTrue.type),
                                        .typeName(whenFalse.type)))
        }

        if isSimple
        {
            .code.code.words.resize(headAt)
            .block    = headBlock
            whenTrue  = .convert(.loaded(whenTrue), type)
            whenFalse = .convert(.loaded(whenFalse), type)
            return .value(type, .select(type, conditionId, whenTrue.id, whenFalse.id), line)
        }

        whenFalse = .convert(.loaded(whenFalse), type)

        // The type of the false side can convert the true one: move that back to where it belongs.
        let conversionAt = .code.code.words.count
        whenTrue = .convert(trueLoaded, type)
        rotateWords(ref .code.code, trueEnd, conversionAt)

        let falseBlock = .block
        .branch(mergeLabel)
        .openBlock(mergeLabel, isLive, true)
        return .value(type, .emit(.Phi, type, [whenTrue.id, trueBlock, whenFalse.id, falseBlock]), line)
    }

    // Returns the value a condition chooses, when both are computed.
    private mtd select(type: TypeId, condition, whenTrue, whenFalse: Ref)->Ref
    {
        if .constants.isKnown(condition) and isConstant(whenTrue) and isConstant(whenFalse)
        {
            return .constants.get(condition).low ? whenTrue : whenFalse
        }

        if isScalarOrVector(type)
        {
            return .operation(.Select, type, condition, whenTrue, whenFalse)
        }

        return .emit(.Select, type, condition, whenTrue, whenFalse)
    }

    // Returns the type two values meet at by implicit conversion, or [[TypeVoid]].
    mtd const commonType(a, b: TypeId)->TypeId
    {
        if a == b
        {
            return a
        }

        if not isNumeric(a) or not isNumeric(b) or not sameShape(a, b)
        {
            return TypeVoid
        }

        let scalar = commonScalar(scalarOf(a), scalarOf(b))
        return scalar == .Void ? TypeVoid : withScalar(a, scalar)
    }

    // Parses operators that bind at least as tightly as `lowest`.
    #[Swag.Propagate]
    private mtd parseBinary(lowest: u32)->Operand fail
    {
        var left = .parseUnary()
        while true
        {
            let op    = .kind()
            let index = operatorIndex(op)
            if index >= OperatorCount or Precedences[index] < lowest
            {
                return left
            }

            let line = .line()
            .advance()
            left = .loaded(left)
            if op == .AndAnd or op == .OrOr
            {
                left = .parseLogical(op, left, line)
                continue
            }

            let right = .loaded(.parseBinary(Precedences[index] + 1))
            left = .binary(op, left, right, line)
        }
    }

    // Compiles `left && right` or `left || right`. The right side runs only when it decides the
    // result, unless it is so simple that a branch costs more.
    #[Swag.Propagate]
    private mtd parseLogical(op: TokenKind, left: Operand, line: u32)->Operand fail
    {
        if left.type != TypeBool
        {
            fail .wrongOperands(op, left, left, line)
        }

        let headAt     = .code.code.words.count
        let isLive     = not .dead
        let headBlock  = .block
        let rightLabel = .code.newId()
        let mergeLabel = .code.newId()
        let isAnd      = op == .AndAnd
        .emitVoid(.SelectionMerge, [mergeLabel, 0])
        .terminate(.BranchConditional, [left.id, isAnd ? rightLabel : mergeLabel, isAnd ? mergeLabel : rightLabel])
        .openBlock(rightLabel, isLive, true)

        let rightAt = .code.code.words.count
        let place   = .parseBinary(Precedences[operatorIndex(op)] + 1)
        let chainAt = .code.code.words.count
        let right   = .loaded(place)
        if right.type != TypeBool
        {
            fail .wrongOperands(op, left, right, line)
        }

        let isTrivial = place.kind == .Place
                        ? chainAt == rightAt and .isTrivialPlace(place)
                        : .isTrivialCode(rightAt)
        if isTrivial
        {
            removeWords(ref .code.code, headAt, rightAt - headAt)
            .block = headBlock
            return .binary(op, left, right, line)
        }

        let rightBlock = .block
        .branch(mergeLabel)
        .openBlock(mergeLabel, isLive, true)
        return .value(TypeBool, .emit(.Phi, TypeBool, [left.id, headBlock, right.id, rightBlock]), line)
    }

    // Returns whether reading a variable, or one constituent of it, costs less than a branch.
    // glslang takes only the memory of the invocation and the uniforms for that.
    private mtd const isTrivialPlace(place: Operand)->bool
    {
        let isDirect = place.indexCount == 0 or
                       (place.indexCount == 1 and isConstant(.indices[place.firstIndex]))
        return isDirect and isTrivialStorage(place.storage) and not .outParameters.contains(place.id)
    }

    // Returns whether the instructions from `from` on are those of names and constants under one
    // operator at most.
    private mtd const isTrivialCode(from: u64)->bool
    {
        let words     = .code.code.words.toSlice()
        var at        = from
        var hasResult = false
        while at < words.count
        {
            let op = cast(SpvOp, words[at] & 0xFFFF)
            if op == .Load
            {
                let pointer   = words[at + 3]
                let isTrivial = isLocal(pointer)
                                ? not .outParameters.contains(pointer)
                                : isTrivialStorage(.unit.module.globalAt(pointer).storage)
                if hasResult or not isTrivial
                {
                    return false
                }
            }
            else
            {
                let isCompare = op >= .IEqual and op <= .FUnordGreaterThanEqual
                let isLogical = op == .LogicalEqual or op == .LogicalNotEqual or op == .LogicalNot
                let isPart    = op == .CompositeExtract or op == .Any or op == .All
                if hasResult or not (isCompare or isLogical or isPart)
                {
                    return false
                }

                hasResult = true
            }

            at += words[at] >> 16
        }

        return true
    }

    private mtd const wrongOperands(op: TokenKind, left, right: Operand, line: u32)->CompileError
    {
        return .error(line,
                      Format.toString("% : wrong operand types, no operation exists that takes '%' and '%'",
                                      tokenKindText(op),
                                      .typeName(left.type),
                                      .typeName(right.type)))
    }

    // Applies a binary operator to two loaded operands, `&&` and `||` without a branch.
    #[Swag.Propagate]
    mtd binary(op: TokenKind, left, right: Operand, line: u32)->Operand fail
    {
        if not isNumeric(left.type) or not isNumeric(right.type)
        {
            let isEquality   = op == .EqualEqual or op == .BangEqual
            let isComparable = left.type == right.type and left.kind == .Value and not .types.isOpaque(left.type)
            if not isEquality or not isComparable
            {
                fail .wrongOperands(op, left, right, line)
            }

            return .value(TypeBool, .equality(left.type, left.id, right.id, op == .EqualEqual), line)
        }

        if op == .LeftShift or op == .RightShift
        {
            return .shift(op, left, right, line)
        }

        // The two sides meet at one scalar type.
        let scalar = commonScalar(scalarOf(left.type), scalarOf(right.type))
        let opcode = binaryOp(op, scalar)
        if scalar == .Void or opcode == .Nop
        {
            fail .wrongOperands(op, left, right, line)
        }

        let leftType  = withScalar(left.type, scalar)
        let rightType = withScalar(right.type, scalar)
        let a         = .convertValue(left.id, left.type, leftType)
        let b         = .convertValue(right.id, right.type, rightType)

        if op == .EqualEqual or op == .BangEqual
        {
            if leftType != rightType
            {
                fail .wrongOperands(op, left, right, line)
            }

            return .value(TypeBool, .equality(leftType, a, b, op == .EqualEqual), line)
        }

        let type = resultType(op, leftType, rightType)
        if type == TypeVoid
        {
            fail .wrongOperands(op, left, right, line)
        }

        if .constants.isKnown(a) and .constants.isKnown(b)
        {
            return .value(type, .foldBinary(op, type, a, b), line)
        }

        if isFloating(scalar) and (op == .Star or isMatrixType(type))
        {
            return .value(type, .floatProduct(op, opcode, type, a, leftType, b, rightType), line)
        }

        // A scalar meets a vector component by component.
        let wideA = leftType != rightType and isScalarType(leftType) ? .smear(a, rightType) : a
        let wideB = leftType != rightType and isScalarType(rightType) ? .smear(b, leftType) : b
        if isFloating(scalar)
        {
            return .value(type, .emitArithmetic(opcode, type, wideA, wideB), line)
        }

        return .value(type, .operation(opcode, type, wideA, wideB), line)
    }

    #[Swag.Propagate]
    private mtd shift(op: TokenKind, left, right: Operand, line: u32)->Operand fail
    {
        let rows        = rowsOf(right.type)
        let areIntegers = isInteger(scalarOf(left.type)) and isInteger(scalarOf(right.type))
        if not areIntegers or (rows > 1 and rows != rowsOf(left.type))
        {
            fail .wrongOperands(op, left, right, line)
        }

        if .isKnown(left) and .isKnown(right)
        {
            return .value(left.type, .foldBinary(op, left.type, left.id, right.id), line)
        }

        let countType = withScalar(left.type, scalarOf(right.type))
        let count     = right.type == countType ? right.id : .smear(right.id, countType)
        let opcode    = binaryOp(op, scalarOf(left.type))
        return .value(left.type, .operation(opcode, left.type, left.id, count), line)
    }

    // Compiles a product of floats, or an operation on matrices.
    private mtd floatProduct(op: TokenKind,
                             opcode: SpvOp,
                             type: TypeId,
                             a: Ref,
                             leftType: TypeId,
                             b: Ref,
                             rightType: TypeId)->Ref
    {
        if op == .Star
        {
            let isScaled = leftType != rightType and (isScalarType(leftType) or isScalarType(rightType))
            if isScaled
            {
                let scale: SpvOp = isMatrixType(type) ? .MatrixTimesScalar : .VectorTimesScalar
                let vector       = isScalarType(leftType) ? b : a
                return .emitArithmetic(scale, type, vector, isScalarType(leftType) ? a : b)
            }

            var product: SpvOp = .FMul
            if isMatrixType(leftType)
            {
                product = isMatrixType(rightType) ? .MatrixTimesMatrix : .MatrixTimesVector
            }
            else if isMatrixType(rightType)
            {
                product = .VectorTimesMatrix
            }

            return .emitArithmetic(product, type, a, b)
        }

        if op == .Slash and isScalarType(rightType)
        {
            let single  = TypeTable.scalarType(scalarOf(type))
            let inverse = .emitArithmetic(.FDiv, single, .one(single), b)
            return .emitArithmetic(.MatrixTimesScalar, type, a, inverse)
        }

        // The other operations go column by column.
        let column = TypeTable.vectorType(scalarOf(type), rowsOf(type))
        let wideA  = isScalarType(leftType) ? .smear(a, column) : NoRef
        let wideB  = isScalarType(rightType) ? .smear(b, column) : NoRef
        var columns: [4] Ref
        for i in columnsOf(type)
        {
            let columnA = wideA != NoRef ? wideA : .extract(a, type, i)
            let columnB = wideB != NoRef ? wideB : .extract(b, type, i)
            columns[i] = .emitArithmetic(opcode, column, columnA, columnB)
        }

        return .compose(type, columns[0 until columnsOf(type)])
    }

    // Compares two values of one type as `==` does, or `!=`.
    mtd equality(type: TypeId, a, b: Ref, wantsEqual: bool)->Ref
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
        where ends any FunctionIr.code.words
    {
        if .constants.isKnown(a) and .constants.isKnown(b)
        {
            return .constants.boolean(.constantsEqual(type, a, b) == wantsEqual)
        }

        if isScalarOrVector(type)
        {
            let op      = binaryOp(wantsEqual ? .EqualEqual : .BangEqual, scalarOf(type))
            let compare = TypeTable.vectorType(.Bool, rowsOf(type))
            let result  = isFloating(scalarOf(type)) ? .emit(op, compare, a, b) : .operation(op, compare, a, b)
            return isScalarType(type) ? result : .emit(wantsEqual ? .All : .Any, TypeBool, result)
        }

        var result = NoRef
        for i in .partCount(type)
        {
            let part = .partType(type, i)
            let same = .equality(part, .extract(a, type, i), .extract(b, type, i), wantsEqual)
            result = result == NoRef ? same : .emit(wantsEqual ? .LogicalAnd : .LogicalOr, TypeBool, result, same)
        }

        return result
    }

    #[Swag.Propagate]
    private mtd parseUnary()->Operand fail
    {
        let op   = .kind()
        let line = .line()
        switch op
        {
        case .Plus, .Minus, .Tilde, .Bang:
            .enter(1)
            defer .depth -= 1
            .advance()
            return .unary(op, .loaded(.parseUnary()), line)

        case .PlusPlus, .MinusMinus:
            .enter(1)
            defer .depth -= 1
            .advance()
            return .step(op, .parseUnary(), line).changed

        default:
            return .parsePostfix()
        }
    }

    // Applies a unary operator to a loaded operand.
    #[Swag.Propagate]
    mtd unary(op: TokenKind, operand: Operand, line: u32)->Operand fail
    {
        let type    = operand.type
        let scalar  = scalarOf(type)
        let isValid = op == .Bang ? type == TypeBool : op == .Tilde ? isInteger(scalar) : scalar > .Bool
        if not isValid
        {
            fail .error(line, Format.toString("% : wrong operand type '%'", tokenKindText(op), .typeName(type)))
        }

        if op == .Plus
        {
            return .value(type, operand.id, line)
        }

        if .constants.isKnown(operand.id)
        {
            return .value(type, .foldUnary(op, type, operand.id), line)
        }

        if op == .Minus and isFloating(scalar)
        {
            return .value(type, .negate(type, operand.id), line)
        }

        let opcode: SpvOp = op == .Bang ? .LogicalNot : op == .Tilde ? .Not : .SNegate
        return .value(type, .operation(opcode, type, operand.id), line)
    }

    private mtd negate(type: TypeId, id: Ref)->Ref
    {
        if isMatrixType(type)
        {
            let column = TypeTable.vectorType(scalarOf(type), rowsOf(type))
            var columns: [4] Ref
            for i in columnsOf(type)
            {
                columns[i] = .negate(column, .extract(id, type, i))
            }

            return .compose(type, columns[0 until columnsOf(type)])
        }

        let result = .emit(.FNegate, type, id)
        if .precise
        {
            .decorate(result, .NoContraction)
        }

        return result
    }

    // Compiles `++` or `--`.
    #[Swag.Propagate]
    private mtd step(op: TokenKind, operand: Operand, line: u32)->Stepped fail
    {
        .checkWritable(operand)
        let scalar = scalarOf(operand.type)
        if scalar <= .Bool
        {
            fail .error(line,
                        Format.toString("% : wrong operand type '%'", tokenKindText(op), .typeName(operand.type)))
        }

        let place  = .resolved(operand)
        let before = .loaded(place)
        let single = TypeTable.scalarType(scalar)
        let one    = .value(single, .one(single), line)
        let after  = .binary(op == .PlusPlus ? .Plus : .Minus, before, one, line)
        .store(place, after)
        return {before, after}
    }

    #[Swag.Propagate]
    private mtd parsePostfix()->Operand fail
    {
        var result = .parsePrimary()
        while true
        {
            switch .kind()
            {
            case .Dot:
                .advance()
                .selectMember(ref result)

            case .LeftBracket:
                .advance()
                .selectElement(ref result)
                .expectToken(.RightBracket)

            case .PlusPlus, .MinusMinus:
                let op   = .kind()
                let line = .line()
                .advance()
                result = .step(op, result, line).original

            default:
                return result
            }
        }
    }

    #[Swag.Propagate]
    private mtd parsePrimary()->Operand fail
    {
        let token = ref .tokens[.at]
        let line  = token.line
        let value = token.value
        switch token.kind
        {
        case .Identifier:
            return .parseName()

        case .TypeName:
            return .parseConstructor(.types.wordType(value))

        case .IntLiteral:
            return .literal(.Int, value)

        case .UIntLiteral:
            return .literal(.UInt, value)

        case .Int16Literal:
            return .literal(.Int16, value)

        case .UInt16Literal:
            return .literal(.UInt16, value)

        case .FloatLiteral:
            return .literal(.Float, .unit.stream.wide[value])

        case .DoubleLiteral:
            return .literal(.Double, .unit.stream.wide[value])

        case .Float16Literal:
            return .literal(.Float16, .unit.stream.wide[value])

        case .Int64Literal:
            return .literal(.Int64, .unit.stream.wide[value])

        case .UInt64Literal:
            return .literal(.UInt64, .unit.stream.wide[value])

        case .BoolLiteral:
            .advance()
            return .value(TypeBool, .constants.boolean(value != 0), line)

        case .LeftParen:
            .advance()
            let result = .parseExpression()
            .expectToken(.RightParen)
            return result

        case .Keyword:
            if value == cast(u32, Word.K_nonuniformEXT)
            {
                return .parseNonUniform()
            }

            fail .unexpected()

        default:
            fail .unexpected()
        }
    }

    // Returns the constant of a literal token: every float is an f64 until it is written.
    private mtd literal(scalar: Scalar, bits: u64)->Operand
    {
        let type = TypeTable.scalarType(scalar)
        let line = .line()
        .advance()
        return .value(type, .writeScalar(type, bits), line)
    }

    // Parses `nonuniformEXT(x)`: what depends on `x` can differ between invocations.
    #[Swag.Propagate]
    private mtd parseNonUniform()->Operand fail
    {
        .advance()
        .expectToken(.LeftParen)
        var result = .parseExpression()
        .expectToken(.RightParen)
        .code.need(.ShaderNonUniform)

        // An image stays a place: loading it decorates what it loads.
        if result.kind == .Place and not isNumeric(result.type) and .types.isOpaque(result.type)
        {
            result.access |= .NonUniform
            return result
        }

        // The decoration is on a copy: the value can have other uses.
        result = .loaded(result)
        if not isConstant(result.id)
        {
            result.id = .emit(.CopyObject, result.type, result.id)
            .decorate(result.id, .NonUniform)
        }

        result.access |= .NonUniform
        return result
    }

    // Parses an expression that starts by a name: a variable, a constant, a call or a constructor.
    #[Swag.Propagate]
    private mtd parseName()->Operand fail
    {
        let name        = .tokenValue()
        let line        = .line()
        let declaration = .find(name)
        if not declaration
        {
            .advance()
            return .parseBuiltinName(name, line)
        }

        switch declaration.kind
        {
        case .Constant:
            if declaration.id == NoRef
            {
                fail .nameError(line, name, "no value yet: a fixed workgroup size has to be declared first")
            }

            .advance()
            var result = .value(declaration.type, declaration.id, line)
            result.access = declaration.access & .NonUniform
            return result

        case .Variable:
            .advance()
            let isGlobal   = not isLocal(declaration.id)
            let memoryType = isGlobal ? .unit.module.globals[refIndex(declaration.id)].type : declaration.type
            var result     = .place(declaration.storage, declaration.type, memoryType, declaration.id, line)
            result.access = declaration.access
            return result

        case .BlockMember:
            .advance()
            let block  = .unit.module.globals[refIndex(declaration.id)].type
            let member = .types.member(block, declaration.index)
            .needBuiltin(member.builtIn)
            let isLast = declaration.index == .types.get(block).length - 1
            .checkRuntimeMember(declaration.type, declaration.storage, isLast)
            var result = .place(declaration.storage, block, block, declaration.id, line)
            result.access = declaration.access | memberAccess(member.flags)
            .addIndex(ref result, .index(declaration.index), declaration.type, member.type)
            return result

        case .Struct:
            return .parseConstructor(declaration.type)

        case .Function:
            .advance()
            return .parseCall(name, line)
        }
    }

    #[Swag.Propagate]
    private mtd parseBuiltinName(name: NameId, line: u32)->Operand fail
    {
        let isCall = .kind() == .LeftParen
        if isCall and name >= cast(u32, Word.F_radians) and name < cast(u32, Word.V_gl_VertexIndex)
        {
            let first = .arguments.count
            .parseArguments(builtinPlaceArguments(name))
            let result = .callBuiltin(name, .argumentsFrom(first), line)
            .arguments.resize(first)
            return result
        }

        if name >= cast(u32, Word.C_gl_RayFlagsNoneEXT) and name < cast(u32, Word.L_location)
        {
            return .builtinConstant(name, line)
        }

        fail .unknownName(line, name, isCall ? "no matching overloaded function found" : "undeclared identifier")
    }

    // Parses `(a, b)` and pushes the arguments on `arguments`. Each is read before the next one is
    // parsed, except those whose bit in `places` is set, which stay places. When there are several,
    // they convert to `scalar`, unless it is `Void`.
    #[Swag.Propagate]
    mtd parseArguments(places: u32, scalar: Scalar = .Void) fail
    {
        .expectToken(.LeftParen)
        if .accept(.RightParen)
        {
            return
        }

        // `f(void)` has no argument.
        if .kind() == .TypeName and
           .tokenValue() == cast(u32, Word.T_void) and
           .kindAt(1) == .RightParen
        {
            .at += 2
            return
        }

        var index = 0_u32
        while true
        {
            let argument = .parseAssignment()
            if argument.kind == .Void
            {
                fail .error(argument.line, "a void expression cannot be an argument")
            }

            let isPlace  = index < 32 and places & (1_u32 << index) != 0
            var given    = isPlace ? argument : .loaded(argument)
            let isMatrix = isMatrixType(given.type) and not isFloating(scalar)
            if scalar != .Void and
               isNumeric(given.type) and
               not isMatrix and
               (index or .kind() == .Comma)
            {
                let converted = withScalar(given.type, scalar)
                given = .value(converted, .convertValue(given.id, given.type, converted), given.line)
            }

            .arguments.add(given)
            index += 1
            if not .accept(.Comma)
            {
                break
            }
        }

        .expectToken(.RightParen)
    }

    // Parses the call of a constructor. The current token is the name of `type`.
    #[Swag.Propagate]
    private mtd parseConstructor(type: TypeId)->Operand fail
    {
        const Unsized = Swag.U32.Max

        let line = .line()
        .advance()

        // `float[2][3]` is an array of two arrays of three.
        var lengths: [8] u32
        var dimensions = 0_u32
        while .accept(.LeftBracket)
        {
            if dimensions == lengths.count
            {
                fail .error(line, "too many array dimensions")
            }

            lengths[dimensions] = .kind() == .RightBracket ? Unsized : .parseConstantInt()
            dimensions += 1
            .expectToken(.RightBracket)
        }

        let first = .arguments.count
        .parseArguments(0, dimensions ? .Void : scalarOf(type))
        let arguments = .argumentsFrom(first)

        var result = type
        for i in dimensions
        {
            var length = lengths[dimensions - 1 - i]
            if length == Unsized
            {
                if i != dimensions - 1
                {
                    fail .error(line, "only the outermost dimension of an array constructor can be omitted")
                }

                length = cast(u32, arguments.count)
            }

            result = .types.array(result, length)
        }

        let value = .construct(result, arguments, line)
        .arguments.resize(first)
        return value
    }

    // Leads an operand on by `.name`: a member, a swizzle or `.length()`.
    #[Swag.Propagate]
    private mtd selectMember(operand: *Operand) fail
    {
        let line = .line()
        let name = .tokenValue()
        if .kind() != .Identifier
        {
            fail .unexpected(.Identifier)
        }

        .advance()
        if name == cast(u32, Word.F_length) and .kind() == .LeftParen
        {
            .advance()
            .expectToken(.RightParen)
            deref operand = .lengthOf(deref operand, line)
            return
        }

        if isScalarOrVector(operand.type)
        {
            .selectComponents(operand, name, line)
            return
        }

        let info = .types.get(operand.type)
        if info.kind != .Struct
        {
            fail .nameError(line, name, Format.toString("'%' does not have fields", .typeName(operand.type)))
        }

        for i in info.length
        {
            let member = .types.member(operand.type, i)
            if member.name != name
            {
                continue
            }

            if operand.kind == .Value
            {
                deref operand = .value(member.type, .extract(operand.id, operand.type, i), line)
                return
            }

            let memoryMember = .types.member(operand.memoryType, i)
            .needBuiltin(memoryMember.builtIn)
            .checkRuntimeMember(member.type, operand.storage, i == info.length - 1)
            operand.access |= memberAccess(memoryMember.flags)
            operand.line   = line
            .addIndex(operand, .index(i), member.type, memoryMember.type)
            return
        }

        fail .nameError(line, name, Format.toString("no such field in structure '%'", .typeName(operand.type)))
    }

    // Fails when a member without a size, that is not the last one of a buffer, has a variable index.
    private mtd const checkRuntimeMember(type: TypeId, storage: SpvStorage, isLast: bool) fail
    {
        let isBuffer = storage == .StorageBuffer or storage == .PhysicalStorageBuffer
        if .types.get(type).kind != .RuntimeArray or (isBuffer and isLast) or .kind() != .LeftBracket
        {
            return
        }

        if .kindAt(1) != .IntLiteral or .kindAt(2) != .RightBracket
        {
            fail .error(.line(), "'[' : array must be redeclared with a size before being indexed with a variable")
        }
    }

    // Declares what the use of a member of `gl_PerVertex` or its peers needs.
    private mtd needBuiltin(builtIn: u32)
    {
        if builtIn == Swag.U32.Max
        {
            return
        }

        let capability = builtInCapability(cast(SpvBuiltIn, builtIn), .unit.module.stage)
        if capability != NoCapability
        {
            .code.need(cast(SpvCapability, capability))
        }
    }

    // Applies a swizzle such as `.xy` to a scalar or a vector.
    #[Swag.Propagate]
    private mtd selectComponents(operand: *Operand, name: NameId, line: u32) fail
    {
        let text = .unit.stream.names.text(name)
        var swizzle: [4] u8
        if not parseSwizzle(text, rowsOf(operand.type), ref swizzle)
        {
            fail .nameError(line, name, "vector swizzle selection out of range or mixing component sets")
        }

        let count     = cast(u32, text.count)
        let component = TypeTable.scalarType(scalarOf(operand.type))
        let type      = component + count - 1
        operand.line = line

        if operand.kind == .Value
        {
            deref operand = .value(type, .swizzleValue(operand.id, operand.type, swizzle, count), line)
            return
        }

        if isScalarType(operand.type)
        {
            if count > 1
            {
                let scalar = .load(deref operand)
                deref operand = .value(type, .smear(scalar, type), line)
            }

            return
        }

        // A swizzle of a swizzle selects among its components.
        if operand.swizzleCount
        {
            for i in count
            {
                swizzle[i] = operand.swizzle[swizzle[i]]
            }
        }

        if count == 1
        {
            let memoryComponent = TypeTable.scalarType(scalarOf(operand.memoryType))
            operand.swizzleCount = 0
            .addIndex(operand, .index(swizzle[0]), component, memoryComponent)
            return
        }

        operand.swizzle      = swizzle
        operand.swizzleCount = cast(u8, count)
        operand.type         = type
    }

    // Selects components of a value.
    private mtd swizzleValue(id: Ref, type: TypeId, swizzle: [4] u8, count: u32)->Ref
    {
        let result = TypeTable.vectorType(scalarOf(type), count)
        if isScalarType(type)
        {
            return count == 1 ? id : .smear(id, result)
        }

        if count == 1
        {
            return .extract(id, type, swizzle[0])
        }

        if not isConstant(id)
        {
            return .shuffle(id, result, swizzle, count)
        }

        var parts: [4] Ref
        for i in count
        {
            parts[i] = .extract(id, type, swizzle[i])
        }

        return .constants.composite(result, parts[0 until count])
    }

    // Leads an operand on by `[index]`. The current token is the first of the index.
    #[Swag.Propagate]
    private mtd selectElement(operand: *Operand) fail
    {
        let line        = .line()
        let index       = .loaded(.parseExpression())
        let info        = .types.get(operand.type)
        let isArray     = info.kind == .Array or info.kind == .RuntimeArray
        let isIndexable = isArray or isVectorType(operand.type) or isMatrixType(operand.type)
        if not isIndexable
        {
            fail .error(line, "'[' : left of '[' is not of type array, matrix, or vector")
        }

        if not isScalarType(index.type) or not isInteger(scalarOf(index.type))
        {
            fail .error(line, "'[' : integer expression required")
        }

        let element     = .partType(operand.type, 0)
        let isKnown     = .constants.isKnown(index.id)
        let known       = isKnown ? .constants.get(index.id).low : 0
        let isKnownSize = info.lengthRef == NoRef or .constants.get(info.lengthRef).kind == .Specialization
        let isSized     = info.kind != .RuntimeArray
        if isKnown and isSized and isKnownSize and known >= .partCount(operand.type)
        {
            fail .error(line, Format.toString("'[' : index out of range '%'", cast #bit (s32, known)))
        }

        // Descriptors are the arrays without a size that a variable indexes, with the last member of a
        // buffer: `selectMember` checks that one.
        let isDescriptor = not isSized and
                           operand.kind == .Place and
                           not operand.indexCount and
                           operand.storage != .Function
        if isDescriptor and not isKnown and not (.unit.stream.extensions & .NonuniformQualifier)
        {
            fail .error(line, "'variable index' : required extension not requested: GL_EXT_nonuniform_qualifier")
        }

        operand.line = line
        if operand.kind == .Value
        {
            if isKnown
            {
                deref operand = .value(element, .extract(operand.id, operand.type, known), line)
                return
            }

            if isVectorType(operand.type)
            {
                let component = .emit(.VectorExtractDynamic, element, operand.id, index.id)
                deref operand = .value(element, component, line)
                return
            }

            deref operand = .spilled(deref operand)
        }

        if operand.swizzleCount
        {
            .selectSwizzled(operand, index.id, isKnown, known)
            return
        }

        if not isConstant(index.id) and not isNumeric(element)
        {
            .needDescriptorIndexing(operand, element, index.access & .NonUniform != 0)
        }

        operand.access |= index.access & .NonUniform
        .addIndex(operand, index.id, element, .partType(operand.memoryType, 0))
    }

    // Declares what an index that is not constant needs when it chooses a descriptor.
    private mtd needDescriptorIndexing(array: *const Operand, element: TypeId, isNonUniform: bool)
    {
        // An array without a size that a variable indexes keeps none, even when the code is dropped.
        if not isLocal(array.id) and not array.indexCount
        {
            .unit.module.globalAt(array.id).isIndexed = true
        }

        let info = .types.get(element)
        if info.kind == .Image or info.kind == .SampledImage
        {
            let image     = info.kind == .Image ? info.image : .types.get(info.element).image
            let isStorage = image.sampled == 2
            if image.dim == .SubpassData
            {
                .code.need(isNonUniform
                           ? .InputAttachmentArrayNonUniformIndexing
                           : .InputAttachmentArrayDynamicIndexing)
            }
            else if image.dim == .Buffer and isStorage
            {
                .code.need(isNonUniform
                           ? .StorageTexelBufferArrayNonUniformIndexing
                           : .StorageTexelBufferArrayDynamicIndexing)
            }
            else if image.dim == .Buffer
            {
                .code.need(isNonUniform
                           ? .UniformTexelBufferArrayNonUniformIndexing
                           : .UniformTexelBufferArrayDynamicIndexing)
            }
            else if isNonUniform
            {
                .code.need(isStorage ? .StorageImageArrayNonUniformIndexing : .SampledImageArrayNonUniformIndexing)
            }

            return
        }

        let isBlock = not isLocal(array.id) and .unit.module.globalAt(array.id).isBlock and not array.indexCount
        if isNonUniform and isBlock
        {
            let isBuffer = array.storage == .StorageBuffer
            .code.need(isBuffer ? .StorageBufferArrayNonUniformIndexing : .UniformBufferArrayNonUniformIndexing)
        }
    }

    // Leads a place with a swizzle on by the index of one of its components.
    private mtd selectSwizzled(operand: *Operand, index: Ref, isKnown: bool, known: u32)
    {
        let component       = TypeTable.scalarType(scalarOf(operand.type))
        let memoryComponent = TypeTable.scalarType(scalarOf(operand.memoryType))
        var selected        = NoRef
        if isKnown
        {
            selected = .index(operand.swizzle[known])
        }
        else
        {
            var parts: [4] Ref
            for i in operand.swizzleCount
            {
                parts[i] = .constants.u32Constant(operand.swizzle[i])
            }

            let map  = TypeTable.vectorType(.UInt, operand.swizzleCount)
            let list = .constants.composite(map, parts[0 until operand.swizzleCount])
            selected = .emit(.VectorExtractDynamic, TypeUInt, list, index)
        }

        operand.swizzleCount = 0
        .addIndex(operand, selected, component, memoryComponent)
    }

    // Copies a value to a variable, so an index that is not constant reaches its parts.
    private mtd spilled(operand: Operand)->Operand
    {
        if not isConstant(operand.id)
        {
            let variable = .newVariable(operand.type)
            .emitVoid(.Store, [variable, operand.id])
            return .place(.Function, operand.type, operand.type, variable, operand.line)
        }

        for known in .constantPlaces
        {
            if known.constant == operand.id
            {
                return .place(.Function, operand.type, operand.type, known.variable, operand.line)
            }
        }

        let variable = .newVariable(operand.type, initializer: operand.id)
        .decorate(variable, .NonWritable)
        .constantPlaces.add({operand.id, variable})
        return .place(.Function, operand.type, operand.type, variable, operand.line)
    }

    // Compiles `.length()`.
    #[Swag.Propagate]
    private mtd lengthOf(operand: Operand, line: u32)->Operand fail
    {
        if isVectorType(operand.type) or isMatrixType(operand.type)
        {
            return .value(TypeInt, .index(.partCount(operand.type)), line)
        }

        let info = .types.get(operand.type)
        if info.kind == .Array
        {
            if info.lengthRef == NoRef
            {
                return .value(TypeInt, .index(info.length), line)
            }

            let lengthType = .constants.get(info.lengthRef).type
            return .value(TypeInt, .convertValue(info.lengthRef, lengthType, TypeInt), line)
        }

        if info.kind != .RuntimeArray
        {
            fail .error(line, "'length' : operand is not an array, a vector or a matrix")
        }

        // The array is the last member of a block: OpArrayLength takes the block and the member.
        if operand.kind != .Place or not operand.indexCount or isLocal(operand.id)
        {
            fail .error(line, "'length' : the array must be the last member of a buffer block")
        }

        var block = operand
        block.indexCount -= 1
        block.memoryType = .unit.module.globals[refIndex(operand.id)].type
        for i in block.indexCount
        {
            let index    = .indices[operand.firstIndex + i]
            let isMember = .types.get(block.memoryType).kind == .Struct
            block.memoryType = .partType(block.memoryType, isMember ? .constants.get(index).low : 0)
        }

        if .types.get(block.memoryType).kind != .Struct
        {
            fail .error(line, "'length' : the array must be the last member of a buffer block")
        }

        let member = .constants.get(.indices[operand.firstIndex + block.indexCount]).low
        if operand.storage != .StorageBuffer or member + 1 != .types.get(block.memoryType).length
        {
            fail .error(line, "'length' : array must be declared with a size before using this method")
        }

        let length = .emit(.ArrayLength, TypeUInt, .address(block), member)
        return .value(TypeInt, .convertValue(length, TypeUInt, TypeInt), line)
    }

    // Parses a constant expression and converts it to `type`.
    #[Swag.Propagate]
    mtd parseConstant(type: TypeId)->Ref fail
        where ends any FunctionIr.calls
        where ends any FunctionIr.code.words
        where ends any FunctionIr.decorations
    {
        let line  = .line()
        let value = .convert(.parseConditional(), type)
        if value.kind != .Value or not isConstant(value.id)
        {
            fail .error(line, "constant expression required")
        }

        return value.id
    }

    // Parses a constant expression that gives an integer, such as an array size.
    #[Swag.Propagate]
    mtd parseConstantInt()->u32 fail
    {
        let line  = .line()
        let value = .parseConditional()
        if not .isKnown(value) or not isScalarType(value.type) or not isInteger(scalarOf(value.type))
        {
            fail .error(line, "constant integer expression required")
        }

        return .constants.get(value.id).low
    }

    // Parses the initializer of a variable of `type`: an expression or a list in braces. The
    // result has the type of the variable: an array without a size takes the number of elements.
    #[Swag.Propagate]
    mtd parseInitializer(type: TypeId)->Operand fail
    {
        if .kind() == .LeftBrace
        {
            return .parseInitializerList(type)
        }

        let value = .parseAssignment()
        let info  = .types.get(type)
        if info.kind == .RuntimeArray
        {
            let given = .types.get(value.type)
            if given.kind == .Array and given.element == info.element
            {
                return .loaded(value)
            }
        }

        return .loaded(.convert(value, type))
    }

    #[Swag.Propagate]
    private mtd parseInitializerList(type: TypeId)->Operand fail
    {
        let line        = .line()
        let kind        = .types.get(type).kind
        let isUnsized   = kind == .RuntimeArray
        let isComposite = kind == .Vector or kind == .Matrix or kind == .Array or kind == .Struct
        if not isComposite and not isUnsized
        {
            fail .error(line, "initializer list : the type does not take a list")
        }

        .advance()
        let first  = .arguments.count
        let wanted = isUnsized ? Swag.U32.Max : .partCount(type)
        var count  = 0_u32
        while .kind() != .RightBrace
        {
            if count == wanted
            {
                fail .error(line, "initializer list : too many elements")
            }

            .arguments.add(.parseInitializer(.partType(type, count)))
            count += 1
            if not .accept(.Comma)
            {
                break
            }
        }

        .expectToken(.RightBrace)
        if not count or (not isUnsized and count != wanted)
        {
            fail .error(line, "initializer list : wrong number of elements")
        }

        let parts    = .argumentsFrom(first)
        let whole    = isUnsized ? .types.array(parts[0].type, count) : type
        let firstRef = .indices.count
        for part in parts
        {
            .indices.add(part.id)
        }

        let id = .compose(whole, .indicesFrom(firstRef))
        .indices.resize(firstRef)
        .arguments.resize(first)
        return .value(whole, id, line)
    }
}

// Returns the type of `left op right` for an operator that is neither a shift nor an equality, or
// [[TypeVoid]] when the shapes do not fit. The scalar types agree.
private func resultType(op: TokenKind, left, right: TypeId)->TypeId
{
    let isComparison = op >= .Less and op <= .GreaterEqual
    let isLogical    = op >= .AndAnd and op <= .OrOr
    if isComparison or isLogical
    {
        return left == right and isScalarType(left) ? TypeBool : TypeVoid
    }

    if left == right and (op != .Star or not isMatrixType(left))
    {
        return left
    }

    if isScalarType(left) or isScalarType(right)
    {
        return isScalarType(left) ? right : left
    }

    if op != .Star
    {
        return TypeVoid
    }

    // Linear algebra: the inner sizes agree.
    let scalar = scalarOf(left)
    if isMatrixType(left) and isMatrixType(right)
    {
        return columnsOf(left) == rowsOf(right)
               ? TypeTable.matrixType(scalar, columnsOf(right), rowsOf(left))
               : TypeVoid
    }

    if isMatrixType(left)
    {
        return columnsOf(left) == rowsOf(right) ? TypeTable.vectorType(scalar, rowsOf(left)) : TypeVoid
    }

    if isMatrixType(right)
    {
        return rowsOf(left) == rowsOf(right) ? TypeTable.vectorType(scalar, columnsOf(right)) : TypeVoid
    }

    return TypeVoid
}

// Returns whether an operand names a variable or a value, without any selection.
func isPlainName(operand: Operand)->bool
{
    let isWhole = not operand.indexCount and not operand.swizzleCount
    return operand.kind == .Value or (operand.kind == .Place and isWhole)
}

private func isTrivialStorage(storage: SpvStorage)->bool
{
    switch storage
    {
    case .Function, .Private, .Uniform, .PushConstant, .UniformConstant: return true
    default: return false
    }
}

private func memberAccess(flags: MemberFlags)->AccessFlags
{
    var result: AccessFlags
    if flags & .ReadOnly
    {
        result |= .ReadOnly
    }

    if flags & .WriteOnly
    {
        result |= .WriteOnly
    }

    return result
}

// By character of a swizzle: the component, and the set it belongs to from bit 2.
private const SwizzleLetters: [256] u8 = #run
{
    const Sets = ["xyzw", "rgba", "stpq"]
    var letters: [256] u8 = 0xFF
    for letterSet, index in Sets
    {
        for letter, component in letterSet
        {
            letters[letter] = cast(u8, index * 4 + component)
        }
    }

    return letters
}

// Reads a swizzle such as `xyz`, `rg` or `st` of a vector of `rows` components.
private func parseSwizzle(text: string, rows: u32, result: *[4] u8)->bool
{
    if text.count > 4
    {
        return false
    }

    let set = SwizzleLetters[text[0]] >> 2
    for letter, i in text
    {
        let code = SwizzleLetters[letter]
        if code == 0xFF or code >> 2 != set or code & 3 >= rows
        {
            return false
        }

        (deref result)[i] = code & 3
    }

    return true
}

// Swaps the words of `[from, middle)` with those from `middle` to the end. Instructions hold no
// position, so they can move.
func rotateWords(code: *WordBuffer, from, middle: u64)
    where ends code.words
{
    let end   = code.words.count
    let moved = end - middle
    if not moved
    {
        return
    }

    code.words.resize(end + moved)
    let words = code.words.storage()
    Memory.copy(words + end, words + middle, moved * #sizeof(u32))
    Memory.copyOverlapping(words + from + moved, words + from, (middle - from) * #sizeof(u32))
    Memory.copy(words + from, words + end, moved * #sizeof(u32))
    code.words.resize(end)
}

private func removeWords(code: *WordBuffer, from, count: u64)
{
    let words = code.words.storage()
    let tail  = code.words.count - from - count
    Memory.copyOverlapping(words + from, words + from + count, tail * #sizeof(u32))
    code.words.resize(from + tail)
}
