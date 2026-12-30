#global #[Swag.StrictSafety]
#global public

// Names every message the front end can report.
//
// `Lex` messages concern characters, `Parser` messages concern the grammar.
enum DiagnosticId: u16
{
    LexErrNotUtf8
    LexErrUnclosedNestedComment
    LexErrUnclosedComment
    LexErrStringEol
    LexErrUnclosedString
    LexErrStringOpenLine
    LexErrStringCloseLine
    LexErrStringIndent
    LexErrConsecutiveNumSep
    LexErrLeadingNumSep
    LexErrLeadingZero
    LexErrNumberMarkerCase
    LexErrTrailingNumSep
    LexErrMissingHexDigit
    LexErrMissingBinDigit
    LexErrMissingExponent
    LexErrInvalidBinDigit
    LexErrInvalidEscape
    LexErrEmptyChar
    LexErrUnclosedChar
    LexErrInvalidHexDigit
    LexErrIncompleteHexEscape
    LexErrEmptyHexEscape
    LexErrNonAsciiStringEscape
    LexErrTooManyCharChar
    LexErrInvalidNumberSuffix
    LexErrInvalidChar
    LexErrReservedIdentifier
    ParserErrTerminalBang
    ParserErrLineStartOperator
    ParserErrIndentedMember
    ParserErrClauseNeedsWord
    ParserErrUnexpectedToken
    ParserErrReturnValueBeforeClosing
    ParserErrExpectedToken
    ParserErrExpectedTokenFam
    ParserErrExpectedTokenBefore
    ParserErrExpectedTokenFamBefore
    ParserErrExpectedClosing
    ParserErrExpectedClosingBefore
    ParserErrInvalidType
    ParserErrAnonymousStructNeedsKeyword
    ParserErrExpectedArrayDim
    ParserErrExpectedSepStmt
    ParserErrEmptyLiteralSuffix
    ParserErrInvalidLiteralSuffix
    ParserErrCstyleLogicalOp
    ParserErrPrefixAmpersand
    ParserErrNotBeforeOperator
    ParserErrOrElseBeforeOperator
    ParserErrChainedComparison
    ParserErrMixedBitArithmetic
    ParserErrPostfixDeref
    ParserErrUnnamedRead
    ParserErrForRangeMissingLowerBound
    ParserErrForMissingBinding
    ParserErrParallelRangeOr
    ParserErrHashIfSpelling
    ParserErrAngleGeneric
    ParserErrInfixCastSpelling
    ParserErrPostfixUpdate
    ParserErrCaseBrace
    ParserErrMemberSemicolon
    ParserErrStatementSemicolon
    ParserErrConstraintIntroducer
    ParserErrStorageBeforeAccess
    ParserErrMultipleInitializers
    ParserErrElifSpelling
    ParserErrConstParameter
    ParserErrRangeSpelling
    ParserErrReturnTypeNeedsArrow
    ParserErrPublicExpressionReturn
    ParserErrReturnFunctionNeedsParentheses
    ParserErrSpacedPostfix
    ParserErrNumericDotNeedsMember
    ParserErrScopeSpelling
    ParserErrSliceSpelling
    ParserErrShortDeclaration
    ParserErrDuplicatedModifier
    ParserErrExpectedControlBlock
    ParserErrUnconditionalWhile
    ParserErrForeignFunctionKeyword
    ParserErrAssignInCondition
    ParserErrGenericParamsBeforeName
    ParserErrGenericParamMarker
    ParserErrTypePatternBindingPosition
    ParserErrVarStruct
    ParserErrInterfaceMethodMustUseMtd
    ParserErrMeAlreadyDeclared
    ParserErrExplicitReceiver
    ParserErrStackedAttributes
    ParserErrFwdParamOnly
    ParserErrFwdOutside
    ParserErrMtdMissingCapture
    ParserErrInvalidCompiler
    ParserErrStaticControl
    ParserErrMisplacedGlobal
    ParserErrGroupedParameterDefault
    ParserErrEmptyVarDecl
    ParserErrRawNeedsString
    ParserErrCodeNeedsBody
    ParserErrInjectInstructionDone
    ParserErrInjectInvalidInstruction
    ParserErrDuplicateModifier
    ParserErrDuplicateStorageModifier
    ParserErrNestedMemberAccess
    ParserErrReadonlyOutsideAggregate
    ParserErrReadonlyBeforeAccess
    ParserErrDuplicateTypeQualifier
    ParserErrNullableSuffix
    ParserErrConstBeforeConstructor
    ParserErrExpectedTypeOrSymbol
    ParserErrTooManyArguments
    ParserErrTooFewArguments
    ParserErrEmptyCase
    ParserErrSwitchExpectedCase
    ParserErrSwitchMissingCase
    ParserErrGuardedSwitchDefault
    ParserErrTuplePatternComma
    ParserErrNamedPatternField
    ParserErrMixedDestructuring
    ParserErrDestructureNeedsWord
    ParserErrDestructureNeedsPattern
    ParserErrBareScope
    ParserErrNestingTooDeep
    ParserErrChainTooLong
    ParserErrNestedForwards
    ParserErrCatchElse
    ParserErrCatchAsOwner
    ParserErrSwagErrRemoved
    ParserErrDiscardListNotVariable
    ParserErrSimdExpectedArray
    ParserErrKeywordCastAsName
    ParserErrCastRequiresTarget
    ParserNoteReservedIdentifier
    ParserNoteOtherDef
    ParserNoteOpening
    ParserNoteUnclosedCandidate
    ParserNoteInsertMissingClosing
    ParserNoteControlledStatement
    ParserNoteNoMatchingOpening
    ParserNoteNextStatement
    ParserNoteListStartsHere
    ParserNoteBlockStartsHere
    ParserNoteSwitchBodyStartsHere
    ParserNoteNextSwitchSectionStartsHere
    ParserNoteSwitchSectionEndsHere
    ParserNoteSwitchBodyEndsHere
    ParserHelpEmptyArrayDim
    ParserNoteUnnamedNotAName
    ParserHelpUnnamedNotAName
    ParserNoteQuestionNotABinding
    ParserHelpQuestionNotABinding
    ParserNoteConstMovesHere
    ParserNoteConstOperandEndsHere
    ParserNoteMaybeGoesHere
    ParserNoteMaybeParens
    SemaErrNotnullAlreadyProven
    SemaErrExprNotConst
    SemaErrExpectedTypeFam
    SemaErrOptionalAccessNotNullable
    SemaErrOptionalAccessResultType
    SemaErrInvalidRangeType
    SemaErrCannotCast
    SemaErrCastUnrelatedStructs
    SemaErrStructCastFieldCount
    SemaErrStructCastDuplicateField
    SemaErrBareNameMisplaced
    SemaErrStructCastFieldAccess
    SemaErrStructCastMissingFieldNoDefault
    SemaErrArrayCastTooManyValues
    SemaErrCannotCastPointerNarrowing
    SemaErrCannotCastConst
    SemaErrCompilerAssert
    SemaErrCannotComputeAutoScope
    SemaErrWithNeedsAPlace
    SemaErrWithScopeSubject
    SemaErrAutoScopeMissingEnumValue
    SemaErrMissingStructMember
    SemaErrNumberTooBig
    SemaErrLiteralOverflow
    SemaErrNegateUnsigned
    SemaErrSignedUnsigned
    SemaErrUnaryOperandType
    SemaErrDerefOperandType
    SemaErrBinaryOperandType
    SemaErrConditionalBindingRequiresWhere
    SemaErrConditionalBranchTypes
    SemaErrCompareOperandType
    SemaErrConstMissingInit
    SemaErrLetMissingInit
    SemaErrTypeRequiresInit
    SemaErrRecordNeedsFieldName
    SemaErrDecompositionKind
    SemaErrDecompositionNotStruct
    SemaErrDecompositionTooManyNames
    SemaErrDecompositionNotEnoughNames
    SemaErrDecompositionUnknownField
    SemaErrForeachTooManyNames
    SemaErrTypeNotVisitable
    SemaErrUnknownSymbol
    SemaErrModifierOnlyInteger
    SemaErrModifierUnsupported
    SemaErrBitCastSize
    SemaErrSimdElementType
    SemaErrSimdShape
    SemaErrSimdLaneCount
    SemaErrSimdLaneRepeated
    SemaErrSimdOperator
    SemaErrForeignSimdType
    SemaErrBitCastInvalidType
    SemaErrInvalidEnumType
    SemaErrInvalidEnumFlagsType
    SemaErrAlreadyDefined
    SemaErrGhosting
    SemaErrAmbiguousLentMember
    SemaErrAmbiguousLentName
    SemaErrAmbiguousOuterCall
    SemaErrAmbiguousSymbol
    SemaErrEmptyEnum
    SemaErrExtensibleEnumNeedsClosedValues
    SemaErrFailedNameof
    SemaErrBadTypeQualifier
    SemaErrNotType
    SemaErrNotValueExpr
    SemaErrArrayDimNotInt
    SemaErrArrayDimEnumNotDense
    SemaErrArrayNumDims
    SemaErrIndexNestedOneBracket
    SemaErrArrayDimZero
    SemaErrArrayDimNegative
    SemaErrBadArrayElementType
    SemaErrBadSliceElementType
    SemaErrInvalidOpEnum
    SemaErrInvalidSizeof
    SemaErrInvalidAlignof
    SemaErrInvalidCountofType
    SemaErrCountNegative
    SemaErrStructCircularReference
    SemaErrCyclicDependency
    SemaErrParameterDefaultValueNotLast
    SemaErrUnnamedParameter
    SemaErrVariadicNotLast
    SemaErrNamedArgumentUnknown
    SemaErrNamedArgumentDuplicate
    SemaErrPointerArithmeticValuePtr
    SemaErrPointerArithmeticVoidPtr
    SemaErrTakeAddressConstant
    SemaErrTakeAddressNotLvalue
    SemaErrAssignNotLvalue
    SemaErrAssignToConst
    SemaErrAssignToLet
    SemaErrAssignToTemporary
    SemaErrFieldPrivate
    SemaErrMethodPrivate
    SemaErrFieldInternal
    SemaErrUnknownPublicMember
    SemaErrUsingModuleNamespace
    SemaErrTypeNotIndexable
    SemaErrIndexNotInt
    SemaErrIndexEnumMismatch
    SemaErrIndexNegative
    SemaErrIndexOutOfRange
    SemaErrRangeInvalidBounds
    SemaErrMethodOutsideImpl
    SemaErrControlFlowLeavesDefer
    SemaErrBreakLeavesParallelFor
    SemaErrReturnLeavesParallelFor
    SemaErrBreakOutsideBreakable
    SemaErrBreakTargetsScope
    SemaErrContinueOutsideBreakable
    SemaErrContinueNotInLoop
    SemaErrContinueInScope
    SemaErrOrelseNotNullableType
    SemaErrOrelseExitOutsideBody
    SemaErrFormatSignature
    SemaErrFormatIndex
    SemaErrFormatMissingArgument
    SemaErrFormatUnusedArgument
    SemaErrUnknownScopeName
    SemaErrTaggedUnionTagNotEnum
    SemaErrTaggedUnionTagFlags
    SemaErrTaggedUnionTagNotInteger
    SemaErrTaggedCaseOutsideTaggedUnion
    SemaErrTaggedCaseOneMember
    SemaErrTaggedCaseNotConst
    SemaErrTaggedCaseDuplicate
    SemaErrTaggedMemberWithoutCase
    SemaErrTaggedPayloadUnproven
    SemaErrTaggedCaseAlreadyProven
    SemaErrTaggedCaseNoPayload
    SemaErrTaggedCaseNeedsPayload
    SemaErrTaggedUnionLiteral
    SemaErrTaggedConstantCase
    SemaErrTaggedIsSubject
    SemaErrTaggedCaseScalarPayload
    SemaErrSwitchInvalidType
    SemaErrSwitchCaseNotConst
    SemaErrSwitchCaseDuplicate
    SemaErrSwitchDynamicCase
    SemaErrSwitchMultipleDefault
    SemaErrSwitchCompleteEnumNotExhaustive
    SemaErrSwitchExtensibleNeedsDefault
    SemaErrSwitchCompleteHasDefault
    SemaErrFallthroughOutsideSwitchCase
    SemaErrFallthroughNotLastStmt
    SemaErrFallthroughInLastCase
    SemaErrReturnValueInVoid
    SemaErrReturnValueInRunBlock
    SemaErrDefinedByCondition
    SemaErrRunSharedVariable
    SemaErrReturnMissingValue
    SemaErrReturnValueMustBeUsed
    SemaErrUnusedVariable
    SemaErrUnusedParameter
    SemaErrMissingReturn
    SemaErrImplNotStruct
    SemaErrTooManyArguments
    SemaErrTooFewArguments
    SemaErrNoReceiver
    SemaErrNotCallable
    SemaErrNoOverloadMatch
    SemaErrEmptyArrayLiteral
    SemaErrNullableMemberAccess
    SemaErrNullableDeref
    SemaErrNullableIndex
    SemaErrNullableCall
    SemaErrBoolTestNotNullable
    SemaErrBoolTestNotNullableEmptiness
    SemaErrBoolTestNotNullableAbsence
    SafetyErrDivisionZero
    SafetyErrIntegerOverflow
    SafetyErrNegativeShift
    SafetyErrLargeShift
    SafetyErrInvalidArgument
    SafetyErrRuntime
    SanityErrDivisionZero
    SanityErrOutOfBounds
    SanityErrIntegerOverflow
    SanityErrInvalidArgument
    SanityErrNullDeref
    SanityErrNullCall
    SanityErrUseAfterMove
    SanityErrWriteAfterMove
    SanityErrBorrowEscape
    SanityErrBorrowOwningCast
    SanityErrBorrowScopeEscape
    SanityErrBorrowTemporary
    SanityErrBorrowMaterialized
    SanityErrContextEscape
    SanityErrUseAfterFree
    SanityWarnPossibleUseAfterFree
    SanityErrDoubleFree
    SanityErrReturnReleased
    SanityErrFreeBorrowed
    SanityErrFreeGlobal
    SanityErrBorrowInvalidated
    SanityErrCollectionMutated
    SanityNotePointerReleasedHere
    SemaNoteBorrowSourceDeclaredHere
    SemaNoteBorrowTemporaryHere
    SemaNoteBorrowDestinationDeclaredHere
    SanityNoteMoveOrigin
    SemaNoteBorrowTakenHere
    SemaNoteBorrowPropagatedThrough
    SemaNoteBorrowReadHere
    SemaNoteIterationSourceHere
    SemaErrAssertFailed
    SemaErrAssertionEffect
    SemaErrCheckFailed
    SemaNoteSignedUnsigned
    SemaNoteCastExplicit
    SemaNoteOtherDefinition
    SemaNoteDeclaredByCondition
    SemaNoteOtherRun
    SemaNotePreviousCaseValue
    SemaNotePreviousDefaultCase
    SemaNoteSwitchMissContinues
    SemaNoteSwitchMissingEnumValue
    SemaNoteCyclicInferredReturn
    SemaNoteConstantDeclaredHere
    SemaNoteLetVariableDeclaredHere
    SemaNoteFunctionDeclaredHere
    SemaNoteFunctionReturnTypeDeclaredHere
    SemaNoteOperandHasType
    SemaNotePointerOperandHasType
    SemaNoteZeroDivisorHere
    SemaNoteNegativeShiftAmountHere
    SemaNoteLargeShiftAmountHere
    SemaNoteOverloadCandidateFailed
    SemaNoteParameterDeclaredHere
    SemaErrNotSupported
    SemaErrParallelGpu
    SemaErrShaderRefused
    SemaErrShaderNotNamed
    SemaErrShaderAttributeMoved
    SemaErrShaderPushType
    SemaErrShaderStage
    SemaErrShaderLink
    SemaErrFunctionNotCalled
    SemaErrDefiniteInitFieldUse
    SemaErrDefiniteInitUse
    SemaErrAttributeUsage
    SemaErrInvalidOffsetof
    SemaErrUsingNotScope
    SemaErrUsingMemberType
    SemaErrCatchAsNamesVariable
    SemaErrCatchFallbackWithoutResult
    SemaErrCatchHandlerNeedsExit
    SemaErrCatchOwnerNotErrorVariable
    SemaErrCatchValueNeedsFallback
    SemaErrDeferFailConflict
    SemaErrErrorMgmtOperandNotFallible
    SemaErrFailOutsideFallibleContext
    SemaErrFallibleCallRequiresHandler
    SemaErrFallibleCastRequiresHandler
    SemaErrPropagateNeedsFail
    SemaErrTryOutsideFallibleContext
    SemaErrCompilerError
    SemaErrCompilerPanic
    SemaErrConstantStorageNotStatic
    SemaNoteNotConstant
    SemaWarnUnreachableCode
    SemaWarnAssertInTest
    SemaWarnRedundantTry
    SemaWarnCompilerWarning
    SemaNoteFlowStopsHere
    SemaErrFunctionWhereFailed
    SemaErrFunctionWhereNotBool
    SemaErrFunctionWhereNotConst
    SemaErrFunctionConditionUse
    SemaErrGenericFunctionInstantiationFailed
    SemaErrGenericParameterNotDeduced
    SemaErrGenericStructMissingArg
    SemaErrGenericStructNeedsArgs
    SemaErrGenericStructTooManyArgs
    SemaErrGenericStructWhereFailed
    SemaErrGenericStructWhereNotBool
    SemaErrGenericStructWhereNotConst
    SemaErrClausePlace
    SemaErrClauseLevel
    SemaErrClauseEffect
    SemaErrClauseConstReceiver
    SemaErrClauseApart
    SemaErrGroupUse
    SemaErrGroupClause
    SemaErrGroupShape
    SemaErrGroupCircle
    SemaErrGenericTypeDeductionConflict
    SemaErrGenericValueDeductionConflict
    SemaNoteGenericContext
    SemaNoteGenericInstantiatedWith
    SemaNoteGenericPreviousDeduction
    SemaNotePreviousNamedArgument
    SemaNoteGenericRequestedHere
    SemaNoteGenericWhereDeclaredHere
    SemaErrCannotCopyNocopy
    SemaErrCannotCopySignal
    SemaErrCannotCopyOwning
    SemaErrDefiniteInitDrop
    SemaErrFwdNotCopyable
    SemaErrMoveArgNotCopyable
    SemaErrMoveArgParamNotMove
    SemaErrMoveSourceNoDefault
    SemaErrRelocateModifierConflict
    SemaErrSpecOpSignature
    SemaNoteExpectedSignature
    SemaErrMoveRefTypeContext
    SemaErrSpecOpOutsideImpl
    SemaErrFieldReadonly
    SemaErrInterfaceMethodNotImplemented
    SemaErrImplMethodNotInInterface
    SemaErrImplMethodSignatureMismatch
    SemaNoteInterfaceMethodDeclaredHere
    SemaErrInterfaceAlreadyImplemented
    SemaErrImplOutsideModules
    SemaNoteOtherImplementation
    SemaErrImplNotInterface
    SemaErrMethodImplOutsideInterface
    SemaErrSpecOpInImplFor
    SemaErrInterfaceBaseNotStruct
    SemaErrInterfaceBaseNotEmbedded
    SemaErrCannotCastToInterface
    SemaErrAttributeInlineMacroMixinConflict
    SemaErrAttributeInlineNoinlineConflict
    SemaErrArgumentNeedsName
    SemaErrBlockAfterCallNotCode
    SemaErrCodeTypeRestricted
    SemaErrInjectBindingUnknown
    SemaErrMoveArgMacro
    SemaErrMoveArgMacroValue
    SemaErrTooManyAliases
    SemaErrInjectRequiresCode
    SemaErrLocalFunctionExpansionParameter
    SemaErrLocalFunctionOuterScopeVariable
    SemaErrClosureCaptureDuplicate
    SemaErrClosureCaptureInvalid
    SemaErrClosureCaptureLifecycle
    SemaErrClosureCaptureLetByRef
    SemaErrClosureCaptureMissing
    SemaErrClosureCaptureMoveParallel
    SemaErrClosureCaptureNocopy
    SemaErrClosureCaptureTooLarge
    SemaErrClosureCaptureVarByRef
    SemaErrReductionInvalid
    SemaErrReductionRead
    SemaErrAssignToCapture
    SemaErrCaptureReceiver
    SemaErrCaptureByRef
    SemaErrUnusedCapture
    SemaErrInstanceFieldNeedsReceiver
    SemaErrLambdaParameterCount
    SemaErrLambdaParameterTypeNotInferred
    SemaNotePreviousCapture
    SemaNoteCaptureSourceDeclaredHere
    SemaNoteCaptureDeclaredHere
    SemaNoteCaptureReadOnly
    SemaNoteExpansionInvokedHere
    SemaErrAttributePropagateMacroMixinConflict
    SemaErrForeignCannotHaveBody
    SemaErrForeignInvalidCallconv
    SemaErrForeignNeedsModule
    SemaErrCallingConventionInvalidCallconv
    SemaErrNoreturnReachesEnd
    SemaErrNoreturnReturn
    SemaErrNoreturnReturnType
    SemaNoteFunctionContinues
    SemaNoteLoopBreakContinues
    SemaNoteConditionFalseContinues
    SemaNoteConditionTrueContinues
    SemaNoteBindingMissContinues
    SemaNoteBindingMatchContinues
    SemaNoteSwitchCaseContinues
    SemaNoteLoopFinishesContinues
    SemaErrRangeEmptyOpSlice
    SemaErrSpecOpUnknown
    SemaNoteSpecOpReserved
    SemaErrCallerLocationDefaultOnly
    SemaErrInvalidLocation
    SemaErrBoolTestLateSlot
    SemaErrLateNotField
    SemaErrTlsNotGlobal
    SemaErrGroupSharedInit
    SemaErrTlsGlobalWithDrop
    SemaErrLateWithInitializer
    SemaErrLateBadType
    SemaErrLateReadNeverSet
    SemaErrNotAttribute
    SemaErrAttributeRepeated
    SemaErrInvalidAttributeParameterType
    SemaErrOwnsNeedsPointer
    SemaErrOwnsNeedsDrop
    SemaErrOwnsNeedsRelease
    SemaErrViewNeedsReference
    SemaErrUpNeedsMaybePointer
    SemaErrTrustedNeedsReason
    SemaErrNeedsTrustPlace
    SemaErrOperatorAttributeInvalidOperator
    SemaErrOperatorGenerationDuplicate
    SemaErrOperatorGenerationFieldUnsupported
    SemaNoteAttributeDeclaredUsage
    SemaErrStaticSwitchCaseDuplicate
    SemaErrStaticSwitchMultipleDefault
    SemaErrMissingEnumValue
    SemaErrDowncastDynamic
    SemaErrDynamicLayout
    SemaErrSwitchBindingHasExpr
    SemaErrErasedParamBoundNotStruct
    SemaErrErasedParamForged
    SemaErrErasedParamInStruct
    SemaErrErasedParamNotBound
    SemaErrErasedParamNotStruct
    SemaErrSwitchCaseEnumValueRequiresDot
    SemaErrStructCastFieldType
    SemaErrArrayCastDimMismatch
    SemaErrArrayCastExpectedAggregateConstant
    SemaErrArrayCastNumDims
    SemaErrArrayCastRequiresConstFolding
    SemaErrAutoScopeMissingStructMember
    SemaErrAutoScopeNotInnermost
    SemaErrAutoScopeCompetingMember
    SemaErrIndexTooLarge
    SemaErrLiteralSuffixNeedsType
    SemaErrMemberNeedsDeref
    SemaNoteAutoScopeHint
    SemaErrBadStorageType
    SemaErrBadVariadicElementType
    SemaErrDecompositionDuplicateField
    SemaErrFlagEnumPower2
    SemaErrModuleSetupOnlyDirective
    SemaErrReadonlyOnPrivate
    SemaErrReservedSwagNs
    SemaErrReturntypeOutsideFunction
    SemaErrReturntypeUnknownReturnType
    SemaErrRunExprVoid
    SemaErrDynamicCastModifier
    SemaErrInvalidMkanyPtr
    SemaErrInvalidType
    SemaErrLiteralTooBig
    SemaErrNotnullOperandFunction
    SemaErrNullableLocalContract
    SemaErrNullableReturnContract
    SemaErrRecordDuplicateField
    SemaErrRuntimeUsesCompilerOnlySymbol
    SemaNoteCompilerOnlySymbol
    SemaNoteOverloadCandidateTooManyArguments
    SemaNoteOverloadCandidateTooFewArguments
    SemaNoteOverloadCandidateArgumentType
    SemaNoteTooManyOverloads
    SemaNoteCouldBe
    SemaNoteAvailableEnumValues
    SemaNoteAvailableStructFields
    SemaNoteRequiredStructFieldDeclaredHere
    SemaNoteAvailableNamedArguments
    SemaNoteCallHasNoNamedArguments
    SemaHelpMissingSpecOp
    SemaErrCstStructMemberType
    SemaErrSymbolPrivate
    SemaNotePrivateSymbolDeclaredHere
    SemaErrCannotInferAggregateFieldType
    SemaNotePreviousStructFieldInitializer
    SemaNoteTemporaryCopyHere
    SemaNoteExpressionNotAddressable
    SemaNoteEnclosingScopeHere
    SemaNoteEnumUnderlyingCast
    SemaNoteSwitchMissingEnumValueHere
    SemaNoteAssignmentTargetHere
    SemaHelpDereferencePointerOperand
    SemaNoteUnsignedSigned
    SemaNoteCyclicDependencyLink
    StrictErrEndedView
    StrictErrMovedValue
    StrictErrEscapingView
    StrictErrMissingClause
    StrictErrUnsaidEffect
    StrictErrWrongResult
    StrictErrSharedArgument
    StrictErrSharedCapture
    StrictErrStoredCapture
    StrictErrUnmarkedPointer
    StrictErrSealedView
    StrictErrUpOutsideChildren
    StrictErrFunctionTooLarge
    StrictErrPossibleCircle
    StrictErrUnguardedStorage
    StrictErrLockOrder
    StrictErrUnboundedWait
    StrictErrEffect
    StrictErrUntrustedOperation
    StrictErrUnprovenCondition
    StrictErrEqualsCondition
    StrictErrLentStorage
    StrictErrNotSendable
    StrictErrSharedWrite
    StrictErrStaleValue
    StrictErrOneValue
    ParserErrEmptyMembership
    SemaErrMembershipSubject
    SemaErrMembershipItemNotConst
}

// Holds the English text of one message.
internal struct DiagnosticTemplate
{
    id:       DiagnosticId           // Message this text belongs to
    name:     string                 // Stable textual name
    severity: DiagnosticSeverity     // How much it matters
    text:     string                 // Text, with `{name}` placeholders
}

// Lists the templates of one message from the most to the least specific.
internal const DiagnosticTemplates: [?] DiagnosticTemplate = [
    {.LexErrNotUtf8,                               "lex_err_not_utf8",                                  .Error,   "source file is not valid UTF-8; [help] save the file using UTF-8 encoding"},
    {.LexErrUnclosedNestedComment,                 "lex_err_unclosed_nested_comment",                     .Error,   "block comment needs another '*/' because this '/*' opens a nested comment; [help] close the outer comment, or separate '/' and '*' if they are comment text"},
    {.LexErrUnclosedComment,                       "lex_err_unclosed_comment",                          .Error,   "unclosed block comment; [help] add '*/' to close it before the end of the file"},
    {.LexErrStringEol,                             "lex_err_string_eol",                                .Error,   "newline inside a single-line string literal; [help] close the string with '\"' on the same line, or use a multi-line string '\"\"\" ... \"\"\"'"},
    {.LexErrUnclosedString,                        "lex_err_unclosed_string",                           .Error,   "unclosed string literal; [help] add the closing quote"},
    {.LexErrStringOpenLine,                        "lex_err_string_open_line",                          .Error,   "text follows the opening '\"\"\"' of a multi-line string; [help] start the text on the next line"},
    {.LexErrStringCloseLine,                       "lex_err_string_close_line",                         .Error,   "text precedes the closing '\"\"\"' of a multi-line string; [help] move the closing quotes to their own line"},
    {.LexErrStringIndent,                          "lex_err_string_indent",                             .Error,   "line does not start with the indentation of the closing '\"\"\"'; [help] indent the line, or move the closing quotes left"},
    {.LexErrConsecutiveNumSep,                     "lex_err_consecutive_num_sep",                       .Error,   "consecutive '_' separators in numeric literal; [help] use at most one '_' between digits"},
    {.LexErrLeadingNumSep,                         "lex_err_leading_num_sep",                           .Error,   "leading '_' before the exponent digits; [help] place '_' only between digits"},
    {.LexErrLeadingZero,                            "lex_err_leading_zero",                             .Error,   "decimal literal has redundant leading zeros; [help] remove the leading zeros"},
    {.LexErrNumberMarkerCase,                      "lex_err_number_marker_case",                       .Error,   "numeric literal marker '{tok}' needs lowercase; [help] write '{value}'"},
    {.LexErrTrailingNumSep,                        "lex_err_trailing_num_sep",                          .Error,   "trailing '_' in numeric literal; [help] remove it, or place it between two digits"},
    {.LexErrMissingHexDigit,                       "lex_err_missing_hex_digit",                         .Error,   "hexadecimal literal '0x' has no digits; [help] add at least one digit in 0-9, a-f, or A-F"},
    {.LexErrMissingBinDigit,                       "lex_err_missing_bin_digit",                         .Error,   "binary literal '0b' has no digits; [help] add at least one binary digit (0 or 1)"},
    {.LexErrMissingExponent,                       "lex_err_missing_exponent",                          .Error,   "exponent has no digits; [help] write the exponent as 'e' followed by an optional sign and one or more digits, as in '1e10' or '2.5e-3'"},
    {.LexErrInvalidBinDigit,                       "lex_err_invalid_bin_digit",                         .Error,   "digit '{tok}' does not belong in a binary literal; [help] use only '0' or '1'"},
    {.LexErrInvalidEscape,                         "lex_err_invalid_escape",                            .Error,   "escape sequence '{tok}' is not recognized; [help] use '{value}' instead"},
    {.LexErrInvalidEscape,                         "lex_err_invalid_escape",                            .Error,   "escape sequence '{tok}' is not recognized; [help] after a backslash, use one of: 0 a b f n r t v x u U or the literal characters backslash, single-quote, or double-quote"},
    {.LexErrEmptyChar,                             "lex_err_empty_char",                                .Error,   "empty character literal; [help] write exactly one character or escape between the quotes, e.g. 'a' or '\\n'"},
    {.LexErrUnclosedChar,                          "lex_err_unclosed_char",                             .Error,   "unclosed character literal; [help] add the closing quote"},
    {.LexErrInvalidHexDigit,                       "lex_err_invalid_hex_digit",                         .Error,   "digit '{tok}' does not belong in a hexadecimal literal; [help] use 0-9, a-f, or A-F"},
    {.LexErrIncompleteHexEscape,                   "lex_err_incomplete_hex_escape",                     .Error,   "incomplete hexadecimal escape '{tok}'; [help] '\\x' takes 2 digits, '\\u' takes 4, '\\U' takes 8 (expected {value})"},
    {.LexErrEmptyHexEscape,                        "lex_err_empty_hex_escape",                          .Error,   "empty hexadecimal escape '{tok}'; [help] add the expected hex digits after '\\x', '\\u', or '\\U'"},
    {.LexErrNonAsciiStringEscape,                  "lex_err_non_ascii_string_escape",                   .Error,   "string escape '{tok}' is outside ASCII; [help] use '{value}' for Unicode text, or a 'u8' array for bytes"},
    {.LexErrTooManyCharChar,                       "lex_err_too_many_char_char",                        .Error,   "character literal contains {value} characters; [help] use a string literal \"...\" for multiple characters"},
    {.LexErrTooManyCharChar,                       "lex_err_too_many_char_char",                        .Error,   "character literal contains more than one character; [help] use a string literal \"...\" for multiple characters"},
    {.LexErrInvalidNumberSuffix,                   "lex_err_invalid_number_suffix",                     .Error,   "identifier '{tok}' is attached to a numeric literal; [help] separate it with a space, or write a literal suffix after '_' as in '10_u32'"},
    {.LexErrInvalidChar,                           "lex_err_invalid_char",                              .Error,   "character U+{value} is not allowed in source code; [help] remove this character, or enclose it in a comment or literal"},
    {.LexErrReservedIdentifier,                    "lex_err_reserved_identifier",                       .Error,   "identifier '{tok}' is reserved; [help] rename it without the '__' prefix, which belongs to compiler and runtime internals"},
    {.ParserErrClauseNeedsWord,                    "parser_err_clause_needs_word",                      .Error,   "clause needs the word '{value}' here"},
    {.ParserErrTerminalBang,                       "parser_err_terminal_bang",                          .Error,   "postfix '!' needs a member access, index, or call; [help] write 'unwrap <expression>' to extract a value"},
    {.ParserErrLineStartOperator,                  "parser_err_line_start_operator",                    .Error,   "'{tok}' at the start of a line is a binary operator that continues the line above; [help] put a blank after it if that is meant"},
    {.ParserErrIndentedMember,                     "parser_err_indented_member",                        .Error,   "'.{value}' starts a new statement on a member of the receiver, but its indentation continues the line above; [help] end the line above with '.', or align this line with it"},
    {.ParserErrUnexpectedToken,                    "parser_err_unexpected_token",                       .Error,   "closing {tok-fam} '{tok}' has no matching '{expect-tok}'; [help] remove it, or add that opener before it"},
    {.ParserErrUnexpectedToken,                    "parser_err_unexpected_token",                       .Error,   "{tok-fam} '{tok}' does not belong {because}"},
    {.ParserErrUnexpectedToken,                    "parser_err_unexpected_token",                       .Error,   "{tok-fam} '{tok}' does not belong here"},
    {.ParserErrReturnValueBeforeClosing,           "parser_err_return_value_before_closing",            .Error,   "'return' needs a value before '}' on the same line; [help] put '}' on the next line for a bare return"},
    {.ParserErrExpectedToken,                      "parser_err_expected_token",                         .Error,   "expected '{expect-tok}' {because}; found {tok-fam} '{tok}'"},
    {.ParserErrExpectedToken,                      "parser_err_expected_token",                         .Error,   "expected '{expect-tok}'; found {tok-fam} '{tok}'"},
    {.ParserErrExpectedTokenFam,                   "parser_err_expected_token_fam",                     .Error,   "expected {expect-a-tok-fam} {because}; found {tok-fam} '{tok}'"},
    {.ParserErrExpectedTokenFam,                   "parser_err_expected_token_fam",                     .Error,   "expected {expect-a-tok-fam}; found {tok-fam} '{tok}'"},
    {.ParserErrExpectedTokenBefore,                "parser_err_expected_token_before",                  .Error,   "expected '{expect-tok}' {because} before '{tok}'; found {tok-fam} '{tok}'"},
    {.ParserErrExpectedTokenBefore,                "parser_err_expected_token_before",                  .Error,   "expected '{expect-tok}' {because} before {tok-fam}"},
    {.ParserErrExpectedTokenBefore,                "parser_err_expected_token_before",                  .Error,   "expected '{expect-tok}' before '{tok}'; found {tok-fam} '{tok}'"},
    {.ParserErrExpectedTokenBefore,                "parser_err_expected_token_before",                  .Error,   "expected '{expect-tok}' before {tok-fam}"},
    {.ParserErrExpectedTokenFamBefore,             "parser_err_expected_token_fam_before",              .Error,   "expected {expect-a-tok-fam} {because} before '{tok}'; found {tok-fam} '{tok}'"},
    {.ParserErrExpectedTokenFamBefore,             "parser_err_expected_token_fam_before",              .Error,   "expected {expect-a-tok-fam} {because} before {tok-fam}"},
    {.ParserErrExpectedTokenFamBefore,             "parser_err_expected_token_fam_before",              .Error,   "expected {expect-a-tok-fam} before '{tok}'; found {tok-fam} '{tok}'"},
    {.ParserErrExpectedTokenFamBefore,             "parser_err_expected_token_fam_before",              .Error,   "expected {expect-a-tok-fam} before {tok-fam}"},
    {.ParserErrExpectedClosing,                    "parser_err_expected_closing",                       .Error,   "expected closing '{expect-tok}'; [help] add '{expect-tok}' to complete this construct"},
    {.ParserErrExpectedClosingBefore,              "parser_err_expected_closing_before",                .Error,   "expected closing '{expect-tok}' before {tok-fam} '{tok}'; [help] insert '{expect-tok}' to close the current construct"},
    {.ParserErrInvalidType,                        "parser_err_invalid_type",                           .Error,   "expected a type {because}; found {tok-fam} '{tok}'; [help] types can start with a builtin type, identifier or qualified name, pointer, array, 'func', 'mtd', 'struct', or 'union'"},
    {.ParserErrInvalidType,                        "parser_err_invalid_type",                           .Error,   "expected a type here; found {tok-fam} '{tok}'; [help] types can start with a builtin type, identifier or qualified name, pointer, array, 'func', 'mtd', 'struct', or 'union'"},
    {.ParserErrAnonymousStructNeedsKeyword,       "parser_err_anonymous_struct_needs_keyword",       .Error,   "an anonymous struct type starts with 'struct'; [help] write 'struct { ... }' for the type"},
    {.ParserErrExpectedArrayDim,                   "parser_err_expected_array_dim",                     .Error,   "expected an array dimension or array specifier inside '[]'"},
    {.ParserErrExpectedSepStmt,                    "parser_err_expected_sep_stmt",                      .Error,   "a statement needs a line break before the next statement"},
    {.ParserErrEmptyLiteralSuffix,                 "parser_err_empty_literal_suffix",                   .Error,   "empty literal suffix after '_'; [help] remove the '_', or add a suffix such as 's32', 'u64', 'f64', 'bool', or 'rune'"},
    {.ParserErrInvalidLiteralSuffix,               "parser_err_invalid_literal_suffix",                 .Error,   "literal suffix '{tok}' is not supported; [help] use a scalar numeric type, 'bool', or 'rune'"},
    {.ParserErrCstyleLogicalOp,                    "parser_err_cstyle_logical_op",                      .Error,   "C-style boolean operator '{tok}' is not part of Swag; [help] use '{value}' instead"},
    {.ParserErrCstyleLogicalOp,                    "parser_err_cstyle_logical_op",                      .Error,   "C-style boolean operator '{tok}' is not part of Swag; [help] use 'and', 'or', or 'not' instead"},
    {.ParserErrNotBeforeOperator,                  "parser_err_not_before_operator",                    .Error,   "'not' applies before '{sym}', not to its result; [help] write '({value})' to keep this reading, or 'not (...)' to negate the result of '{sym}'"},
    {.ParserErrOrElseBeforeOperator,               "parser_err_orelse_before_operator",                 .Error,   "'orelse' takes '{value}' as its fallback; [help] write '({value})' to keep this reading, or parenthesize 'orelse' with its left operand"},
    {.ParserErrEmptyMembership,                    "parser_err_empty_membership",                      .Error,   "membership test needs a value or range inside the parentheses"},
    {.ParserErrChainedComparison,                  "parser_err_chained_comparison",                     .Error,   "'{sym}' compares the result of another comparison; [help] write '({value})' to keep this reading, or join two comparisons with 'and'"},
    {.ParserErrMixedBitArithmetic,                 "parser_err_mixed_bit_arithmetic",                   .Error,   "'{sym}' mixes with arithmetic without parentheses; [help] write '({value})' to keep this reading, or parenthesize the operands of '{sym}'"},
    {.ParserErrPrefixAmpersand,                    "parser_err_prefix_ampersand",                       .Error,   "'&' is the bitwise AND operator and takes no address; [help] write 'ref <operand>' to take an address"},
    {.ParserErrPostfixDeref,                       "parser_err_postfix_deref",                          .Error,   "'[]' after an expression is not a dereference; [help] write 'deref <operand>' to read or write the pointed value"},
    {.ParserErrUnnamedRead,                        "parser_err_unnamed_read",                           .Error,   "'_' is the unnamed binding and holds no value; [help] give the binding a name to read it"},
    {.ParserErrForMissingBinding,                  "parser_err_for_missing_binding",                   .Error,   "an iteration needs a binding before 'in'; [help] write 'for _ in' when the body does not use a binding"},
    {.ParserErrForRangeMissingLowerBound,          "parser_err_for_range_missing_lower_bound",          .Error,   "range in 'for' is missing its lower bound; [help] write '0 to ...' or '0 until ...'"},
    {.ParserErrParallelRangeOr,                     "parser_err_parallel_range_or",                        .Error,   "bitwise OR after a capture initializer needs an explicit range; [help] parenthesize the OR in the capture or the range, or write '_ in' before a range that uses OR"},
    {.ParserErrHashIfSpelling,                     "parser_err_hash_if_spelling",                         .Error,   "'#if' does not start a compile-time branch; [help] write '#static if'"},
    {.ParserErrAngleGeneric,                       "parser_err_angle_generic",                            .Error,   "generic arguments need '!{...}'; [help] write 'Name!{Type}'"},
    {.ParserErrInfixCastSpelling,                  "parser_err_infix_cast_spelling",                      .Error,   "'as' does not convert an expression; [help] write 'cast(Type, value)'"},
    {.ParserErrPostfixUpdate,                      "parser_err_postfix_update",                           .Error,   "postfix updates need an assignment; [help] write '{value}' after the destination"},
    {.ParserErrMemberSemicolon,                   "parser_err_member_semicolon",                       .Error,   "declarations in this body need a comma or a line break; [help] replace ';' with ',' or put each declaration on its own line"},
    {.ParserErrStatementSemicolon,                "parser_err_statement_semicolon",                    .Error,   "';' can only be used in a C-style 'for' header; [help] move the next statement to a new line or remove the trailing ';'"},
    {.ParserErrStorageBeforeAccess,              "parser_err_storage_before_access",                .Error,   "access modifier '{tok}' comes after a storage modifier; [help] put the access modifier first"},
    {.ParserErrConstraintIntroducer,              "parser_err_constraint_introducer",                .Error,   "'where' introduces a signature clause; [help] write 'when' before a declaration constraint"},
    {.ParserErrCaseBrace,                          "parser_err_case_brace",                               .Error,   "a switch label needs ':' before its body; [help] write ': scope { ... }' to keep the block"},
    {.ParserErrMultipleInitializers,               "parser_err_multiple_initializers",                    .Error,   "a declaration with grouped names needs one initializer; [help] declare the variables separately, or write 'var (a, b) = (first, second)'"},
    {.ParserErrElifSpelling,                       "parser_err_elif_spelling",                            .Error,   "'elif' does not continue an 'if' statement; [help] write 'else if'"},
    {.ParserErrConstParameter,                     "parser_err_const_parameter",                          .Error,   "'const' cannot precede a parameter name; [help] write 'name: Type' and qualify the type where needed"},
    {.ParserErrRangeSpelling,                      "parser_err_range_spelling",                          .Error,   "a range needs 'to' or 'until' between its bounds; [help] write 'to' to include the last value, or 'until' to exclude it"},
    {.ParserErrReturnTypeNeedsArrow,                "parser_err_return_type_needs_arrow",                .Error,   "a return type needs '->' after the parameter list; [help] write '->' before the return type"},
    {.ParserErrPublicExpressionReturn,              "parser_err_public_expression_return",              .Error,   "a public function with an expression body needs a return type; [help] write '->' and the result type after the parameter list, or '->void' if the body returns no value"},
    {.ParserErrReturnFunctionNeedsParentheses,      "parser_err_return_function_needs_parentheses",      .Error,   "a returned function type needs parentheses"},
    {.ParserErrSpacedPostfix,                       "parser_err_spaced_postfix",                         .Error,   "postfix '{tok}' needs to touch its target; [help] attach '{tok}' to the preceding expression"},
    {.ParserErrNumericDotNeedsMember,              "parser_err_numeric_dot_needs_member",               .Error,   "'.' after an integer has no member name; [help] add a member name, or write '.0' to make a floating-point literal"},
    {.ParserErrScopeSpelling,                      "parser_err_scope_spelling",                          .Error,   "a qualified name needs '.' between its parts; [help] replace '::' with '.'"},
    {.ParserErrSliceSpelling,                      "parser_err_slice_spelling",                          .Error,   "a slice needs 'until' or 'to' between its bounds; [help] write '[first until last]' to exclude the last index"},
    {.ParserErrShortDeclaration,                  "parser_err_short_declaration",                       .Error,   "a variable declaration needs 'let' or 'var'; [help] write 'let name = value' or 'var name = value', or use '=' for an existing variable"},
    {.ParserErrDuplicatedModifier,                 "parser_err_duplicated_modifier",                    .Error,   "modifier '{tok}' is already specified; [help] remove the repeated modifier"},
    {.ParserErrUnconditionalWhile,                 "parser_err_unconditional_while",                  .Error,   "a loop with a literal true condition uses 'for'; [help] write 'for { ... }' for an unconditional loop"},
    {.ParserErrExpectedControlBlock,               "parser_err_expected_control_block",                 .Error,   "controlled statement needs a '{ ... }' block; [help] enclose the controlled statement in braces"},
    {.ParserErrForeignFunctionKeyword,             "parser_err_foreign_function_keyword",               .Error,   "'{tok}' does not declare a function in Swag; [help] write 'func name(parameters)->ReturnType' for a function declaration"},
    {.ParserErrAssignInCondition,                  "parser_err_assign_in_condition",                    .Error,   "'=' assigns a value and cannot end a condition; [help] use '==' to compare"},
    {.ParserErrGenericParamsBeforeName,            "parser_err_generic_params_before_name",             .Error,   "generic parameters follow the declared name, not the keyword; [help] write '{value}'"},
    {.ParserErrGenericParamMarker,                 "parser_err_generic_param_marker",                   .Error,   "a generic parameter takes no '{tok}' marker; [help] write '{value}': a bare name declares a type parameter and 'Name: Type' declares a value parameter"},
    {.ParserErrTypePatternBindingPosition,         "parser_err_type_pattern_binding_position",          .Error,   "'as' can only bind the value of 'if value is T', 'while value is T' or 'case T', where the test is the whole condition; [help] to leave early instead, write 'let name = catch cast(maybe *T, value) orelse null' then 'if name == null { return }'"},
    {.ParserErrVarStruct,                          "parser_err_var_struct",                             .Error,   "field declarations in structs and unions do not use 'var' before '{next-tok}'; [help] remove 'var' and keep the field name and type"},
    {.ParserErrVarStruct,                          "parser_err_var_struct",                             .Error,   "field declarations in structs and unions do not use 'var'; [help] remove 'var' and keep the field name and type"},
    {.ParserErrInterfaceMethodMustUseMtd,          "parser_err_interface_method_must_use_mtd",          .Error,   "interface methods use 'mtd', not 'func'; [help] replace 'func' with 'mtd'"},
    {.ParserErrMeAlreadyDeclared,                  "parser_err_me_already_declared",                    .Error,   "'mtd' already declares 'me'; [help] remove the parameter, and write 'mtd const' for a read-only receiver"},
    {.ParserErrStackedAttributes,                  "parser_err_stacked_attributes",                    .Error,   "a declaration takes one attribute list; [help] put the attributes inside the same '#[...]' and separate them with commas"},
    {.ParserErrExplicitReceiver,                   "parser_err_explicit_receiver",                     .Error,   "the receiver is implicit in a method declaration; [help] write '{value}' and remove the receiver parameter"},
    {.ParserErrFwdParamOnly,                       "parser_err_fwd_param_only",                         .Error,   "'#fwd' is only allowed on a function parameter type; [help] declare the parameter type as '#fwd <type>' in a function declaration"},
    {.ParserErrFwdOutside,                         "parser_err_fwd_outside",                            .Error,   "'#fwd' can only be used inside a function that declares a '#fwd' parameter; [help] declare a parameter with '#fwd', or use '#move'"},
    {.ParserErrMtdMissingCapture,                  "parser_err_mtd_missing_capture",                    .Error,   "expected a capture list after 'mtd'; [help] write 'mtd||(...)' for no captures, or 'mtd|a, b|(...)' to capture values"},
    {.ParserErrInvalidCompiler,                    "parser_err_invalid_compiler",                       .Error,   "unknown compiler instruction: '{tok}'; [help] use '{value}' instead"},
    {.ParserErrInvalidCompiler,                    "parser_err_invalid_compiler",                       .Error,   "unknown compiler instruction: '{tok}'; [help] check the spelling of the instruction name"},
    {.ParserErrStaticControl,                      "parser_err_static_control",                         .Error,   "'#static' needs 'if' or 'switch' after it; found {tok-fam} '{tok}'"},
    {.ParserErrMisplacedGlobal,                    "parser_err_misplaced_global",                       .Error,   "misplaced '#global' directive; [help] move it before the first declaration or 'using' statement in this file"},
    {.ParserErrGroupedParameterDefault,            "parser_err_grouped_parameter_default",              .Error,   "each optional parameter needs its own default; [help] split the group into separate parameter declarations"},
    {.ParserErrEmptyVarDecl,                       "parser_err_empty_var_decl",                         .Error,   "expected a type annotation or initializer after declaration name '{tok}'; found {next-tok-fam} '{next-tok}'; [help] add ': <type>' or '= <value>' after the declaration name"},
    {.ParserErrEmptyVarDecl,                       "parser_err_empty_var_decl",                         .Error,   "expected a type annotation or initializer after declaration name '{tok}'; [help] add ': <type>' or '= <value>' after the declaration name"},
    {.ParserErrRawNeedsString,                     "parser_err_raw_needs_string",                       .Error,   "'#raw' applies to a string literal; found {tok-fam} '{tok}'; [help] write '#raw \"...\"', or '#raw \"\"\"...\"\"\"' when the text contains a quote"},
    {.ParserErrCodeNeedsBody,                       "parser_err_code_needs_body",                         .Error,   "'#code' needs a '{ ... }' block or a '=>' expression"},
    {.ParserErrInjectInstructionDone,              "parser_err_inject_instruction_done",                .Error,   "replacement instruction '{sym}' is already defined; [help] each instruction can be replaced at most once"},
    {.ParserErrInjectInstructionDone,              "parser_err_inject_instruction_done",                .Error,   "replacement instruction '{tok}' is already defined; [help] each instruction can be replaced at most once"},
    {.ParserErrInjectInvalidInstruction,           "parser_err_inject_invalid_instruction",             .Error,   "'#inject' cannot replace instruction '{tok}'; [help] only 'break' and 'continue' can be replaced"},
    {.ParserErrDuplicateModifier,                  "parser_err_duplicate_modifier",                     .Error,   "access modifier '{tok}' conflicts with an earlier one; [help] write a single access level"},
    {.ParserErrDuplicateStorageModifier,           "parser_err_duplicate_storage_modifier",             .Error,   "storage modifier '{tok}' is already specified; [help] write each storage modifier only once"},
    {.ParserErrNestedMemberAccess,                 "parser_err_nested_member_access",                   .Error,   "member visibility modifier '{tok}' cannot be nested inside another member access block; [help] move it outside the enclosing block"},
    {.ParserErrReadonlyOutsideAggregate,           "parser_err_readonly_outside_aggregate",             .Error,   "'readonly' can only be used on a struct or union field; [help] use 'private' or 'internal' for a top-level declaration"},
    {.ParserErrReadonlyBeforeAccess,               "parser_err_readonly_before_access",                 .Error,   "'readonly' can only be the last access modifier; [help] write '{tok} readonly'"},
    {.ParserErrDuplicateTypeQualifier,             "parser_err_duplicate_type_qualifier",               .Error,   "type qualifier '{tok}' is already specified; [help] keep each type qualifier only once"},
    {.ParserErrNullableSuffix,                     "parser_err_nullable_suffix",                        .Error,   "a nullable type is written with the prefix 'maybe', not the suffix '?'; [help] write 'maybe' before the type"},
    {.ParserErrConstBeforeConstructor,             "parser_err_const_before_constructor",               .Error,   "'const' belongs directly before the type it makes read-only, not before the '*', '[..]' or '[N]' that holds it; [help] write 'const' after that sigil, in front of the pointee or element type"},
    {.ParserErrExpectedTypeOrSymbol,               "parser_err_expected_type_or_symbol",                .Error,   "expected a type or qualified name after '=' in an alias declaration; found {tok-fam} '{tok}'; [help] aliases can only target a type or a qualified name"},
    {.ParserErrTooManyArguments,                   "parser_err_too_many_arguments",                     .Error,   "'{sym}' accepts {what}, found {value}"},
    {.ParserErrTooManyArguments,                   "parser_err_too_many_arguments",                     .Error,   "construct accepts {what}, found {value}"},
    {.ParserErrTooFewArguments,                    "parser_err_too_few_arguments",                      .Error,   "'{sym}' needs {what}, found {value}"},
    {.ParserErrTooFewArguments,                    "parser_err_too_few_arguments",                      .Error,   "construct needs {what}, found {value}"},
    {.ParserErrEmptyCase,                          "parser_err_empty_case",                             .Error,   "empty switch section; [help] add a statement after ':', use 'fallthrough', or remove the section"},
    {.ParserErrSwitchExpectedCase,                 "parser_err_switch_expected_case",                   .Error,   "statement in switch body has no 'case' or 'default' section; [help] add a section label before the statement"},
    {.ParserErrSwitchMissingCase,                  "parser_err_switch_missing_case",                    .Error,   "switch body has no 'case' or 'default' section; [help] add at least one 'case' or 'default' section"},
    {.ParserErrGuardedSwitchDefault,               "parser_err_guarded_switch_default",                 .Error,   "'default' does not accept a guard; [help] replace 'default' with 'case' to write 'case where'"},
    {.ParserErrTuplePatternComma,                  "parser_err_tuple_pattern_comma",                    .Error,   "one-element tuple pattern needs a trailing comma; [help] write '(binding,)'"},
    {.ParserErrNamedPatternField,                  "parser_err_named_pattern_field",                    .Error,   "named pattern needs a field name; [help] write 'field: _' to ignore a named field"},
    {.ParserErrMixedDestructuring,                 "parser_err_mixed_destructuring",                    .Error,   "positional tuple pattern does not accept a field name; [help] use '{field: binding}' for named destructuring"},
    {.ParserErrNestingTooDeep,                     "parser_err_nesting_too_deep",                       .Error,   "source nests too deeply here; it accepts {value} levels, and a block, a call or a function takes several; [help] split this construct into named parts"},
    {.ParserErrChainTooLong,                       "parser_err_chain_too_long",                         .Error,   "expression chain accepts {value} operators, accesses and calls; [help] put the first part of the expression in a variable of its own"},
    {.ParserErrNestedForwards,                     "parser_err_nested_forwards",                        .Error,   "functions with a '#fwd' parameter accept a depth of {value}, one inside the other; [help] declare this function outside of the others"},
    {.ParserErrDestructureNeedsWord,                "parser_err_destructure_needs_word",                 .Error,   "a destructuring assignment needs 'destructure'; [help] write 'destructure (left, right) = value'"},
    {.ParserErrDestructureNeedsPattern,             "parser_err_destructure_needs_pattern",              .Error,   "'destructure' needs a tuple or record pattern; [help] write 'destructure (left, right) = value' or 'destructure {x: left} = value'"},
    {.ParserErrBareScope,                          "parser_err_bare_scope",                             .Error,   "a '{' cannot open a scope by itself; [help] write 'scope { ... }' to open a scope"},
    {.ParserErrCatchElse,                          "parser_err_catch_else",                             .Error,   "'catch' does not accept 'else'; [help] write 'orelse <value>' for a replacement value, or put a handler block directly after the operand"},
    {.ParserErrCatchAsOwner,                       "parser_err_catch_as_owner",                         .Error,   "'as' gives the error a new name and cannot name an existing place; [help] write 'into <owner>' to retain the error in an existing 'Swag.Error' variable"},
    {.ParserErrSwagErrRemoved,                     "parser_err_swag_err_removed",                       .Error,   "'Swag.err' no longer exists; [help] name the error with 'catch ... as e' and read 'e' in the handler"},
    {.ParserErrDiscardListNotVariable,             "parser_err_discard_list_not_variable",              .Error,   "a 'discard' list can only hold variable names; [help] discard this expression with its own 'discard'"},
    {.ParserErrSimdExpectedArray,                  "parser_err_simd_expected_array",                    .Error,   "'#simd' needs a fixed-size array type; [help] write the vector shape as '#simd [16] u8', '#simd [4] f32', or '#simd [8] u32'"},
    {.ParserErrKeywordCastAsName,                  "parser_err_keyword_cast_as_name",                   .Error,   "keyword 'cast' cannot name a value; [help] rename the value, or write 'cast(Type, value)' to convert one"},
    {.ParserErrCastRequiresTarget,                 "parser_err_cast_requires_target",                   .Error,   "'cast' needs an explicit destination type; [help] write 'cast(Type, value)'"},
    {.ParserNoteReservedIdentifier,                "parser_note_reserved_identifier",                   .Note,    "{a-tok-fam} cannot be used as an identifier"},
    {.ParserNoteOtherDef,                          "parser_note_other_def",                             .Note,    "previous occurrence is here"},
    {.ParserNoteOpening,                           "parser_note_opening",                               .Note,    "this opening delimiter needs a closing '{expect-tok}'"},
    {.ParserNoteUnclosedCandidate,                 "parser_note_unclosed_candidate",                    .Note,    "this block may be the one left open: the closing brace that ends it is not aligned with it"},
    {.ParserNoteInsertMissingClosing,              "parser_note_insert_missing_closing",                .Note,    "insert '{expect-tok}' before this {tok-fam}"},
    {.ParserNoteControlledStatement,               "parser_note_controlled_statement",                  .Note,    "the controlled statement starts here"},
    {.ParserNoteNoMatchingOpening,                 "parser_note_no_matching_opening",                   .Note,    "no matching '{expect-tok}' is open in this scope"},
    {.ParserNoteNextStatement,                     "parser_note_next_statement",                        .Note,    "next statement starts here"},
    {.ParserNoteListStartsHere,                    "parser_note_list_starts_here",                      .Note,    "this {what} starts here"},
    {.ParserNoteBlockStartsHere,                   "parser_note_block_starts_here",                     .Note,    "block starts here"},
    {.ParserNoteSwitchBodyStartsHere,              "parser_note_switch_body_starts_here",               .Note,    "switch body starts here"},
    {.ParserNoteNextSwitchSectionStartsHere,       "parser_note_next_switch_section_starts_here",       .Note,    "next switch section starts here"},
    {.ParserNoteSwitchSectionEndsHere,             "parser_note_switch_section_ends_here",              .Note,    "this switch section ends here"},
    {.ParserNoteSwitchBodyEndsHere,                "parser_note_switch_body_ends_here",                 .Note,    "switch body ends here"},
    {.ParserHelpEmptyArrayDim,                     "parser_help_empty_array_dim",                       .Help,    "use '[*]' for a pointer, '[..]' for a slice, '[?]' for an inferred array, or provide a numeric dimension"},
    {.ParserNoteUnnamedNotAName,                   "parser_note_unnamed_not_a_name",                    .Note,    "'_' is the unnamed binding, which declares no name"},
    {.ParserHelpUnnamedNotAName,                   "parser_help_unnamed_not_a_name",                    .Help,    "give the value a name, or write 'discard <value>' to evaluate it without keeping it"},
    {.ParserNoteQuestionNotABinding,               "parser_note_question_not_a_binding",                .Note,    "'?' is not a name"},
    {.ParserHelpQuestionNotABinding,               "parser_help_question_not_a_binding",                .Help,    "write '_' for a binding that has no name"},
    {.ParserNoteConstMovesHere,                    "parser_note_const_moves_here",                      .Note,    "'const' goes here, in front of this type"},
    {.ParserNoteConstOperandEndsHere,              "parser_note_const_operand_ends_here",               .Note,    "the type that 'const' makes read-only ends here"},
    {.ParserNoteMaybeGoesHere,                     "parser_note_maybe_goes_here",                       .Note,    "'maybe' goes here, in front of this type"},
    {.ParserNoteMaybeParens,                       "parser_note_maybe_parens",                          .Note,    "this parenthesis is no longer needed around a 'maybe' type"},
    {.SemaErrNotnullAlreadyProven,                 "sema_err_notnull_already_proven",                   .Error,   "'{tok}' asserts a value of type '{type}' that cannot be null here; [help] remove '{tok}'"},
    {.SemaErrExprNotConst,                         "sema_err_expr_not_const",                           .Error,   "a value of type '{type}' that is known at compile time cannot hold only a part of an address; [help] replace the whole address, or use a local variable"},
    {.SemaErrExprNotConst,                         "sema_err_expr_not_const",                           .Error,   "expression needs a compile-time value, but {because}"},
    {.SemaErrExprNotConst,                         "sema_err_expr_not_const",                           .Error,   "expression needs a compile-time value"},
    {.SemaErrExpectedTypeFam,                      "sema_err_expected_type_fam",                        .Error,   "expression has type '{type}', but this context needs {a-requested-type-fam} type"},
    {.SemaErrOptionalAccessNotNullable,            "sema_err_optional_access_not_nullable",             .Error,   "'?.' needs a nullable left side, but '{type}' can never be null; [help] use '.' for a plain member access"},
    {.SemaErrOptionalAccessResultType,             "sema_err_optional_access_result_type",              .Error,   "the '?.' chain produces '{type}', which cannot carry the null outcome; [help] provide a fallback with 'orelse', or end the chain in a nullable-capable or void result"},
    {.SemaErrInvalidRangeType,                     "sema_err_invalid_range_type",                       .Error,   "range bound has type '{type}', but ranges require an integer or float; [help] use integer or float bounds on both sides of the range"},
    {.SemaErrCannotCast,                           "sema_err_cannot_cast",                              .Error,   "argument {index} for call to '{sym}' has type '{type}', but parameter '{param}' needs '{requested-type}'"},
    {.SemaErrCannotCast,                           "sema_err_cannot_cast",                              .Error,   "value for field '{value}' of '{decl-sym}' has type '{type}', but the field needs '{requested-type}'"},
    {.SemaErrCannotCast,                           "sema_err_cannot_cast",                              .Error,   "argument {index} for call to '{sym}' {what}"},
    {.SemaErrCannotCast,                           "sema_err_cannot_cast",                              .Error,   "return value has type '{type}', but function '{return-fn}' returns '{requested-type}'"},
    {.SemaErrCannotCast,                           "sema_err_cannot_cast",                              .Error,   "'{init-sym}' needs '{requested-type}', but its initial value has type '{type}'"},
    {.SemaErrCannotCast,                           "sema_err_cannot_cast",                              .Error,   "cannot cast from '{type}' to '{requested-type}'"},
    {.SemaErrCastUnrelatedStructs,                 "sema_err_cast_unrelated_structs",                   .Error,   "cannot cast from '{type}' to '{requested-type}'; neither struct composes the other with 'using'; [help] cast through '*void' when the reinterpretation is intended"},
    {.SemaErrStructCastFieldCount,                 "sema_err_struct_cast_field_count",                  .Error,   "argument {index} for call to '{sym}' cannot cast from '{type}' to '{requested-type}'; source provides {count} fields, destination needs {value}"},
    {.SemaErrStructCastFieldCount,                 "sema_err_struct_cast_field_count",                  .Error,   "{what} for '{requested-type}' provides {count} fields, but the destination needs {value}"},
    {.SemaErrStructCastFieldCount,                 "sema_err_struct_cast_field_count",                  .Error,   "cannot cast from '{type}' to '{requested-type}'; source provides {count} fields, destination needs {value}"},
    {.SemaErrBareNameMisplaced,                    "sema_err_bare_name_misplaced",                      .Error,   "bare name '{value}' fills field '{value}' by its name, but it stands at the place of field '{sym}'; [help] write '{value}: {value}', or put it at the place of its field"},
    {.SemaErrStructCastDuplicateField,             "sema_err_struct_cast_duplicate_field",              .Error,   "argument {index} for call to '{sym}' initializes field '{value}' more than once in struct '{requested-type}'; [help] remove the duplicate initializer"},
    {.SemaErrStructCastDuplicateField,             "sema_err_struct_cast_duplicate_field",              .Error,   "struct literal initializes field '{value}' more than once in struct '{requested-type}'; [help] remove the duplicate initializer"},
    {.SemaErrStructCastDuplicateField,             "sema_err_struct_cast_duplicate_field",              .Error,   "field '{value}' is specified more than once; [help] remove the duplicate initializer"},
    {.SemaErrStructCastFieldAccess,                "sema_err_struct_cast_field_access",                 .Error,   "argument {index} for call to '{sym}' cannot initialize field '{value}' of '{requested-type}' because the type restricts writing it; [help] initialize it from an 'impl' of the type, or leave it to its default value"},
    {.SemaErrStructCastFieldAccess,                "sema_err_struct_cast_field_access",                 .Error,   "field '{value}' of '{requested-type}' cannot be initialized here because the type restricts writing it; [help] initialize it from an 'impl' of the type, or leave it to its default value"},
    {.SemaErrStructCastFieldAccess,                "sema_err_struct_cast_field_access",                 .Error,   "struct literal cannot initialize field '{value}' of '{requested-type}' because the type restricts writing it; [help] initialize it from an 'impl' of the type, or leave it to its default value"},
    {.SemaErrStructCastMissingFieldNoDefault,      "sema_err_struct_cast_missing_field_no_default",     .Error,   "argument {index} for call to '{sym}' is missing required field '{value}' for struct '{requested-type}'; [help] initialize '{value}', or give it a default value in the struct declaration"},
    {.SemaErrStructCastMissingFieldNoDefault,      "sema_err_struct_cast_missing_field_no_default",     .Error,   "{what} for '{requested-type}' is missing required field '{value}'; [help] initialize '{value}', or give it a default value in the struct declaration"},
    {.SemaErrStructCastMissingFieldNoDefault,      "sema_err_struct_cast_missing_field_no_default",     .Error,   "cannot cast from '{type}' to '{requested-type}'; missing initialization of field '{value}'; [help] initialize '{value}', or give it a default value in the struct declaration"},
    {.SemaErrArrayCastTooManyValues,               "sema_err_array_cast_too_many_values",               .Error,   "argument {index} for call to '{sym}' cannot cast from '{type}' to '{requested-type}'; too many elements: source has {count}, destination has {value}"},
    {.SemaErrArrayCastTooManyValues,               "sema_err_array_cast_too_many_values",               .Error,   "cannot cast from '{type}' to '{requested-type}'; too many elements: source has {count}, destination has {value}"},
    {.SemaErrCannotCastPointerNarrowing,           "sema_err_cannot_cast_pointer_narrowing",            .Error,   "cannot cast from '{type}' to '{requested-type}', because '{requested-type}' is too small to hold an address; [help] keep the address as a pointer or cast it to 'u64' when an integer representation is needed"},
    {.SemaErrCannotCastConst,                      "sema_err_cannot_cast_const",                        .Error,   "argument {index} for call to '{sym}' cannot cast from '{type}' to '{requested-type}', because it would remove the 'const' qualifier"},
    {.SemaErrCannotCastConst,                      "sema_err_cannot_cast_const",                        .Error,   "'{receiver-fn}' needs a receiver of type '{requested-type}', but it is called on '{type}'; [help] call it on a mutable value, or declare it with 'mtd const' if it does not change its receiver"},
    {.SemaErrCannotCastConst,                      "sema_err_cannot_cast_const",                        .Error,   "cannot cast from '{type}' to '{requested-type}', because it would remove the 'const' qualifier"},
    {.SemaErrCannotCastConst,                      "sema_err_cannot_cast_const",                        .Error,   "cannot cast from '{type}' to '{requested-type}'; cannot remove 'const' qualifier"},
    {.SemaErrCompilerAssert,                       "sema_err_compiler_assert",                          .Error,   "compile-time assertion evaluated to false"},
    {.SemaErrCannotComputeAutoScope,               "sema_err_cannot_compute_auto_scope",                .Error,   "cannot infer a scope for '.{value}' in this context; [help] qualify it explicitly, for example '<Type>.{value}'"},
    {.SemaErrCannotComputeAutoScope,               "sema_err_cannot_compute_auto_scope",                .Error,   "type '{type}' does not provide an auto scope in a 'with' statement; [help] qualify the member access explicitly"},
    {.SemaErrCannotComputeAutoScope,               "sema_err_cannot_compute_auto_scope",                .Error,   "cannot resolve an auto scope in this context; [help] qualify the name with its type or scope"},
    {.SemaErrWithNeedsAPlace,                      "sema_err_with_needs_a_place",                       .Error,   "'with' needs a variable, a field, or an element; [help] name the value first, as in 'with let value = <expression>'"},
    {.SemaErrWithScopeSubject,                     "sema_err_with_scope_subject",                       .Error,   "'with' needs a value, and '{sym}' names a scope; [help] write 'using {sym}' to bring its names into the current scope"},
    {.SemaErrAutoScopeMissingEnumValue,            "sema_err_auto_scope_missing_enum_value",            .Error,   "enum '{requested-type}' has no value '{value}'"},
    {.SemaErrMissingStructMember,                  "sema_err_missing_struct_member",                    .Error,   "argument {index} for call to '{sym}' cannot initialize struct '{requested-type}'; no field '{value}'"},
    {.SemaErrMissingStructMember,                  "sema_err_missing_struct_member",                    .Error,   "struct '{requested-type}' has no field '{value}'"},
    {.SemaErrNumberTooBig,                         "sema_err_number_too_big",                           .Error,   "literal '{value}' is too large to be represented on the target platform"},
    {.SemaErrLiteralOverflow,                      "sema_err_literal_overflow",                         .Error,   "argument {index} for call to '{sym}' has value '{value}', which overflows type '{requested-type}'"},
    {.SemaErrLiteralOverflow,                      "sema_err_literal_overflow",                         .Error,   "'{sym}' has value '{value}', which overflows type '{requested-type}'"},
    {.SemaErrLiteralOverflow,                      "sema_err_literal_overflow",                         .Error,   "literal '{value}' overflows type '{requested-type}'"},
    {.SemaErrNegateUnsigned,                       "sema_err_negate_unsigned",                          .Error,   "cannot negate an unsigned type '{type}'"},
    {.SemaErrSignedUnsigned,                       "sema_err_signed_unsigned",                          .Error,   "argument {index} for call to '{sym}' cannot cast '{value}' to '{requested-type}'; value is out of the target type's range"},
    {.SemaErrSignedUnsigned,                       "sema_err_signed_unsigned",                          .Error,   "cannot cast '{value}' to '{requested-type}'; value is out of the target type's range"},
    {.SemaErrUnaryOperandType,                     "sema_err_unary_operand_type",                       .Error,   "unary operator '{tok}' cannot be applied to type '{type}'"},
    {.SemaErrDerefOperandType,                     "sema_err_deref_operand_type",                       .Error,   "cannot dereference type '{type}'"},
    {.SemaErrBinaryOperandType,                    "sema_err_binary_operand_type",                      .Error,   "binary operator '{tok}' cannot be applied to types '{left}' and '{right}'"},
    {.SemaErrConditionalBindingRequiresWhere,      "sema_err_conditional_binding_requires_where",       .Error,   "a conditional binding of type '{type}' needs an explicit condition; [help] add 'where <condition>' after the declaration"},
    {.SemaErrConditionalBranchTypes,               "sema_err_conditional_branch_types",                 .Error,   "conditional branches have different types '{left}' and '{right}'; [help] convert one branch so both have the same type"},
    {.SemaErrCompareOperandType,                   "sema_err_compare_operand_type",                     .Error,   "cannot compare '{left}' with '{right}' using '{tok}'"},
    {.SemaErrConstMissingInit,                     "sema_err_const_missing_init",                       .Error,   "constant '{sym}' is missing an initializer; [help] initialize it at the declaration"},
    {.SemaErrConstMissingInit,                     "sema_err_const_missing_init",                       .Error,   "constant is missing an initializer; [help] initialize it at the declaration"},
    {.SemaErrLetMissingInit,                       "sema_err_let_missing_init",                         .Error,   "'let' variable '{sym}' is missing an initializer; [help] initialize it at the declaration, or use 'var' instead"},
    {.SemaErrLetMissingInit,                       "sema_err_let_missing_init",                         .Error,   "'let' variable is missing an initializer; [help] initialize it at the declaration, or use 'var' instead"},
    {.SemaErrTypeRequiresInit,                     "sema_err_type_requires_init",                       .Error,   "type '{type}' needs complete initialization because it has no valid implicit default; [help] initialize every required value"},
    {.SemaErrRecordNeedsFieldName,                 "sema_err_record_needs_field_name",                  .Error,   "record construction needs a field name; [help] write 'field: value', give the destination a struct type, or use '(...)' for a positional tuple"},
    {.SemaErrDecompositionKind,                    "sema_err_decomposition_kind",                       .Error,   "type '{type}' does not accept a {value} destructuring pattern; [help] use '(...)' for a tuple and '{field: binding}' for a record or struct"},
    {.SemaErrDecompositionNotStruct,               "sema_err_decomposition_not_struct",                 .Error,   "cannot decompose value of type '{type}' because it is not a struct; [help] decompose a struct value instead"},
    {.SemaErrDecompositionTooManyNames,            "sema_err_decomposition_too_many_names",             .Error,   "too many bindings in decomposition; struct has {count} fields; [help] remove the extra binding names"},
    {.SemaErrDecompositionNotEnoughNames,          "sema_err_decomposition_not_enough_names",           .Error,   "not enough bindings in decomposition; struct has {count} fields; [help] add the missing binding names"},
    {.SemaErrDecompositionUnknownField,            "sema_err_decomposition_unknown_field",              .Error,   "struct type '{type}' has no field '{value}' for named decomposition; [help] use a field provided by the source type"},
    {.SemaErrForeachTooManyNames,                  "sema_err_foreach_too_many_names",                   .Error,   "too many bindings in 'for' loop: expected at most 2, found {value}"},
    {.SemaErrTypeNotVisitable,                     "sema_err_type_not_visitable",                       .Error,   "type '{type}' cannot be iterated with 'for'; [help] use an iterable type, or define 'opVisit' for this type"},
    {.SemaErrUnknownSymbol,                        "sema_err_unknown_symbol",                           .Error,   "{what} '{type}' has no member '{sym}'; [help] use '{value}' instead"},
    {.SemaErrUnknownSymbol,                        "sema_err_unknown_symbol",                           .Error,   "{what} '{type}' has no member '{sym}'"},
    {.SemaErrUnknownSymbol,                        "sema_err_unknown_symbol",                           .Error,   "unknown name '{sym}'; [note] a top-level '{setup-directive}' runs during setup, before ordinary declarations and imports are available; [help] use '{value}' or move the reference to '#main' or a '#run' expression in ordinary source"},
    {.SemaErrUnknownSymbol,                        "sema_err_unknown_symbol",                           .Error,   "unknown name '{sym}'; [note] a top-level '{setup-directive}' runs during setup, before ordinary declarations and imports are available; [help] move the reference to '#main' or a '#run' expression in ordinary source"},
    {.SemaErrUnknownSymbol,                        "sema_err_unknown_symbol",                           .Error,   "unknown name '{sym}'; [help] use '{value}' instead"},
    {.SemaErrUnknownSymbol,                        "sema_err_unknown_symbol",                           .Error,   "unknown name '{sym}'"},
    {.SemaErrModifierOnlyInteger,                  "sema_err_modifier_only_integer",                    .Error,   "modifier '{tok}' needs an integer type, found '{type}'"},
    {.SemaErrModifierUnsupported,                  "sema_err_modifier_unsupported",                     .Error,   "modifier '{what}' is not supported on '{tok}'"},
    {.SemaErrBitCastSize,                          "sema_err_bit_cast_size",                            .Error,   "cannot bit-cast from '{type}' to '{requested-type}'; source is {left} bits, destination is {right} bits"},
    {.SemaErrSimdElementType,                      "sema_err_simd_element_type",                        .Error,   "a '#simd' vector accepts u8, s8, u16, s16, u32, s32, u64, s64, f32 or f64 lanes, found '{type}'"},
    {.SemaErrSimdShape,                            "sema_err_simd_shape",                               .Error,   "a '#simd' vector accepts one-dimensional 16-byte or 32-byte shapes, and 2 or 3 lanes of 32 bits, found '{type}'; [help] use a supported shape such as '#simd [3] f32', '#simd [4] f32' or '#simd [8] f32'"},
    {.SemaErrSimdLaneCount,                        "sema_err_simd_lane_count",                          .Error,   "'{requested-type}' needs {value} lane values, found {count}"},
    {.SemaErrSimdLaneRepeated,                     "sema_err_simd_lane_repeated",                       .Error,   "cannot assign to '{value}', because it names a lane more than once; [help] name each lane once on the left of an assignment"},
    {.SemaErrSimdOperator,                         "sema_err_simd_operator",                            .Error,   "'{type}' does not support operator '{tok}' on its lanes"},
    {.SemaErrForeignSimdType,                      "sema_err_foreign_simd_type",                        .Error,   "a foreign function with a C calling convention does not accept the simd type '{type}'; [help] simd values only cross a foreign boundary with 'callconv: Swag.CallConv.Swag'"},
    {.SemaErrBitCastInvalidType,                   "sema_err_bit_cast_invalid_type",                    .Error,   "cannot bit-cast from '{type}' to '{requested-type}'; bit casts accept numeric scalar pairs or a SIMD vector paired with an equally sized vector or typed array"},
    {.SemaErrInvalidEnumType,                      "sema_err_invalid_enum_type",                        .Error,   "type '{type}' cannot be used as an enum underlying type; [help] choose a supported scalar underlying type"},
    {.SemaErrInvalidEnumFlagsType,                 "sema_err_invalid_enum_flags_type",                  .Error,   "type '{type}' cannot be used as a flags enum underlying type; [help] use an unsigned integer type"},
    {.SemaErrAlreadyDefined,                       "sema_err_already_defined",                          .Error,   "'{tok}' is already defined in this scope"},
    {.SemaErrGhosting,                             "sema_err_ghosting",                                 .Error,   "'{tok}' shadows a previous definition"},
    {.SemaErrAmbiguousLentMember,                  "sema_err_ambiguous_lent_member",                    .Error,   "ambiguous member '{sym}': 'using' fields '{value}' and '{arg}' both lend it; [help] write the field that lends it, as in '.{value}.{sym}'"},
    {.SemaErrAmbiguousLentName,                    "sema_err_ambiguous_lent_name",                      .Error,   "ambiguous name '{sym}': a 'using' lends '{value}', and '{arg}' is declared around this code; [help] write the full name of the one you mean"},
    {.SemaErrAmbiguousOuterCall,                   "sema_err_ambiguous_outer_call",                     .Error,   "ambiguous call of '{sym}': this block declares '{sym}', and the arguments choose a function around it; [help] rename one of the two, or write the full name of the outer one"},
    {.SemaErrAmbiguousSymbol,                      "sema_err_ambiguous_symbol",                         .Error,   "ambiguous {what} '{sym}'"},
    {.SemaErrEmptyEnum,                            "sema_err_empty_enum",                               .Error,   "enum needs at least one value; [help] add an enum value, or remove the declaration"},
    {.SemaErrExtensibleEnumNeedsClosedValues,       "sema_err_extensible_enum_needs_closed_values",      .Error,   "'Swag.Extensible' requires an enum with a closed set of values; [help] remove 'Swag.Extensible', or remove 'Swag.Incomplete' or 'Swag.EnumFlags'"},
    {.SemaErrFailedNameof,                         "sema_err_failed_nameof",                            .Error,   "'#nameof' cannot extract a name from this expression; [help] pass a named symbol or a type expression"},
    {.SemaErrFailedNameof,                         "sema_err_failed_nameof",                            .Error,   "'#nameof' needs a named symbol or type expression; [help] pass a variable, function, type, namespace, or enum value name"},
    {.SemaErrBadTypeQualifier,                     "sema_err_bad_type_qualifier",                       .Error,   "type qualifier '{tok}' cannot be applied to type '{type}'; [help] write 'const' after a '*', '[..]' or '[N]' to make the pointee or elements read-only"},
    {.SemaErrNotType,                              "sema_err_not_type",                                 .Error,   "'{sym}' cannot be used as a type; it is {a-sym-fam}"},
    {.SemaErrNotType,                              "sema_err_not_type",                                 .Error,   "this expression cannot be used as a type"},
    {.SemaErrNotValueExpr,                         "sema_err_not_value_expr",                           .Error,   "'{sym}' is not a value expression; it is {a-sym-fam}; [help] pass 'ref {value}' to use the function as a value"},
    {.SemaErrNotValueExpr,                         "sema_err_not_value_expr",                           .Error,   "'{sym}' is not a value expression; it is {a-sym-fam}"},
    {.SemaErrNotValueExpr,                         "sema_err_not_value_expr",                           .Error,   "expected a value expression here"},
    {.SemaErrArrayDimNotInt,                       "sema_err_array_dim_not_int",                        .Error,   "array dimension needs an integer, found '{type}'"},
    {.SemaErrArrayDimEnumNotDense,                 "sema_err_array_dim_enum_not_dense",                 .Error,   "array index enum '{type}' needs unique integer values from 0 through {value}; [help] use a zero-based contiguous enum, or specify an integer array dimension"},
    {.SemaErrArrayNumDims,                         "sema_err_array_num_dims",                           .Error,   "array access provides {value} indices, but the array needs {count}"},
    {.SemaErrIndexNestedOneBracket,                "sema_err_index_nested_one_bracket",                 .Error,   "one bracket provides {value} indices, but the array has {count}; [help] index each nested array or slice in its own bracket, as in 'a[i][j]'"},
    {.SemaErrArrayDimZero,                         "sema_err_array_dim_zero",                           .Error,   "array dimension is zero"},
    {.SemaErrArrayDimNegative,                     "sema_err_array_dim_negative",                       .Error,   "array dimension needs a positive value, found {value}"},
    {.SemaErrBadArrayElementType,                  "sema_err_bad_array_element_type",                   .Error,   "type '{type}' cannot be used as an array element; [help] use a storable element type"},
    {.SemaErrBadSliceElementType,                  "sema_err_bad_slice_element_type",                   .Error,   "type '{type}' cannot be used as a slice element; [help] use a storable element type"},
    {.SemaErrInvalidOpEnum,                        "sema_err_invalid_op_enum",                          .Error,   "operator '{tok}' cannot be applied to non-flag enum type '{type}'"},
    {.SemaErrInvalidSizeof,                        "sema_err_invalid_sizeof",                           .Error,   "'#sizeof' cannot be applied to '{sym}' because it is {a-sym-fam}, not a type or typed expression; [help] pass a type name or an expression that has a type"},
    {.SemaErrInvalidSizeof,                        "sema_err_invalid_sizeof",                           .Error,   "'#sizeof' needs a type or typed expression"},
    {.SemaErrInvalidAlignof,                       "sema_err_invalid_alignof",                          .Error,   "'#alignof' cannot be applied to '{sym}' because it is {a-sym-fam}, not a type or typed expression; [help] pass a type name or an expression that has a type"},
    {.SemaErrInvalidAlignof,                       "sema_err_invalid_alignof",                          .Error,   "'#alignof' needs a type or typed expression"},
    {.SemaErrInvalidCountofType,                   "sema_err_invalid_countof_type",                     .Error,   "'.count' does not support values of type '{type}'; [help] use an array, slice, string, enum, or unsigned integer"},
    {.SemaErrCountNegative,                        "sema_err_count_negative",                           .Error,   "count cannot be negative, found '{value}'; [help] use zero or a positive count"},
    {.SemaErrStructCircularReference,              "sema_err_struct_circular_reference",                .Error,   "field '{value}' cannot have type '{sym}' because struct '{sym}' would contain itself by value"},
    {.SemaErrStructCircularReference,              "sema_err_struct_circular_reference",                .Error,   "struct definition has a circular reference"},
    {.SemaErrCyclicDependency,                     "sema_err_cyclic_dependency",                        .Error,   "cyclic dependency detected for symbol '{sym}': {what}"},
    {.SemaErrCyclicDependency,                     "sema_err_cyclic_dependency",                        .Error,   "cyclic dependency detected for symbol '{sym}'"},
    {.SemaErrParameterDefaultValueNotLast,         "sema_err_parameter_default_value_not_last",         .Error,   "parameter '{sym}' without a default value follows parameter '{value}' with a default value; [help] move parameters with defaults to the end, or give later parameters defaults too"},
    {.SemaErrParameterDefaultValueNotLast,         "sema_err_parameter_default_value_not_last",         .Error,   "parameter with default value is followed by a parameter without a default value; [help] move parameters with defaults to the end, or give later parameters defaults too"},
    {.SemaErrVariadicNotLast,                      "sema_err_variadic_not_last",                        .Error,   "variadic parameter '{sym}' is followed by parameter '{value}'; [help] move '{sym}' to the end of the parameter list"},
    {.SemaErrUnnamedParameter,                     "sema_err_unnamed_parameter",                        .Error,   "positional field follows a named field in {what} for '{requested-type}'; [help] name every following field"},
    {.SemaErrUnnamedParameter,                     "sema_err_unnamed_parameter",                        .Error,   "unnamed argument follows a named argument in call to '{sym}'; [help] name every following argument"},
    {.SemaErrUnnamedParameter,                     "sema_err_unnamed_parameter",                        .Error,   "unnamed parameter follows a named parameter; [help] give every following parameter a name"},
    {.SemaErrNamedArgumentUnknown,                 "sema_err_named_argument_unknown",                   .Error,   "unknown named argument '{value}' in call to '{sym}'"},
    {.SemaErrNamedArgumentUnknown,                 "sema_err_named_argument_unknown",                   .Error,   "unknown named argument '{value}'"},
    {.SemaErrNamedArgumentDuplicate,               "sema_err_named_argument_duplicate",                 .Error,   "argument '{value}' is already specified in call to '{sym}'"},
    {.SemaErrNamedArgumentDuplicate,               "sema_err_named_argument_duplicate",                 .Error,   "argument '{value}' is already specified"},
    {.SemaErrPointerArithmeticValuePtr,            "sema_err_pointer_arithmetic_value_ptr",             .Error,   "pointer arithmetic needs an arithmetic pointer, found value pointer '{type}'"},
    {.SemaErrPointerArithmeticVoidPtr,             "sema_err_pointer_arithmetic_void_ptr",              .Error,   "pointer arithmetic is not allowed on a pointer to void of type '{type}'"},
    {.SemaErrTakeAddressConstant,                  "sema_err_take_address_constant",                    .Error,   "cannot take the address of a constant expression; [help] store the value in a variable first if you need an address"},
    {.SemaErrTakeAddressNotLvalue,                 "sema_err_take_address_not_lvalue",                  .Error,   "cannot take the address of this expression because it is not addressable; [help] use a variable, field, or index expression that refers to storage"},
    {.SemaErrTakeAddressNotLvalue,                 "sema_err_take_address_not_lvalue",                  .Error,   "cannot take the address of a non-addressable expression; [help] use a variable, field, or index expression that refers to storage"},
    {.SemaErrAssignNotLvalue,                      "sema_err_assign_not_lvalue",                        .Error,   "cannot assign to this expression because it is not assignable; [help] assign to a variable, field, or index expression instead"},
    {.SemaErrAssignNotLvalue,                      "sema_err_assign_not_lvalue",                        .Error,   "cannot assign to a non-assignable expression; [help] assign to a variable, field, or index expression instead"},
    {.SemaErrAssignToConst,                        "sema_err_assign_to_const",                          .Error,   "cannot assign to constant '{sym}'; [help] declare it with 'var' if reassignment is needed"},
    {.SemaErrAssignToConst,                        "sema_err_assign_to_const",                          .Error,   "cannot modify read-only parameter '{value}' through this expression; [help] copy it to a local 'var', or accept a pointer to mutate the caller's value"},
    {.SemaErrAssignToConst,                        "sema_err_assign_to_const",                          .Error,   "cannot assign to read-only storage"},
    {.SemaErrAssignToLet,                          "sema_err_assign_to_let",                            .Error,   "cannot assign to 'let' variable '{sym}'; [help] declare it with 'var' if reassignment is needed"},
    {.SemaErrAssignToLet,                          "sema_err_assign_to_let",                            .Error,   "cannot assign to a 'let' variable; [help] declare it with 'var' if reassignment is needed"},
    {.SemaErrAssignToTemporary,                    "sema_err_assign_to_temporary",                      .Error,   "cannot assign into the temporary copy returned by '{sym}'; [help] write through a pointer to the original, or store the copy in a 'var' first"},
    {.SemaErrAssignToTemporary,                    "sema_err_assign_to_temporary",                      .Error,   "cannot assign into the temporary copy returned by a call; [help] write through a pointer to the original, or store the copy in a 'var' first"},
    {.SemaErrUnknownPublicMember,                  "sema_err_unknown_public_member",                    .Error,   "{what} '{type}' comes from another module and has no public member '{sym}'"},
    {.SemaErrFieldInternal,                        "sema_err_field_internal",                           .Error,   "field '{sym}' of '{type}' is internal to the module that declares it; [help] use the public surface of '{type}', or declare the field 'public'"},
    {.SemaErrUsingModuleNamespace,                 "sema_err_using_module_namespace",                   .Error,   "'using' cannot import the current module namespace '{sym}'; [help] remove '{sym}' from this 'using' declaration because its declarations are already in scope"},
    {.SemaErrFieldPrivate,                         "sema_err_field_private",                            .Error,   "field '{sym}' is private to '{type}'; [help] reach it from an 'impl {type}' in the module that declares the type, or ask for a public accessor"},
    {.SemaErrMethodPrivate,                        "sema_err_method_private",                           .Error,   "method '{sym}' is private to '{type}'; [help] call it from an 'impl {type}' in the module that declares the type, or declare the method 'internal'"},
    {.SemaErrTypeNotIndexable,                     "sema_err_type_not_indexable",                       .Error,   "type '{type}' is not indexable; [help] use an array or slice, or define 'opIndex' or 'opIndexPtr' for this type"},
    {.SemaErrIndexNotInt,                          "sema_err_index_not_int",                            .Error,   "index needs an integer, found '{type}'"},
    {.SemaErrIndexEnumMismatch,                    "sema_err_index_enum_mismatch",                      .Error,   "array needs an index of enum type '{requested-type}', found '{type}'"},
    {.SemaErrIndexNegative,                        "sema_err_index_negative",                           .Error,   "index cannot be negative, found '{value}'"},
    {.SemaErrIndexOutOfRange,                      "sema_err_index_out_of_range",                       .Error,   "index {value} is out of range for a sequence of size {count}"},
    {.SemaErrRangeInvalidBounds,                   "sema_err_range_invalid_bounds",                     .Error,   "range lower bound {left} is greater than upper bound {right}; [help] swap or adjust the bounds"},
    {.SemaErrMethodOutsideImpl,                    "sema_err_method_outside_impl",                      .Error,   "method declaration is outside an implementation block; [help] declare it inside an 'impl <Type> { ... }' block"},
    {.SemaErrControlFlowLeavesDefer,               "sema_err_control_flow_leaves_defer",                .Error,   "'{tok}' cannot leave a 'defer' body, which runs while its scope is already being left; [help] keep the deferred statement free of '{tok}', or move the decision before the 'defer'"},
    {.SemaErrBreakLeavesParallelFor,               "sema_err_break_leaves_parallel_for",                .Error,   "'break' cannot leave a 'parallel for' body; [help] a partition that stops early skips indices the loop runs exactly once, so record each partition's result separately or synchronize shared writes, then select the result after the loop"},
    {.SemaErrReturnLeavesParallelFor,              "sema_err_return_leaves_parallel_for",               .Error,   "'return' cannot leave a 'parallel for' body; [help] a 'return' here would end one partition and leave the others running, so collect per-index results or synchronize shared writes, then return after the loop"},
    {.SemaErrBreakOutsideBreakable,                "sema_err_break_outside_breakable",                  .Error,   "'break' is used outside a loop or a switch; [help] use 'break' inside a 'for' or 'while' body or a switch case, or 'break to <name>' inside a named 'scope'"},
    {.SemaErrBreakTargetsScope,                    "sema_err_break_targets_scope",                      .Error,   "cannot leave a 'scope' with a bare 'break'; [help] write 'break to {sym}'"},
    {.SemaErrBreakTargetsScope,                    "sema_err_break_targets_scope",                      .Error,   "cannot leave a 'scope' with a bare 'break'; [help] name it 'scope(<name>)', then write 'break to <name>'"},
    {.SemaErrContinueOutsideBreakable,             "sema_err_continue_outside_breakable",               .Error,   "'continue' is used outside a loop; [help] use 'continue' inside a 'for' or 'while' body"},
    {.SemaErrContinueNotInLoop,                    "sema_err_continue_not_in_loop",                     .Error,   "'continue' cannot be used inside a switch case; [help] use 'break' to leave the case, or move 'continue' into a loop"},
    {.SemaErrContinueInScope,                      "sema_err_continue_in_scope",                        .Error,   "cannot restart a 'scope' with 'continue'; [help] use a 'for' or 'while' loop when the block needs to repeat"},
    {.SemaErrOrelseNotNullableType,                "sema_err_orelse_not_nullable_type",                 .Error,   "'orelse' substitutes a missing value, but '{type}' can never be null; [help] write an explicit condition for the fallback, for example 'value != 0 ? value : fallback' for a number"},
    {.SemaErrOrelseExitOutsideBody,                 "sema_err_orelse_exit_outside_body",                   .Error,   "cannot use an 'orelse' exit in a constant expression; [help] give 'orelse' a fallback value"},
    {.SemaErrFormatSignature,                      "sema_err_format_signature",                            .Error,   "'Core.Format.CheckedArguments' needs a string and an untyped variadic pack as the last two parameters"},
    {.SemaErrFormatIndex,                          "sema_err_format_index",                                .Error,   "format needs a valid argument index after '#'"},
    {.SemaErrFormatMissingArgument,                "sema_err_format_missing_argument",                     .Error,   "format needs an argument at index {value}; [help] supply a value for this placeholder or remove it"},
    {.SemaErrFormatUnusedArgument,                 "sema_err_format_unused_argument",                      .Error,   "format leaves the argument at index {value} unused; [help] add a placeholder for this argument or remove it"},
    {.SemaErrUnknownScopeName,                     "sema_err_unknown_scope_name",                       .Error,   "cannot find an enclosing 'scope' named '{sym}'; [help] check the name, or add the matching enclosing scope"},
    {.SemaErrTaggedUnionTagNotEnum,                "sema_err_tagged_union_tag_not_enum",                .Error,   "a tagged union needs an enum as its tag, found '{type}'"},
    {.SemaErrTaggedUnionTagFlags,                  "sema_err_tagged_union_tag_flags",                   .Error,   "a tagged union needs mutually exclusive tag values, but '{type}' is a flags enum; [help] tag the union with an enum declared without '#[Swag.EnumFlags]'"},
    {.SemaErrTaggedUnionTagNotInteger,             "sema_err_tagged_union_tag_not_integer",             .Error,   "a tagged union needs an enum backed by an integer type, found '{type}'"},
    {.SemaErrTaggedCaseOutsideTaggedUnion,         "sema_err_tagged_case_outside_tagged_union",         .Error,   "'case' can only label a member of a tagged union; [help] give the union its tag type, as in 'union(Kind)'"},
    {.SemaErrTaggedCaseOneMember,                  "sema_err_tagged_case_one_member",                   .Error,   "a 'case' label selects one member; [help] declare each member under its own 'case'"},
    {.SemaErrTaggedCaseNotConst,                   "sema_err_tagged_case_not_const",                    .Error,   "a 'case' label needs a constant value of the tag '{type}'"},
    {.SemaErrTaggedCaseDuplicate,                  "sema_err_tagged_case_duplicate",                    .Error,   "tag value '{value}' already selects a member of this union"},
    {.SemaErrTaggedMemberWithoutCase,              "sema_err_tagged_member_without_case",               .Error,   "member '{sym}' of a tagged union needs a 'case' label naming the tag values that select it"},
    {.SemaErrTaggedPayloadUnproven,                "sema_err_tagged_payload_unproven",                  .Error,   "access to payload '{sym}' needs a proof that its case is the active one; [help] handle the active case with 'switch' or 'is'. Assert it only when a different case would break an invariant"},
    {.SemaErrTaggedCaseAlreadyProven,              "sema_err_tagged_case_already_proven",               .Error,   "'{tok}' asserts the active case of payload '{sym}', which is already proven here; [help] remove '{tok}'"},
    {.SemaErrTaggedCaseNoPayload,                  "sema_err_tagged_case_no_payload",                   .Error,   "case '{value}' has no payload to initialize; [help] write the case without braces"},
    {.SemaErrTaggedCaseNeedsPayload,               "sema_err_tagged_case_needs_payload",                .Error,   "case '{value}' needs a payload, because '{sym}' has no default value; [help] initialize it with braces after the case"},
    {.SemaErrTaggedUnionLiteral,                   "sema_err_tagged_union_literal",                     .Error,   "a tagged union is built from one of its cases; [help] name the case with a leading dot, followed by its payload in braces when it has one"},
    {.SemaErrTaggedConstantCase,                   "sema_err_tagged_constant_case",                     .Error,   "this constant tagged union holds case '{value}', so payload '{sym}' is not active"},
    {.SemaErrTaggedIsSubject,                      "sema_err_tagged_is_subject",                        .Error,   "'is' followed by a leading-dot case needs a tagged union, found '{type}'"},
    {.SemaErrTaggedCaseScalarPayload,              "sema_err_tagged_case_scalar_payload",               .Error,   "case '{value}' holds a single value in its braces, found {count}"},
    {.SemaErrMembershipSubject,                    "sema_err_membership_subject",                      .Error,   "cannot test membership of a value of type '{type}'"},
    {.SemaErrMembershipItemNotConst,               "sema_err_membership_item_not_const",               .Error,   "membership item needs a compile-time constant"},
    {.SemaErrSwitchInvalidType,                    "sema_err_switch_invalid_type",                      .Error,   "cannot switch on values of type '{type}'"},
    {.SemaErrSwitchCaseNotConst,                   "sema_err_switch_case_not_const",                    .Error,   "switch case value is not constant; [help] use a compile-time constant case value"},
    {.SemaErrSwitchDynamicCase,                    "sema_err_switch_dynamic_case",                      .Error,   "dynamic case needs a type, optionally followed by 'as <identifier>'"},
    {.SemaErrSwitchCaseDuplicate,                  "sema_err_switch_case_duplicate",                    .Error,   "duplicate constant case value '{value}'; [help] remove the duplicate case, or make one case conditional with 'where'"},
    {.SemaErrSwitchMultipleDefault,                "sema_err_switch_multiple_default",                  .Error,   "multiple default cases in the same switch; [help] keep only one unconditional 'default' case"},
    {.SemaErrSwitchCompleteEnumNotExhaustive,      "sema_err_switch_complete_enum_not_exhaustive",      .Error,   "switch on enum '{type}' is not exhaustive; [help] add the missing enum cases and give each its intended behavior"},
    {.SemaErrSwitchExtensibleNeedsDefault,         "sema_err_switch_extensible_needs_default",          .Error,   "switch on extensible enum '{type}' needs a 'default' outside the enum's module; [help] add a 'default' case for other values and remove '#complete' if present"},
    {.SemaErrSwitchCompleteHasDefault,             "sema_err_switch_complete_has_default",              .Error,   "'#complete' switch cannot have a default case; [help] remove 'default', or remove '#complete'"},
    {.SemaErrFallthroughOutsideSwitchCase,         "sema_err_fallthrough_outside_switch_case",          .Error,   "'fallthrough' is used outside a switch case; [help] use 'fallthrough' only as the last statement of a switch case"},
    {.SemaErrFallthroughNotLastStmt,               "sema_err_fallthrough_not_last_stmt",                .Error,   "'fallthrough' is not the last statement of a switch case; [help] move 'fallthrough' to the end of the case"},
    {.SemaErrFallthroughInLastCase,                "sema_err_fallthrough_in_last_case",                 .Error,   "'fallthrough' is used in the last switch case; [help] remove it, because there is no next case"},
    {.SemaErrReturnValueInVoid,                    "sema_err_return_value_in_void",                     .Error,   "cannot return a value from void function '{sym}'; [help] remove the value, or give the function a return type"},
    {.SemaErrReturnValueInVoid,                    "sema_err_return_value_in_void",                     .Error,   "cannot return a value from a void function; [help] remove the value, or give the function a return type"},
    {.SemaErrReturnValueInRunBlock,                "sema_err_return_value_in_run_block",                .Error,   "a '#run' block cannot return a value; [help] remove the value, or compute it with a '#run' expression instead"},
    {.SemaErrDefinedByCondition,                   "sema_err_defined_by_condition",                     .Error,   "'#defined' cannot ask about '{tok}' here, because a condition of this module declares it; [help] test what that condition tests, or declare '{tok}' without a condition"},
    {.SemaErrRunSharedVariable,                    "sema_err_run_shared_variable",                      .Error,   "'#run' cannot change '{tok}', which a '#run' of another file uses, because files have no order; [help] move both '#run' to one file, or give the variable one writer"},
    {.SemaErrReturnMissingValue,                   "sema_err_return_missing_value",                     .Error,   "return statement is missing a value for function returning '{requested-type}'; [help] return a value of type '{requested-type}', or change the function return type to 'void'"},
    {.SemaErrReturnValueMustBeUsed,                "sema_err_return_value_must_be_used",                .Error,   "unused return value from call to '{sym}'; [help] use the result, or write 'discard' at this call if ignoring it is intentional"},
    {.SemaErrReturnValueMustBeUsed,                "sema_err_return_value_must_be_used",                .Error,   "unused return value; [help] use the result, or write 'discard' at this call if ignoring it is intentional"},
    {.SemaErrUnusedVariable,                       "sema_err_unused_variable",                          .Error,   "unused variable '{sym}'; [help] remove it (keep a needed initializer as 'discard <value>'), or write '_' in its binding position"},
    {.SemaErrUnusedParameter,                      "sema_err_unused_parameter",                         .Error,   "unused parameter '{sym}'; [help] name it '_', or keep the name with 'discard {sym}'"},
    {.SemaErrMissingReturn,                        "sema_err_missing_return",                           .Error,   "function '{sym}' can reach its end without returning a '{requested-type}'; [help] return a '{requested-type}' value on the path shown"},
    {.SemaErrMissingReturn,                        "sema_err_missing_return",                           .Error,   "the function can reach its end without returning a '{requested-type}'; [help] return a '{requested-type}' value on the path shown"},
    {.SemaErrImplNotStruct,                        "sema_err_impl_not_struct",                          .Error,   "implementation block needs a struct, but '{sym}' is {a-sym-fam}; [help] name a struct after 'impl'"},
    {.SemaErrTooManyArguments,                     "sema_err_too_many_arguments",                       .Error,   "call to '{sym}' accepts {what}, found {value}"},
    {.SemaErrTooManyArguments,                     "sema_err_too_many_arguments",                       .Error,   "call accepts {what}, found {value}"},
    {.SemaErrNoReceiver,                           "sema_err_no_receiver",                              .Error,   "'{sym}' does not accept a receiver; [help] call it without the value and its dot, or through the type that declares it"},
    {.SemaErrTooFewArguments,                      "sema_err_too_few_arguments",                        .Error,   "call to '{sym}' is missing required parameter '{param}'; it needs {what}, found {value}"},
    {.SemaErrTooFewArguments,                      "sema_err_too_few_arguments",                        .Error,   "call to '{sym}' needs {what}, found {value}"},
    {.SemaErrTooFewArguments,                      "sema_err_too_few_arguments",                        .Error,   "call needs {what}, found {value}"},
    {.SemaErrNotCallable,                          "sema_err_not_callable",                             .Error,   "'{sym}' cannot be called because it is {a-sym-fam}; [help] use a function or lambda"},
    {.SemaErrNotCallable,                          "sema_err_not_callable",                             .Error,   "expression of type '{type}' cannot be called; [help] use a function or lambda"},
    {.SemaErrNotCallable,                          "sema_err_not_callable",                             .Error,   "expression is not callable; [help] use a function or lambda"},
    {.SemaErrNoOverloadMatch,                      "sema_err_no_overload_match",                        .Error,   "no overload of '{sym}' accepts the supplied arguments"},
    {.SemaErrNoOverloadMatch,                      "sema_err_no_overload_match",                        .Error,   "no overload accepts the supplied arguments"},
    {.SemaErrEmptyArrayLiteral,                    "sema_err_empty_array_literal",                      .Error,   "array literal has no element to infer from; [help] add an element, or provide explicit type context elsewhere"},
    {.SemaErrNullableMemberAccess,                 "sema_err_nullable_member_access",                   .Error,   "member access through '{type}' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant"},
    {.SemaErrNullableDeref,                        "sema_err_nullable_deref",                           .Error,   "cannot dereference '{type}', which can still be null; [help] test the pointer against null before dereferencing. Use '!' only when null would break an invariant"},
    {.SemaErrNullableIndex,                        "sema_err_nullable_index",                           .Error,   "cannot index a '{type}' value that can still be null; [help] test the indexed value against null before indexing. Use '!' only when null would break an invariant"},
    {.SemaErrNullableCall,                         "sema_err_nullable_call",                            .Error,   "cannot call a '{type}' value that can still be null; [help] test the function value against null before calling. Use '!' only when null would break an invariant"},
    {.SemaErrBoolTestNotNullable,                  "sema_err_bool_test_not_nullable",                   .Error,   "a pointer in a condition tests whether it is null, but '{type}' can never be null; [help] test the pointed value with 'deref', or declare the pointer nullable with 'maybe' if absence is the question"},
    {.SemaErrBoolTestNotNullableAbsence,           "sema_err_bool_test_not_nullable_absence",           .Error,   "{a-type-fam} in a condition tests whether it is null, but '{type}' can never be null; [help] declare it nullable with 'maybe' if absence is the question"},
    {.SemaErrBoolTestNotNullableEmptiness,         "sema_err_bool_test_not_nullable_emptiness",         .Error,   "{a-type-fam} in a condition tests whether its data is null, but '{type}' can never be null; [help] compare '.count' against 0 for emptiness, or declare it nullable with 'maybe' if absence is the question"},
    {.SafetyErrDivisionZero,                       "safety_err_division_zero",                          .Error,   "division by zero"},
    {.SafetyErrIntegerOverflow,                    "safety_err_integer_overflow",                       .Error,   "integer overflow"},
    {.SafetyErrNegativeShift,                      "safety_err_negative_shift",                         .Error,   "shift amount is negative"},
    {.SafetyErrLargeShift,                         "safety_err_large_shift",                            .Error,   "shift amount is not below the bit width of the shifted value"},
    {.SafetyErrInvalidArgument,                    "safety_err_invalid_argument",                       .Error,   "argument to '{sym}' is outside its accepted domain"},
    {.SafetyErrRuntime,                            "safety_err_runtime",                                .Error,   "{because}"},
    {.SanityErrDivisionZero,                       "sanity_err_division_zero",                          .Error,   "the divisor is provably zero on this path; [help] handle the zero case before dividing or taking the remainder"},
    {.SanityErrOutOfBounds,                        "sanity_err_out_of_bounds",                          .Error,   "memory access starts outside the variable's storage; [help] check the index and offset against the original allocation before accessing it"},
    {.SanityErrIntegerOverflow,                    "sanity_err_integer_overflow",                       .Error,   "signed division of the minimum value by -1 overflows; [help] handle the minimum value before dividing it or taking its remainder by -1"},
    {.SanityErrInvalidArgument,                    "sanity_err_invalid_argument",                       .Error,   "argument to 'Swag.{sym}' is outside its domain; [help] pass an argument that satisfies this domain: {what}"},
    {.SanityErrNullDeref,                          "sanity_err_null_deref",                             .Error,   "cannot dereference a null pointer; [help] handle the null case before dereferencing, or obtain a live address on this path"},
    {.SanityErrNullCall,                           "sanity_err_null_call",                              .Error,   "cannot call a null function pointer; [help] handle the null case before calling, or assign a function on this path"},
    {.SanityErrUseAfterMove,                       "sanity_err_use_after_move",                         .Error,   "cannot read a moved-from value; [help] assign the value before reading it"},
    {.SanityErrWriteAfterMove,                     "sanity_err_write_after_move",                       .Error,   "cannot write through a pointer into moved-from storage; [help] rebind the pointer before writing through it"},
    {.SanityErrBorrowEscape,                       "sanity_err_borrow_escape",                          .Error,   "the value of '{cast}' can refer to storage of this function, and escapes through {what}; [help] convert it to a type known at compile time, or copy the data"},
    {.SanityErrBorrowEscape,                       "sanity_err_borrow_escape",                          .Error,   "borrowed data from local variable '{sym}' escapes through {what}; [help] copy the data or keep '{sym}' alive longer"},
    {.SanityErrBorrowOwningCast,                   "sanity_err_borrow_owning_cast",                     .Error,   "'opSet' retains borrowed storage in the owning type '{type}'; [help] copy the borrowed data in 'opSet' before storing it"},
    {.SanityErrBorrowScopeEscape,                  "sanity_err_borrow_scope_escape",                    .Error,   "destination '{value}' outlives the storage it borrows from '{sym}'; [help] declare '{sym}' in a scope that outlives '{value}', or copy the data"},
    {.SanityErrBorrowTemporary,                    "sanity_err_borrow_temporary",                       .Error,   "borrowed data from a temporary value escapes through {what}; [help] keep the owner in a scope that outlives the borrow, or return or store an owned copy"},
    {.SanityErrBorrowMaterialized,                 "sanity_err_borrow_materialized",                    .Error,   "borrowed data backed by function-local storage escapes through {what}; [help] copy the data into caller-owned storage"},
    {.SanityErrContextEscape,                      "sanity_err_context_escape",                         .Error,   "'Swag.setContext' stores a pointer to local variable '{sym}' beyond its frame; [help] save the previous context, then restore it with 'defer Swag.setContext(prev)'"},
    {.SanityErrUseAfterFree,                       "sanity_err_use_after_free",                         .Error,   "cannot dereference a pointer to released memory; [help] handle the null case before dereferencing, or obtain a live address on this path"},
    {.SanityWarnPossibleUseAfterFree,              "sanity_warn_possible_use_after_free",               .Warning, "pointer may refer to released memory; [help] move the dereference before any release, or keep the allocation live on every path reaching it"},
    {.SanityErrDoubleFree,                         "sanity_err_double_free",                            .Error,   "cannot free a pointer to released memory; [help] remove the repeated release, or assign a live allocation before freeing the pointer"},
    {.SanityErrReturnReleased,                     "sanity_err_return_released",                        .Error,   "cannot return a pointer to released memory; [help] return a live allocation, or read the value out before the release"},
    {.SanityErrFreeBorrowed,                       "sanity_err_free_borrowed",                          .Error,   "cannot free data borrowed from local variable '{sym}'; [help] allocate owned heap storage before calling 'free'"},
    {.SanityErrFreeGlobal,                         "sanity_err_free_global",                            .Error,   "cannot free a pointer to global storage; [help] release only a pointer the allocator returned"},
    {.SanityErrBorrowInvalidated,                  "sanity_err_borrow_invalidated",                     .Error,   "'{value}' structurally modifies '{sym}' while '{what}' refers to its storage; [help] take a new view after '{value}', or copy the data before changing '{sym}', with '#copy deref' when '{what}' is a pointer"},
    {.SanityErrCollectionMutated,                  "sanity_err_collection_mutated",                     .Error,   "'{value}' structurally modifies '{sym}' during its iteration; [help] break out of the loop before calling '{value}', or apply the changes after iteration"},
    {.SanityNotePointerReleasedHere,               "sanity_note_pointer_released_here",                 .Note,    "memory release originates here"},
    {.SemaNoteBorrowSourceDeclaredHere,            "sema_note_borrow_source_declared_here",             .Note,    "borrow source '{sym}' is declared here"},
    {.SemaNoteBorrowTemporaryHere,                 "sema_note_borrow_temporary_here",                   .Note,    "the temporary value is created here"},
    {.SemaNoteBorrowDestinationDeclaredHere,       "sema_note_borrow_destination_declared_here",        .Note,    "destination '{value}' is declared here"},
    {.SanityNoteMoveOrigin,                        "sanity_note_move_origin",                           .Note,    "move of '{sym}' originates here"},
    {.SemaNoteBorrowTakenHere,                     "sema_note_borrow_taken_here",                       .Note,    "'{sym}' takes its view here"},
    {.SemaNoteBorrowPropagatedThrough,             "sema_note_borrow_propagated_through",               .Note,    "the borrow is propagated through '{sym}'"},
    {.SemaNoteBorrowReadHere,                      "sema_note_borrow_read_here",                        .Note,    "'{sym}' is read here"},
    {.SemaNoteIterationSourceHere,                 "sema_note_iteration_source_here",                   .Note,    "'{sym}' is being iterated here"},
    {.SemaErrAssertionEffect,                     "sema_err_assertion_effect",                        .Error,   "an operand of 'Swag.assert' has an observable effect; [help] perform the operation before the assertion and pass its result"},
    {.SemaErrAssertFailed,                         "sema_err_assert_failed",                            .Error,   "assertion does not hold{because}"},
    {.SemaErrCheckFailed,                          "sema_err_check_failed",                             .Error,   "check does not hold{because}"},
    {.SemaNoteSignedUnsigned,                      "sema_note_signed_unsigned",                         .Note,    "value is negative, but the target type is unsigned"},
    {.SemaNoteCastExplicit,                        "sema_note_cast_explicit",                           .Note,    "consider an explicit cast if this conversion is intentional"},
    {.SemaNoteOtherDefinition,                     "sema_note_other_definition",                        .Note,    "previous definition of '{tok}' is here"},
    {.SemaNoteDeclaredByCondition,                 "sema_note_declared_by_condition",                   .Note,    "'{tok}' is declared under a condition here"},
    {.SemaNoteOtherRun,                            "sema_note_other_run",                               .Note,    "this '#run' uses '{tok}'"},
    {.SemaNotePreviousCaseValue,                   "sema_note_previous_case_value",                     .Note,    "previous case value is here"},
    {.SemaNotePreviousDefaultCase,                 "sema_note_previous_default_case",                   .Note,    "previous default case is here"},
    {.SemaNoteSwitchMissContinues,                 "sema_note_switch_miss_continues",                   .Note,    "this switch does not guarantee a matching case, so control can reach the end of the function"},
    {.SemaNoteSwitchMissingEnumValue,              "sema_note_switch_missing_enum_value",               .Note,    "missing enum value '{value}'"},
    {.SemaNoteCyclicInferredReturn,                "sema_note_cyclic_inferred_return",                  .Note,    "the return type of '{tok}' is inferred from its expression body, which depends on '{tok}' itself; [help] declare the return type of '{tok}'"},
    {.SemaNoteConstantDeclaredHere,                "sema_note_constant_declared_here",                  .Note,    "constant '{sym}' is declared here"},
    {.SemaNoteLetVariableDeclaredHere,             "sema_note_let_variable_declared_here",              .Note,    "'let' variable '{sym}' is declared here"},
    {.SemaNoteFunctionDeclaredHere,                "sema_note_function_declared_here",                  .Note,    "function '{sym}' is declared here"},
    {.SemaNoteFunctionDeclaredHere,                "sema_note_function_declared_here",                  .Note,    "the enclosing '{what}' block starts here"},
    {.SemaNoteFunctionReturnTypeDeclaredHere,      "sema_note_function_return_type_declared_here",      .Note,    "function return type '{requested-type}' is declared here"},
    {.SemaNoteOperandHasType,                      "sema_note_operand_has_type",                        .Note,    "operand has type '{type}'"},
    {.SemaNotePointerOperandHasType,               "sema_note_pointer_operand_has_type",                .Note,    "pointer operand has type '{type}'"},
    {.SemaNoteZeroDivisorHere,                     "sema_note_zero_divisor_here",                       .Note,    "divisor lane {index} is zero"},
    {.SemaNoteZeroDivisorHere,                     "sema_note_zero_divisor_here",                       .Note,    "zero divisor is here"},
    {.SemaNoteNegativeShiftAmountHere,             "sema_note_negative_shift_amount_here",              .Note,    "negative shift amount is here"},
    {.SemaNoteLargeShiftAmountHere,                "sema_note_large_shift_amount_here",                 .Note,    "shift amount is here"},
    {.SemaNoteOverloadCandidateFailed,             "sema_note_overload_candidate_failed",               .Note,    "candidate '{sym}' stops here: {what}"},
    {.SemaNoteParameterDeclaredHere,               "sema_note_parameter_declared_here",                 .Note,    "parameter '{param}' of '{sym}' is declared here"},
    {.SemaErrNotSupported,                         "sema_err_not_supported",                            .Error,   "{what} is not supported yet by this compiler"},
    {.SemaErrParallelGpu,                          "sema_err_parallel_gpu",                             .Error,   "'parallel for #gpu' needs {what}"},
    {.SemaErrShaderRefused,                        "sema_err_shader_refused",                           .Error,   "a shader cannot have {what}"},
    {.SemaErrShaderAttributeMoved,                 "sema_err_shader_attribute_moved",                   .Error,   "'{sym}' is no longer an attribute; [help] write '{what}' instead"},
    {.SemaErrShaderNotNamed,                       "sema_err_shader_not_named",                         .Error,   "'Swag.shaderOf' needs the name of a function that has a shader stage attribute"},
    {.SemaErrShaderStage,                          "sema_err_shader_stage",                             .Error,   "the binding needs a '{expected}' shader, but the entry point has stage '{what}'"},
    {.SemaErrShaderLink,                           "sema_err_shader_link",                              .Error,   "cannot link fragment input at location {value}: {what}"},
    {.SemaErrShaderPushType,                       "sema_err_shader_push_type",                        .Error,   "the binding gives push constants of type '{type}', but the shader needs '{requested-type}'"},
    {.SemaErrFunctionNotCalled,                    "sema_err_function_not_called",                      .Error,   "'{sym}' is a function, and only a call gives its value; [help] call it, as in '{sym}()'"},
    {.SemaErrDefiniteInitFieldUse,                 "sema_err_definite_init_field_use",                  .Error,   "field '{value}' of '{sym}' may be observed before it is definitely initialized; [help] assign it on every path before this use"},
    {.SemaErrDefiniteInitUse,                      "sema_err_definite_init_use",                        .Error,   "'{sym}' may be observed before it is definitely initialized; [help] assign it on every path before this use"},
    {.SemaErrAttributeUsage,                       "sema_err_attribute_usage",                          .Error,   "'{sym}' does not accept {what}; [help] move the attribute onto a declaration it accepts, or widen its 'Swag.AttrUsage'"},
    {.SemaErrInvalidOffsetof,                      "sema_err_invalid_offsetof",                         .Error,   "'#offsetof' cannot be applied to '{sym}' because it is {a-sym-fam}, not a local variable, parameter, or struct field reference; [help] pass a variable or field name directly"},
    {.SemaErrInvalidOffsetof,                      "sema_err_invalid_offsetof",                         .Error,   "'#offsetof' cannot compute an offset for this expression; [help] pass a local variable, parameter, or struct field reference directly"},
    {.SemaErrUsingMemberType,                      "sema_err_using_member_type",                        .Error,   "'using' needs a struct value or pointer-to-struct, found '{type}'; [help] use a struct member, or a pointer to a struct"},
    {.SemaErrUsingNotScope,                        "sema_err_using_not_scope",                          .Error,   "'using' needs a namespace, struct, or enum, but '{sym}' is neither; [help] name a namespace, struct, or enum, or declare 'using' on a struct field"},
    {.SemaErrCatchAsNamesVariable,                 "sema_err_catch_as_names_variable",                  .Error,   "'as' gives the error a new name, but '{tok}' already names a variable; [help] write 'into {tok}' to retain the error in it, or choose another name"},
    {.SemaErrCatchFallbackWithoutResult,           "sema_err_catch_fallback_without_result",            .Error,   "the 'catch' operand has no result for 'orelse' to replace; [help] remove the 'orelse' value"},
    {.SemaErrCatchHandlerNeedsExit,                "sema_err_catch_handler_needs_exit",                 .Error,   "'catch' handler can finish without a result; [help] leave the handler with 'return', 'fail', 'break', or 'continue', or use 'orelse <value>'"},
    {.SemaErrCatchOwnerNotErrorVariable,           "sema_err_catch_owner_not_error_variable",           .Error,   "'catch ... into' needs a 'Swag.Error' variable to store the error, found '{type}'; [help] declare 'var saved: Swag.Error' and write 'into saved'"},
    {.SemaErrCatchValueNeedsFallback,              "sema_err_catch_value_needs_fallback",               .Error,   "value-producing 'catch' needs an explicit fallback for its '{type}' result; [help] add 'orelse <value>' or a handler that leaves the surrounding flow, or write 'discard catch' to ignore the result"},
    {.SemaErrDeferFailConflict,                    "sema_err_defer_fail_conflict",                      .Error,   "'#fail' and '#nofail' select opposite exit paths and cannot be combined; [help] keep '#fail' to run the statement only when the scope fails, '#nofail' only when it does not, or neither to always run it"},
    {.SemaErrErrorMgmtOperandNotFallible,          "sema_err_error_mgmt_operand_not_fallible",          .Error,   "'{tok}' needs a fallible expression or block; [help] apply it to a call to a function declared with 'fail', or to a block that contains one"},
    {.SemaErrFailOutsideFallibleContext,           "sema_err_fail_outside_fallible_context",            .Error,   "'fail' cannot propagate an error out of this '{what}' block; [help] handle the error here, or move the operation into a function declared with 'fail'"},
    {.SemaErrFailOutsideFallibleContext,           "sema_err_fail_outside_fallible_context",            .Error,   "'fail' can only be used in a context that can propagate errors; [help] declare the enclosing function with 'fail', or handle the error here"},
    {.SemaErrFallibleCallRequiresHandler,          "sema_err_fallible_call_requires_handler",           .Error,   "call to fallible function '{sym}' needs 'try', 'catch', 'expect', or 'assume'; [help] use 'try' to propagate from a 'fail' function, 'catch' to recover locally, or 'expect' to stop on error"},
    {.SemaErrFallibleCastRequiresHandler,          "sema_err_fallible_cast_requires_handler",           .Error,   "a dynamic cast needs 'try', 'catch', 'expect', or 'assume'; [help] handle the conversion error, or use 'assume cast' when compatibility is an established invariant"},
    {.SemaErrPropagateNeedsFail,                   "sema_err_propagate_needs_fail",                     .Error,   "'Swag.Propagate' needs a function that can fail; [help] declare '{sym}' with 'fail', or remove the attribute"},
    {.SemaErrTryOutsideFallibleContext,            "sema_err_try_outside_fallible_context",             .Error,   "'try' cannot propagate an error out of this '{what}' block; [help] use 'catch' to handle the error here, or 'expect' to stop on error"},
    {.SemaErrTryOutsideFallibleContext,            "sema_err_try_outside_fallible_context",             .Error,   "'try' can only be used in a context that can propagate errors; [help] declare the enclosing function with 'fail', or handle the error here with 'catch' or 'expect'"},
    {.SemaErrCompilerError,                        "sema_err_compiler_error",                           .Error,   "compile-time error: {because}"},
    {.SemaErrCompilerPanic,                        "sema_err_compiler_panic",                           .Error,   "compiler panic: {because}"},
    {.SemaErrConstantStorageNotStatic,             "sema_err_constant_storage_not_static",              .Error,   "cannot materialize this compile-time value because it points outside static storage; [help] copy the needed data into a fixed-size array in '#run'"},
    {.SemaNoteNotConstant,                         "sema_note_not_constant",                            .Note,    "'{sym}' is not a compile-time constant (it is {a-sym-fam})"},
    {.SemaNoteNotConstant,                         "sema_note_not_constant",                            .Note,    "this subexpression is not a compile-time constant"},
    {.SemaWarnUnreachableCode,                     "sema_warn_unreachable_code",                        .Warning, "unreachable code; [help] remove it, or move it before the statement that stops the flow"},
    {.SemaWarnAssertInTest,                        "sema_warn_assert_in_test",                          .Warning, "'Swag.assert' states a program invariant, which a safety setting can remove; [help] state what the test verifies with 'Swag.require', or with 'Swag.check' to let it go on"},
    {.SemaWarnRedundantTry,                        "sema_warn_redundant_try",                           .Warning, "'try' is implied in '{sym}', which has 'Swag.Propagate'; [help] remove 'try'"},
    {.SemaWarnCompilerWarning,                     "sema_warn_compiler_warning",                        .Warning, "compile-time warning: {because}"},
    {.SemaNoteFlowStopsHere,                       "sema_note_flow_stops_here",                         .Note,    "the flow of the block stops here"},
    {.SemaErrFunctionWhereFailed,                  "sema_err_function_where_failed",                    .Error,   "cannot use function '{sym}' because its 'when' constraint evaluated to false; [help] choose arguments or generic parameters that satisfy the constraint"},
    {.SemaErrFunctionWhereNotBool,                 "sema_err_function_where_not_bool",                  .Error,   "'when' constraint for function '{sym}' produces '{type}', not 'bool'; [help] return 'bool' from the constraint expression"},
    {.SemaErrFunctionWhereNotConst,                "sema_err_function_where_not_const",                 .Error,   "function '{sym}' has a 'when' constraint that is not a compile-time constant; [help] make the constraint depend only on generic parameters and other compile-time values"},
    {.SemaErrFunctionConditionUse,                 "sema_err_function_condition_use",                   .Error,   "function '{sym}' has a condition on its arguments, which {what} cannot check; [help] test the condition in the body in place of asking for it with 'where'"},
    {.SemaErrGenericFunctionInstantiationFailed,   "sema_err_generic_function_instantiation_failed",    .Error,   "cannot instantiate generic function '{sym}': {what}"},
    {.SemaErrGenericFunctionInstantiationFailed,   "sema_err_generic_function_instantiation_failed",    .Error,   "cannot instantiate generic function '{sym}' from the provided arguments"},
    {.SemaErrGenericParameterNotDeduced,           "sema_err_generic_parameter_not_deduced",            .Error,   "cannot deduce generic parameter '{value}' from the provided arguments; [help] specify '{value}' explicitly, or pass an argument that determines it"},
    {.SemaErrClausePlace,                          "sema_err_clause_place",                             .Error,   "clause '{tok}' needs a parameter, a global, or a field of one"},
    {.SemaErrClausePlace,                          "sema_err_clause_place",                             .Error,   "clause 'ends' needs a place or a group, and '{sym}' is a function; [help] name what the function ends"},
    {.SemaErrClauseLevel,                          "sema_err_clause_level",                             .Error,   "clause '{tok}' needs a name"},
    {.SemaErrClauseEffect,                         "sema_err_clause_effect",                            .Error,   "clause '{tok}' accepts {values}, found '{value}'"},
    {.SemaErrClauseConstReceiver,                  "sema_err_clause_const_receiver",                    .Error,   "a 'const' method cannot end what its receiver holds; [help] remove 'const' from the method, or this clause"},
    {.SemaErrClauseApart,                          "sema_err_clause_apart",                             .Error,   "'apart from' needs parameters, and not the one that has what ends"},
    {.SemaErrClauseApart,                          "sema_err_clause_apart",                             .Error,   "no clause 'ends' names '{sym}'; [help] name before 'apart from' what the function ends"},
    {.SemaErrGroupUse,                             "sema_err_group_use",                                .Error,   "group '{sym}' can only be named by a clause 'ends'"},
    {.SemaErrGroupClause,                          "sema_err_group_clause",                             .Error,   "group '{sym}' only accepts clauses 'ends any', and 'ends' with another group"},
    {.SemaErrGroupShape,                           "sema_err_group_shape",                              .Error,   "group '{sym}' does not accept {what}; [help] keep its name, its clauses and an empty body"},
    {.SemaErrGroupShape,                           "sema_err_group_shape",                              .Error,   "group '{sym}' needs a clause 'ends any'"},
    {.SemaErrGroupCircle,                          "sema_err_group_circle",                             .Error,   "group '{sym}' lists itself"},
    {.SemaErrGenericStructMissingArg,              "sema_err_generic_struct_missing_arg",               .Error,   "generic struct '{sym}' needs a generic argument for '{value}'; [help] add it to the specialization, or give '{value}' a default in the struct"},
    {.SemaErrGenericStructNeedsArgs,               "sema_err_generic_struct_needs_args",                .Error,   "generic struct '{sym}' needs generic arguments to be the type of a value; [help] specialize it with its generic arguments"},
    {.SemaErrGenericStructTooManyArgs,             "sema_err_generic_struct_too_many_args",             .Error,   "generic struct '{sym}' accepts {what}, found {value}; [help] remove the extra generic arguments"},
    {.SemaErrGenericStructWhereFailed,             "sema_err_generic_struct_where_failed",              .Error,   "cannot instantiate generic struct '{sym}' because its 'when' constraint evaluated to false; [help] choose generic arguments that satisfy the constraint"},
    {.SemaErrGenericStructWhereNotBool,            "sema_err_generic_struct_where_not_bool",            .Error,   "'when' constraint for generic struct '{sym}' produces '{type}', not 'bool'; [help] return 'bool' from the constraint expression"},
    {.SemaErrGenericStructWhereNotConst,           "sema_err_generic_struct_where_not_const",           .Error,   "generic struct '{sym}' has a 'when' constraint that is not a compile-time constant; [help] make the constraint depend only on generic parameters and other compile-time values"},
    {.SemaErrGenericTypeDeductionConflict,         "sema_err_generic_type_deduction_conflict",          .Error,   "cannot deduce generic parameter '{value}': argument {index} has type '{requested-type}', but argument {prev-index} previously deduced '{type}'; [help] make the argument types agree, or specify '{value}' explicitly"},
    {.SemaErrGenericTypeDeductionConflict,         "sema_err_generic_type_deduction_conflict",          .Error,   "cannot deduce generic parameter '{value}': conflicting argument types '{type}' and '{requested-type}'"},
    {.SemaErrGenericValueDeductionConflict,        "sema_err_generic_value_deduction_conflict",         .Error,   "cannot deduce generic parameter '{value}': argument {index} implies value {right}, but argument {prev-index} previously deduced {left}; [help] make the argument values agree, or specify '{value}' explicitly"},
    {.SemaErrGenericValueDeductionConflict,        "sema_err_generic_value_deduction_conflict",         .Error,   "cannot deduce generic parameter '{value}': conflicting argument values {left} and {right}"},
    {.SemaNoteGenericContext,                      "sema_note_generic_context",                         .Note,    "while checking generic {generic-sym-fam} '{generic-sym}' with {generic-values}"},
    {.SemaNoteGenericInstantiatedWith,             "sema_note_generic_instantiated_with",               .Note,    "generic arguments: {values}"},
    {.SemaNoteGenericPreviousDeduction,            "sema_note_generic_previous_deduction",              .Note,    "generic parameter '{value}' was previously deduced from argument {prev-index} here"},
    {.SemaNotePreviousNamedArgument,               "sema_note_previous_named_argument",                 .Note,    "previous argument for '{value}' is here"},
    {.SemaNoteGenericRequestedHere,                "sema_note_generic_requested_here",                  .Note,    "this specialization originates here"},
    {.SemaNoteGenericWhereDeclaredHere,            "sema_note_generic_where_declared_here",             .Note,    "the constraint '{value}' is declared here"},
    {.SemaErrCannotCopyNocopy,                     "sema_err_cannot_copy_nocopy",                       .Error,   "cannot copy a value of type '{type}', because its member type '{requested-type}' is marked '#[Swag.NoCopy]'; [help] transfer ownership with '#move'"},
    {.SemaErrCannotCopyNocopy,                     "sema_err_cannot_copy_nocopy",                       .Error,   "cannot copy a value of non-copyable type '{type}'; [help] transfer ownership with '#move', or remove '#[Swag.NoCopy]' from the type"},
    {.SemaErrCannotCopySignal,                     "sema_err_cannot_copy_signal",                       .Error,   "cannot copy a value of type '{type}', because its signal '{requested-type}' keeps its callbacks with this object; [help] transfer ownership with '#move', or connect the callbacks again on the new owner"},
    {.SemaErrCannotCopySignal,                     "sema_err_cannot_copy_signal",                       .Error,   "cannot copy signal '{type}', because its callbacks belong to the object that owns it; [help] connect the callbacks again on the new owner"},
    {.SemaErrCannotCopyOwning,                     "sema_err_cannot_copy_owning",                       .Error,   "cannot copy a value of type '{type}', because its member type '{requested-type}' owns what its 'opDrop' releases; [help] transfer ownership with '#move', or define 'opPostCopy' on '{requested-type}' to state what a copy owns"},
    {.SemaErrCannotCopyOwning,                     "sema_err_cannot_copy_owning",                       .Error,   "cannot copy a value of type '{type}', because it owns what its 'opDrop' releases; [help] transfer ownership with '#move', or define 'opPostCopy' to state what a copy owns"},
    {.SemaErrDefiniteInitDrop,                     "sema_err_definite_init_drop",                       .Error,   "'{sym}' may be dropped before it is definitely initialized; [help] initialize it on every path before this assignment or exit"},
    {.SemaErrFwdNotCopyable,                       "sema_err_fwd_not_copyable",                         .Error,   "cannot copy a value of non-copyable type '{type}' into a '#fwd' parameter; [help] pass the value with '#move'"},
    {.SemaErrMoveArgNotCopyable,                   "sema_err_move_arg_not_copyable",                    .Error,   "cannot copy a value of non-copyable type '{type}' into a '#move' parameter; [help] pass the value with '#move'"},
    {.SemaErrMoveArgParamNotMove,                  "sema_err_move_arg_param_not_move",                  .Error,   "cannot pass a '#move' argument to a pointer parameter; [help] remove '#move' from the argument, or declare the parameter type with '#move'"},
    {.SemaErrMoveSourceNoDefault,                  "sema_err_move_source_no_default",                   .Error,   "cannot consume a value of type '{type}' with '#move' because its moved-from source has 'opDrop' and needs explicit initialization; [help] give every required field a valid default, or avoid this ownership transfer"},
    {.SemaErrRelocateModifierConflict,             "sema_err_relocate_modifier_conflict",               .Error,   "'#relocate' cannot be combined with '#move' or '#nodrop'; [help] '#relocate' already implies an uninitialized target and an abandoned source"},
    {.SemaErrSpecOpSignature,                      "sema_err_spec_op_signature",                        .Error,   "signature of operator overload '{tok}' does not match its contract"},
    {.SemaNoteExpectedSignature,                   "sema_note_expected_signature",                      .Note,    "expected signature: '{value}'"},
    {.SemaErrMoveRefTypeContext,                   "sema_err_move_ref_type_context",                    .Error,   "move type '{type}' is only allowed as a function parameter type; [help] declare the parameter type with '#move', and pass the value with '#move' at the call site"},
    {.SemaErrMoveRefTypeContext,                   "sema_err_move_ref_type_context",                    .Error,   "a '#move' type is only allowed as a function parameter type; [help] declare the parameter type with '#move', and pass the value with '#move' at the call site"},
    {.SemaErrSpecOpOutsideImpl,                    "sema_err_spec_op_outside_impl",                     .Error,   "operator overload '{tok}' is outside a struct implementation block; [help] declare it inside the struct's 'impl' block"},
    {.SemaErrFieldReadonly,                        "sema_err_field_readonly",                           .Error,   "field '{sym}' of '{type}' is read-only outside the type that declares it; [help] read it here, and write it from an 'impl {type}' or through a public method"},
    {.SemaErrInterfaceMethodNotImplemented,        "sema_err_interface_method_not_implemented",         .Error,   "struct '{what}' does not implement method '{sym}' of interface '{value}'; [help] implement '{sym}' in this block, or give it a default body in the interface"},
    {.SemaErrImplMethodNotInInterface,             "sema_err_impl_method_not_in_interface",             .Error,   "'{sym}' is marked 'impl', but interface '{value}' has no method '{sym}'; [help] check the method name, or remove 'impl' to declare an ordinary method"},
    {.SemaErrImplMethodSignatureMismatch,          "sema_err_impl_method_signature_mismatch",           .Error,   "'{sym}' does not match the signature of interface method '{value}.{sym}'; [help] give it the same parameters and return type as the interface method"},
    {.SemaNoteInterfaceMethodDeclaredHere,         "sema_note_interface_method_declared_here",          .Note,    "interface method '{sym}' is declared here"},
    {.SemaErrInterfaceAlreadyImplemented,          "sema_err_interface_already_implemented",            .Error,   "interface '{sym}' is already implemented for struct '{what}'; [help] remove the duplicate implementation"},
    {.SemaErrImplOutsideModules,                   "sema_err_impl_outside_modules",                     .Error,   "interface '{sym}' and struct '{what}' both come from other modules, where nobody would know this implementation; [help] move it to the module of the interface or of the struct, or implement '{sym}' for a struct of this module that has a '{what}'"},
    {.SemaNoteOtherImplementation,                 "sema_note_other_implementation",                    .Note,    "previous implementation is here"},
    {.SemaErrImplNotInterface,                     "sema_err_impl_not_interface",                       .Error,   "implementation block needs an interface, but '{sym}' is {a-sym-fam}; [help] name an interface in the implementation header"},
    {.SemaErrMethodImplOutsideInterface,           "sema_err_method_impl_outside_interface",            .Error,   "modifier 'impl' needs an interface implementation block; [help] move the method into 'impl <Interface> for <Type>', or remove 'impl' to declare an ordinary method"},
    {.SemaErrSpecOpInImplFor,                      "sema_err_spec_op_in_impl_for",                      .Error,   "operator overload '{tok}' cannot be declared in an interface implementation block; [help] declare it in the struct's own 'impl' block instead"},
    {.SemaErrInterfaceBaseNotStruct,               "sema_err_interface_base_not_struct",                .Error,   "the base of interface '{sym}' needs a struct, found '{type}'"},
    {.SemaErrInterfaceBaseNotEmbedded,             "sema_err_interface_base_not_embedded",              .Error,   "interface '{sym}' needs its implementations to start with '{requested-type}', but '{type}' does not; [help] embed '{requested-type}' as the first field of '{type}' with 'using'"},
    {.SemaErrCannotCastToInterface,                "sema_err_cannot_cast_to_interface",                 .Error,   "argument {index} for call to '{sym}' cannot cast from '{type}' to interface '{requested-type}', because the struct does not implement it; [help] implement '{requested-type}' for '{type}', or use a different type"},
    {.SemaErrCannotCastToInterface,                "sema_err_cannot_cast_to_interface",                 .Error,   "cannot cast from '{type}' to interface '{requested-type}', because the struct does not implement it; [help] implement '{requested-type}' for '{type}', or use a different type"},
    {.SemaErrAttributeInlineMacroMixinConflict,    "sema_err_attribute_inline_macro_mixin_conflict",    .Error,   "'Swag.Inline', 'Swag.Macro', and 'Swag.Mixin' are mutually exclusive"},
    {.SemaErrAttributeInlineNoinlineConflict,      "sema_err_attribute_inline_noinline_conflict",       .Error,   "'Swag.Inline' and 'Swag.NoInline' cannot be used together"},
    {.SemaErrArgumentNeedsName,                    "sema_err_argument_needs_name",                      .Error,   "parameter '{value}' of '{sym}' needs a named argument; [help] write '{value}: <value>'"},
    {.SemaErrBlockAfterCallNotCode,                "sema_err_block_after_call_not_code",                .Error,   "cannot pass this block to the preceding call, because the call takes no trailing code block; [help] write 'scope { ... }' to open a scope"},
    {.SemaErrCodeTypeRestricted,                   "sema_err_code_type_restricted",                     .Error,   "type '{type}' can only be used as a parameter of a #[Swag.Macro] or #[Swag.Mixin] function; [help] move it to a macro or mixin parameter"},
    {.SemaErrInjectBindingUnknown,                 "sema_err_inject_binding_unknown",                   .Error,   "unknown '#inject' binding '{sym}': the injected code declares no matching '#code' parameter; [help] declare the parameter in the '#code(...)' signature, or fix the binding name"},
    {.SemaErrMoveArgMacro,                         "sema_err_move_arg_macro",                           .Error,   "a '#move' parameter of a macro or mixin needs an explicit '#move' argument; [help] pass the value with '#move'"},
    {.SemaErrMoveArgMacroValue,                    "sema_err_move_arg_macro_value",                     .Error,   "a '#move' argument to a macro or mixin needs a '#move' parameter; [help] remove '#move' from the argument, or declare the parameter type with '#move'"},
    {.SemaErrTooManyAliases,                       "sema_err_too_many_aliases",                         .Error,   "too many call-site aliases: expected at most {count}, found {value}; [help] remove the extra aliases, or declare more alias slots"},
    {.SemaErrInjectRequiresCode,                   "sema_err_inject_requires_code",                     .Error,   "'#inject' needs a value of type '#code', found '{type}'; [help] pass a '#code' value or captured code fragment"},
    {.SemaErrLocalFunctionExpansionParameter,      "sema_err_local_function_expansion_parameter",       .Error,   "local function cannot reference parameter '{sym}' of the function being expanded; [help] pass the value as an argument of the local function"},
    {.SemaErrLocalFunctionOuterScopeVariable,      "sema_err_local_function_outer_scope_variable",      .Error,   "local function cannot reference outer-scope variable '{sym}'; [help] use a closure expression if you need to capture outer locals"},
    {.SemaErrClosureCaptureDuplicate,              "sema_err_closure_capture_duplicate",                .Error,   "closure capture '{sym}' is specified more than once"},
    {.SemaErrClosureCaptureInvalid,                "sema_err_closure_capture_invalid",                  .Error,   "cannot capture '{sym}' because it is {a-sym-fam}, not a variable from an outer scope"},
    {.SemaErrClosureCaptureInvalid,                "sema_err_closure_capture_invalid",                  .Error,   "closure capture needs a variable from an outer scope"},
    {.SemaErrClosureCaptureLifecycle,              "sema_err_closure_capture_lifecycle",                .Error,   "cannot capture a value of type '{type}' by value because it defines 'opDrop', 'opPostCopy', or 'opPostMove'; [help] take it with '#move', or capture it by reference with 'ref' if the source outlives the closure"},
    {.SemaErrClosureCaptureLetByRef,               "sema_err_closure_capture_let_by_ref",               .Error,   "cannot capture 'let' variable '{sym}' by reference; [help] remove 'ref' to capture it by value, or declare it with 'var'"},
    {.SemaErrClosureCaptureMissing,                "sema_err_closure_capture_missing",                  .Error,   "closure does not capture outer variable '{sym}'; [help] capture it by value with 'func|{sym}| ...', or use 'ref {sym}' when the closure needs to modify the outer variable"},
    {.SemaErrClosureCaptureMissing,                "sema_err_closure_capture_missing",                  .Error,   "closure does not capture this outer-scope identifier"},
    {.SemaErrClosureCaptureMoveParallel,           "sema_err_closure_capture_move_parallel",            .Error,   "a 'parallel for' cannot take '{sym}' with '#move', because several tasks run its body; [help] capture it by reference with 'ref'"},
    {.SemaErrClosureCaptureNocopy,                 "sema_err_closure_capture_nocopy",                   .Error,   "cannot capture a value of non-copyable type '{type}'; [help] take it with '#move', or capture it by reference with 'ref' if the source outlives the closure"},
    {.SemaErrClosureCaptureTooLarge,               "sema_err_closure_capture_too_large",                .Error,   "closure capture of type '{type}' exceeds the fixed capture buffer size of {value} bytes"},
    {.SemaErrClosureCaptureVarByRef,               "sema_err_closure_capture_var_by_ref",               .Error,   "capture '{sym}' is already writable because 'ref' captures the source variable itself; [help] remove 'var', or remove 'ref' to give the closure a writable copy"},
    {.SemaErrClosureCaptureVarByRef,               "sema_err_closure_capture_var_by_ref",               .Error,   "a capture taken by reference is already writable; [help] remove 'var', or remove 'ref' to give the closure a writable copy"},
    {.SemaErrReductionInvalid,                     "sema_err_reduction_invalid",                        .Error,   "the '{operation}' reduction needs a u32 variable"},
    {.SemaErrReductionRead,                        "sema_err_reduction_read",                           .Error,   "this can only be '{sym} = Swag.{operation}({sym}, value)' in the loop; [help] read '{sym}' after the loop"},
    {.SemaErrReductionInvalid,                     "sema_err_reduction_invalid",                        .Error,   "'{tok}' cannot join the parts of a reduction; [help] use '+', '&', '|', '^', 'min' or 'max'"},
    {.SemaErrReductionInvalid,                     "sema_err_reduction_invalid",                        .Error,   "'{sym}' of type '{type}' cannot be reduced, since its result could change with the order of the parts; [help] reduce an integer, or keep one part for each index and join them after the loop"},
    {.SemaErrReductionInvalid,                     "sema_err_reduction_invalid",                        .Error,   "only a 'parallel for' has parts to reduce; [help] capture the variable by reference with 'ref'"},
    {.SemaErrReductionRead,                        "sema_err_reduction_read",                           .Error,   "this can only be '{sym} {tok}= value' in the loop, since '{sym}' only has the part of some indices; [help] read '{sym}' after the loop"},
    {.SemaErrAssignToCapture,                      "sema_err_assign_to_capture",                        .Error,   "cannot assign to read-only capture '{sym}'; [help] capture it with 'func|var {sym}|' to give the closure a writable copy, or with 'func|ref {sym}|' to write the outer variable"},
    {.SemaErrCaptureReceiver,                      "sema_err_capture_receiver",                         .Error,   "'{receiver-fn}' changes its receiver, which the read-only capture '{sym}' holds; [help] capture it with 'func|var {sym}|' to give the closure a writable copy"},
    {.SemaErrCaptureByRef,                         "sema_err_capture_by_ref",                           .Error,   "cannot capture the read-only capture '{sym}' by reference; [help] remove 'ref', or capture it in the closure around with 'func|var {sym}|'"},
    {.SemaErrAssignToCapture,                      "sema_err_assign_to_capture",                        .Error,   "cannot assign to a read-only capture; [help] capture it with 'var' to give the closure a writable copy, or with 'ref' to write the outer variable"},
    {.SemaErrUnusedCapture,                        "sema_err_unused_capture",                           .Error,   "unused closure capture '{sym}'; [help] remove it from the capture list"},
    {.SemaErrInstanceFieldNeedsReceiver,           "sema_err_instance_field_needs_receiver",            .Error,   "instance field '{sym}' of '{type}' needs a receiver, but this {what} has none; [help] capture the receiver with 'func|me|' and read 'me.{sym}'"},
    {.SemaErrInstanceFieldNeedsReceiver,           "sema_err_instance_field_needs_receiver",            .Error,   "instance field '{sym}' of '{type}' needs a receiver, but this function has none; [help] declare the function with 'mtd', or read the field through a '{type}' value"},
    {.SemaErrLambdaParameterCount,                 "sema_err_lambda_parameter_count",                   .Error,   "lambda parameter count is {value}, but its expected function type requires {count}; [help] make the parameter lists agree"},
    {.SemaErrLambdaParameterTypeNotInferred,       "sema_err_lambda_parameter_type_not_inferred",       .Error,   "cannot infer the type of this lambda parameter; [help] write its type or give the lambda a function type"},
    {.SemaNotePreviousCapture,                     "sema_note_previous_capture",                        .Note,    "previous capture of '{tok}' is here"},
    {.SemaNoteCaptureSourceDeclaredHere,           "sema_note_capture_source_declared_here",            .Note,    "outer-scope variable '{sym}' is declared here"},
    {.SemaNoteCaptureDeclaredHere,                 "sema_note_capture_declared_here",                   .Note,    "capture '{sym}' is declared here"},
    {.SemaNoteCaptureReadOnly,                     "sema_note_capture_read_only",                       .Note,    "capture '{sym}' is read-only; [help] capture it with 'func|var {sym}|' to write it"},
    {.SemaNoteExpansionInvokedHere,                "sema_note_expansion_invoked_here",                  .Note,    "{what} '{sym}' was expanded from this call"},
    {.SemaErrAttributePropagateMacroMixinConflict, "sema_err_attribute_propagate_macro_mixin_conflict", .Error,   "'Swag.Propagate' conflicts with 'Swag.Macro' and 'Swag.Mixin'; [help] remove 'Swag.Propagate': a macro or mixin body follows the error handling of the code it expands into"},
    {.SemaErrForeignCannotHaveBody,                "sema_err_foreign_cannot_have_body",                 .Error,   "a function marked with '#[Swag.Foreign]' cannot have a body"},
    {.SemaErrForeignInvalidCallconv,               "sema_err_foreign_invalid_callconv",                 .Error,   "'#[Swag.Foreign]' does not support this calling convention; [help] use 'Swag.CallConv.C', 'Swag.CallConv.WindowsX64', or 'Swag.CallConv.Swag'"},
    {.SemaErrForeignNeedsModule,                   "sema_err_foreign_needs_module",                     .Error,   "'#[Swag.Foreign]' needs a module; only a generated module API takes it from the file it belongs to; [help] name the library or module the function comes from"},
    {.SemaErrCallingConventionInvalidCallconv,     "sema_err_calling_convention_invalid_callconv",      .Error,   "'#[Swag.CallingConvention]' does not support this calling convention; [help] use 'Swag.CallConv.C', 'Swag.CallConv.WindowsX64', or 'Swag.CallConv.Swag'"},
    {.SemaErrNoreturnReachesEnd,                   "sema_err_noreturn_reaches_end",                     .Error,   "function '{sym}' is marked '#[Swag.NoReturn]', but can reach its end; [help] call a terminating function on the path shown, or remove '#[Swag.NoReturn]' if the function can return"},
    {.SemaErrNoreturnReachesEnd,                   "sema_err_noreturn_reaches_end",                     .Error,   "the function is marked '#[Swag.NoReturn]', but can reach its end; [help] call a terminating function on the path shown, or remove '#[Swag.NoReturn]' if the function can return"},
    {.SemaErrNoreturnReturn,                       "sema_err_noreturn_return",                          .Error,   "'return' cannot leave function '{sym}', because it is marked '#[Swag.NoReturn]'; [help] call a terminating function here, or remove '#[Swag.NoReturn]' if callers can receive control again"},
    {.SemaErrNoreturnReturn,                       "sema_err_noreturn_return",                          .Error,   "'return' cannot leave a function marked '#[Swag.NoReturn]'; [help] call a terminating function here, or remove '#[Swag.NoReturn]' if callers can receive control again"},
    {.SemaErrNoreturnReturnType,                   "sema_err_noreturn_return_type",                     .Error,   "'#[Swag.NoReturn]' needs a function without a return type, found '{type}'; [help] remove the return type, since no caller ever receives a result"},
    {.SemaNoteFunctionContinues,                   "sema_note_function_continues",                      .Note,    "the function can reach its end from here"},
    {.SemaNoteLoopBreakContinues,                  "sema_note_loop_break_continues",                    .Note,    "taking this 'break' leaves the loop and can reach the end of the function"},
    {.SemaNoteConditionFalseContinues,             "sema_note_condition_false_continues",               .Note,    "when this condition is false, the function can reach its end"},
    {.SemaNoteLoopFinishesContinues,               "sema_note_loop_finishes_continues",                 .Note,    "when this loop finishes, control can reach the end of the function"},
    {.SemaNoteSwitchCaseContinues,                 "sema_note_switch_case_continues",                   .Note,    "this case can leave the switch and reach the end of the function"},
    {.SemaNoteBindingMatchContinues,               "sema_note_binding_match_continues",                 .Note,    "when this binding succeeds, the function can reach its end"},
    {.SemaNoteBindingMissContinues,                "sema_note_binding_miss_continues",                  .Note,    "when this binding or its guard does not match, the function can reach its end"},
    {.SemaNoteConditionTrueContinues,              "sema_note_condition_true_continues",                .Note,    "when this condition is true, the function can reach its end"},
    {.SemaErrRangeEmptyOpSlice,                    "sema_err_range_empty_op_slice",                     .Error,   "'opSlice' receives an inclusive upper bound and cannot represent the empty range {left} until {right}; [help] guard the empty case before slicing"},
    {.SemaErrSpecOpUnknown,                        "sema_err_spec_op_unknown",                          .Error,   "unknown operator overload '{tok}'"},
    {.SemaNoteSpecOpReserved,                      "sema_note_spec_op_reserved",                        .Note,    "function names starting with 'op' followed by an uppercase letter are reserved for operator overloading"},
    {.SemaErrCallerLocationDefaultOnly,            "sema_err_caller_location_default_only",             .Error,   "'#callerlocation' can only be used as the direct default value of a function parameter"},
    {.SemaErrInvalidLocation,                      "sema_err_invalid_location",                         .Error,   "'#location' cannot be applied to this expression because it does not name a symbol; [help] pass a variable, function, type, namespace, or enum value name"},
    {.SemaErrBoolTestLateSlot,                     "sema_err_bool_test_late_slot",                      .Error,   "a 'late' slot has type '{type}', which can never be null, so this condition does not ask whether the slot was set; [help] compare the slot with null"},
    {.SemaErrLateNotField,                         "sema_err_late_not_field",                           .Error,   "'late' can only qualify a struct field or a global variable; [help] give a local or parameter a safe initial value instead"},
    {.SemaErrTlsNotGlobal,                         "sema_err_tls_not_global",                           .Error,   "'{word}' can only qualify a global variable; [help] move the declaration to global storage, or remove '{word}'"},
    {.SemaErrGroupSharedInit,                      "sema_err_group_shared_init",                        .Error,   "a 'groupshared' variable cannot have an initial value, because no invocation of the workgroup comes first; [help] write it after the declaration, then wait for the workgroup"},
    {.SemaErrTlsGlobalWithDrop,                    "sema_err_tls_global_with_drop",                     .Error,   "'tls' does not accept type '{type}', because its per-thread copy is released without running 'opDrop'; [help] store a type with no drop lifecycle, and manage the resource explicitly"},
    {.SemaErrLateWithInitializer,                  "sema_err_late_with_initializer",                    .Error,   "a 'late' field cannot have an initializer; [help] 'late' means the field starts unset and receives its value later: remove the initializer or the modifier"},
    {.SemaErrLateBadType,                          "sema_err_late_bad_type",                            .Error,   "'late' needs a non-null nullable-capable type, not '{type}'; [help] use a pointer, slice, string, interface or function type without 'maybe'"},
    {.SemaErrLateReadNeverSet,                     "sema_err_late_read_never_set",                      .Error,   "'late' field '{value}' of '{sym}' is read here, but no path assigns it first; [help] assign the field before this read, or compare it with null"},
    {.SemaErrNotAttribute,                         "sema_err_not_attribute",                            .Error,   "'{sym}' cannot be used as an attribute; it is {a-sym-fam}"},
    {.SemaErrAttributeRepeated,                    "sema_err_attribute_repeated",                       .Error,   "attribute '{sym}' is already applied here; [help] remove the repeated attribute"},
    {.SemaErrInvalidAttributeParameterType,        "sema_err_invalid_attribute_parameter_type",         .Error,   "parameter type '{type}' is not allowed in an attribute; [help] use bool, char, string, integer, float, rune, enum, typeinfo, type, or a typed variadic of one of those"},
    {.SemaErrOwnsNeedsPointer,                     "sema_err_owns_needs_pointer",                       .Error,   "'Swag.Owns' needs a pointer, or a list of pointers, but '{sym}' has type '{type}'; [help] remove the attribute: a value field already lives and dies with its struct"},
    {.SemaErrOwnsNeedsDrop,                        "sema_err_owns_needs_drop",                          .Error,   "'Swag.Owns' on '{sym}' needs an 'opDrop' in '{type}' to release what the field owns; [help] declare 'opDrop' and release the pointee there, or remove the attribute"},
    {.SemaErrOwnsNeedsRelease,                     "sema_err_owns_needs_release",                       .Error,   "'Swag.Owns' on '{sym}' needs a method in '{type}' that says 'drops {type}'; [help] declare in the interface the method that releases its object, with 'where ends me' and 'where drops {type}'"},
    {.SemaErrViewNeedsReference,                   "sema_err_view_needs_reference",                     .Error,   "'Swag.View' needs a field that can refer to something, but '{sym}' has type '{type}'; [help] remove the attribute"},
    {.SemaErrUpNeedsMaybePointer,                  "sema_err_up_needs_maybe_pointer",                   .Error,   "'Swag.Up' needs a 'maybe *T' field, but '{sym}' has type '{type}'; [help] declare it 'maybe': nothing owns the object at first"},
    {.SemaErrTrustedNeedsReason,                   "sema_err_trusted_needs_reason",                     .Error,   "'Swag.{sym}' needs a text that says what its callers answer for"},
    {.SemaErrTrustedNeedsReason,                   "sema_err_trusted_needs_reason",                     .Error,   "'Swag.Trusted' needs a text that says why this code is right"},
    {.SemaErrNeedsTrustPlace,                      "sema_err_needs_trust_place",                        .Error,   "'{tok}' cannot need trust, since the language calls it without its name; [help] put 'Swag.NeedsTrust' on a function that is called by its name"},
    {.SemaErrNeedsTrustPlace,                      "sema_err_needs_trust_place",                        .Error,   "'{sym}' needs trust, and the method of '{value}' that it implements does not say so; [help] put 'Swag.NeedsTrust' on the method of the interface too"},
    {.SemaErrOperatorAttributeInvalidOperator,     "sema_err_operator_attribute_invalid_operator",      .Error,   "'Swag.Operators' cannot generate operator overload '{value}'; [help] generated operators are limited to 'opEquals' and 'opCompare'"},
    {.SemaErrOperatorGenerationDuplicate,          "sema_err_operator_generation_duplicate",            .Error,   "cannot generate operator overload '{spec-op}' for type '{decl-sym}' because an overload is already declared"},
    {.SemaErrOperatorGenerationFieldUnsupported,   "sema_err_operator_generation_field_unsupported",    .Error,   "cannot generate operator overload '{spec-op}' for type '{decl-sym}' because field '{sym}' does not support it"},
    {.SemaNoteAttributeDeclaredUsage,              "sema_note_attribute_declared_usage",                .Note,    "the attribute declares what it accepts here"},
    {.SemaErrStaticSwitchCaseDuplicate,            "sema_err_static_switch_case_duplicate",             .Error,   "duplicate static case value '{value}'; [help] remove the duplicate case value"},
    {.SemaErrStaticSwitchMultipleDefault,          "sema_err_static_switch_multiple_default",           .Error,   "static switch has more than one 'default' section; [help] keep one 'default' section"},
    {.SemaErrMissingEnumValue,                     "sema_err_missing_enum_value",                       .Error,   "enum value '{tok}' needs an explicit initializer for underlying type '{type}'; [help] assign a value to '{tok}'"},
    {.SemaErrDowncastDynamic,                      "sema_err_downcast_dynamic",                         .Error,   "cannot downcast a pointer to '{type}' because it has no dynamic identity; [help] mark that struct or a by-value 'using' parent with '#[Swag.DynCast]'"},
    {.SemaErrDynamicLayout,                        "sema_err_dynamic_layout",                           .Error,   "cannot overlap storage containing a '#[Swag.DynCast]' struct; [help] keep those fields in separate storage"},
    {.SemaErrErasedParamBoundNotStruct,            "sema_err_erased_param_bound_not_struct",            .Error,   "the bound of erased generic parameter '{value}' needs a struct, found '{type}'"},
    {.SemaErrErasedParamForged,                    "sema_err_erased_param_forged",                      .Error,   "cannot convert '{type}' to '{requested-type}', because an erased parameter can only hold an object its caller passed; [help] use a value the function received with that type, or write an explicit 'cast' if this object is the caller's"},
    {.SemaErrErasedParamInStruct,                  "sema_err_erased_param_in_struct",                   .Error,   "erased generic parameter '{value}' can only be declared by a function; [help] declare '{value}' without 'is', or move the erasure to the functions that use the struct"},
    {.SemaErrErasedParamNotBound,                  "sema_err_erased_param_not_bound",                   .Error,   "erased generic parameter '{value}' needs a struct that starts with '{requested-type}', found '{type}'; [help] embed '{requested-type}' as the first field of '{type}' with 'using'"},
    {.SemaErrErasedParamNotStruct,                 "sema_err_erased_param_not_struct",                  .Error,   "erased generic parameter '{value}' needs a struct that starts with '{requested-type}', found '{type}'"},
    {.SemaErrSwitchCaseEnumValueRequiresDot,       "sema_err_switch_case_enum_value_requires_dot",      .Error,   "enum value '{sym}' needs a leading '.' in a switch case; [help] write '.{sym}'"},
    {.SemaErrStructCastFieldType,                  "sema_err_struct_cast_field_type",                   .Error,   "argument {index} for call to '{sym}' cannot cast from '{type}' to '{requested-type}'; field '{value}' has type '{opt-type}', but '{requested-type}' needs '{field-type}'"},
    {.SemaErrStructCastFieldType,                  "sema_err_struct_cast_field_type",                   .Error,   "cannot cast from '{type}' to '{requested-type}'; field '{value}' has type '{opt-type}', but '{requested-type}' needs '{field-type}'"},
    {.SemaErrSwitchBindingHasExpr,                 "sema_err_switch_binding_has_expr",                  .Error,   "a case binding needs a switch without an expression; [help] put the value in the case condition"},
    {.SemaErrArrayCastDimMismatch,                 "sema_err_array_cast_dim_mismatch",                  .Error,   "argument {index} for call to '{sym}' cannot cast from '{type}' to '{requested-type}'; source dimension is {left}, destination needs {right}"},
    {.SemaErrArrayCastDimMismatch,                 "sema_err_array_cast_dim_mismatch",                  .Error,   "cannot cast from '{type}' to '{requested-type}'; source dimension is {left}, destination needs {right}"},
    {.SemaErrArrayCastExpectedAggregateConstant,   "sema_err_array_cast_expected_aggregate_constant",   .Error,   "argument {index} for call to '{sym}' cannot cast from '{type}' to '{requested-type}', because element-wise array casts require an aggregate array constant source; [help] pass an aggregate array constant directly"},
    {.SemaErrArrayCastExpectedAggregateConstant,   "sema_err_array_cast_expected_aggregate_constant",   .Error,   "cannot cast from '{type}' to '{requested-type}', because element-wise array casts require an aggregate array constant source; [help] pass an aggregate array constant directly"},
    {.SemaErrArrayCastNumDims,                     "sema_err_array_cast_num_dims",                      .Error,   "argument {index} for call to '{sym}' cannot cast from '{type}' to '{requested-type}'; source has {count} dimensions, destination needs {value}"},
    {.SemaErrArrayCastNumDims,                     "sema_err_array_cast_num_dims",                      .Error,   "cannot cast from '{type}' to '{requested-type}'; source has {count} dimensions, destination needs {value}"},
    {.SemaErrArrayCastRequiresConstFolding,        "sema_err_array_cast_requires_const_folding",        .Error,   "argument {index} for call to '{sym}' cannot cast from '{type}' to '{requested-type}'; array element cast needs constant folding; [help] make the source a compile-time aggregate constant"},
    {.SemaErrArrayCastRequiresConstFolding,        "sema_err_array_cast_requires_const_folding",        .Error,   "cannot cast from '{type}' to '{requested-type}'; array element cast needs constant folding; [help] make the source a compile-time aggregate constant"},
    {.SemaErrAutoScopeMissingStructMember,         "sema_err_auto_scope_missing_struct_member",         .Error,   "struct '{requested-type}' has no field '{value}'"},
    {.SemaErrAutoScopeNotInnermost,                "sema_err_auto_scope_not_innermost",                 .Error,   "'{type}' is the innermost subject here and has no member '{value}'; [help] write the access with the subject that has it"},
    {.SemaErrAutoScopeCompetingMember,             "sema_err_auto_scope_competing_member",              .Error,   "'.{value}' needs an explicit subject because {left} and {right} both provide a value of type '{type}'; [help] write the intended subject before the dot, or give the 'with' target a name"},
    {.SemaErrIndexTooLarge,                        "sema_err_index_too_large",                          .Error,   "index does not fit in 64 bits"},
    {.SemaErrLiteralSuffixNeedsType,               "sema_err_literal_suffix_needs_type",                .Error,   "literal suffix '{value}' needs a target type; [help] declare the type that handles this suffix"},
    {.SemaErrMemberNeedsDeref,                     "sema_err_member_needs_deref",                       .Error,   "member '{sym}' cannot be reached through '{type}'; [help] dereference the pointer slot with 'deref' before the member access"},
    {.SemaNoteAutoScopeHint,                       "sema_note_auto_scope_hint",                         .Note,    "possible auto scope type: '{type}'"},
    {.SemaErrBadStorageType,                       "sema_err_bad_storage_type",                         .Error,   "type '{type}' cannot be used for storage; [help] use a storable type"},
    {.SemaErrBadVariadicElementType,               "sema_err_bad_variadic_element_type",                .Error,   "type '{type}' cannot be used as a typed variadic element; [help] use a storable element type"},
    {.SemaErrDecompositionDuplicateField,          "sema_err_decomposition_duplicate_field",            .Error,   "named decomposition binds field '{value}' more than once; [help] remove the duplicate field binding"},
    {.SemaErrFlagEnumPower2,                       "sema_err_flag_enum_power_2",                        .Error,   "enum flag value cannot be deduced from non-power-of-two value {value}"},
    {.SemaErrModuleSetupOnlyDirective,             "sema_err_module_setup_only_directive",              .Error,   "'{tok}' can only be used in the module setup file; [help] move it to the file passed with '--module-file'"},
    {.SemaErrReadonlyOnPrivate,                    "sema_err_readonly_on_private",                      .Error,   "'private' already restricts writes to the declaring type; [help] remove 'readonly', or write 'internal readonly' to keep reads inside the module"},
    {.SemaErrReservedSwagNs,                       "sema_err_reserved_swag_ns",                         .Error,   "namespace '{tok}' is reserved"},
    {.SemaErrReturntypeOutsideFunction,            "sema_err_returntype_outside_function",              .Error,   "'#returntype' can only be used inside a function"},
    {.SemaErrReturntypeUnknownReturnType,          "sema_err_returntype_unknown_return_type",           .Error,   "'#returntype' cannot be used before the function return type is known; [help] add an explicit return type before using '#returntype'"},
    {.SemaErrRunExprVoid,                          "sema_err_run_expr_void",                            .Error,   "a '#run' expression cannot have type 'void'; [help] use '#run' as a statement, or make it return a value"},
    {.SemaErrDynamicCastModifier,                  "sema_err_dynamic_cast_modifier",                    .Error,   "a dynamic cast does not accept '#bit', '#wrap', or '#unconst'; [help] use 'try cast', 'expect cast', or 'assume cast' to specify how to handle conversion errors"},
    {.SemaErrInvalidMkanyPtr,                      "sema_err_invalid_mkany_ptr",                        .Error,   "'Swag.makeAny' needs a pointer to '{requested-type}' or 'void', found '{type}'; [help] pass a matching pointer, or cast it to a void pointer"},
    {.SemaErrInvalidType,                          "sema_err_invalid_type",                             .Error,   "expression has type '{type}', but this context needs '{requested-type}'"},
    {.SemaErrLiteralTooBig,                        "sema_err_literal_too_big",                          .Error,   "literal '{value}' overflows all native types"},
    {.SemaErrNotnullOperandFunction,               "sema_err_notnull_operand_function",                 .Error,   "'{tok}' needs a value that can be null, but '{value}' is a function; [help] remove '{tok}' to call the function, or write its generic arguments between braces after '!'"},
    {.SemaErrNullableLocalContract,                "sema_err_nullable_local_contract",                  .Error,   "'{sym}' is declared nullable, but it can never hold null; [help] every value it receives is non-null: remove 'maybe'"},
    {.SemaErrNullableReturnContract,               "sema_err_nullable_return_contract",                 .Error,   "the return type is nullable, but no return path can produce null; [help] remove 'maybe' from the return type, or return null where it is meant to happen"},
    {.SemaErrRecordDuplicateField,                 "sema_err_record_duplicate_field",                   .Error,   "record construction already initializes field '{value}'; [help] remove the duplicate initializer"},
    {.SemaErrRuntimeUsesCompilerOnlySymbol,        "sema_err_runtime_uses_compiler_only_symbol",        .Error,   "runtime function '{what}' cannot reference compile-time-only {sym-fam} '{sym}'"},
    {.SemaNoteCompilerOnlySymbol,                  "sema_note_compiler_only_symbol",                    .Note,    "compile-time-only {sym-fam} '{sym}' is declared here"},
    {.SemaNoteOverloadCandidateTooManyArguments,   "sema_note_overload_candidate_too_many_arguments",   .Note,    "candidate '{sym}' stops here: accepts {what}, found {value}"},
    {.SemaNoteOverloadCandidateTooFewArguments,    "sema_note_overload_candidate_too_few_arguments",    .Note,    "candidate '{sym}' stops here: parameter '{param}' has no argument; needs {what}, found {value}"},
    {.SemaNoteOverloadCandidateTooFewArguments,    "sema_note_overload_candidate_too_few_arguments",    .Note,    "candidate '{sym}' stops here: needs {what}, found {value}"},
    {.SemaNoteOverloadCandidateArgumentType,       "sema_note_overload_candidate_argument_type",        .Note,    "candidate '{sym}' stops here: parameter '{param}' needs '{requested-type}', but argument {index} has type '{type}'"},
    {.SemaNoteOverloadCandidateArgumentType,       "sema_note_overload_candidate_argument_type",        .Note,    "candidate '{sym}' stops here: argument {index} has type '{type}', but the parameter needs '{requested-type}'"},
    {.SemaNoteTooManyOverloads,                    "sema_note_too_many_overloads",                      .Note,    "... and {value} more overloads"},
    {.SemaNoteCouldBe,                             "sema_note_could_be",                                .Note,    "could refer to {a-sym-fam} '{sym}'"},
    {.SemaNoteCouldBe,                             "sema_note_could_be",                                .Note,    "could be"},
    {.SemaNoteAvailableEnumValues,                 "sema_note_available_enum_values",                   .Note,    "available enum values: {values}"},
    {.SemaNoteAvailableStructFields,               "sema_note_available_struct_fields",                 .Note,    "available fields: {values}"},
    {.SemaNoteRequiredStructFieldDeclaredHere,     "sema_note_required_struct_field_declared_here",     .Note,    "required field '{value}' is declared here"},
    {.SemaNoteAvailableNamedArguments,             "sema_note_available_named_arguments",               .Note,    "available named arguments: {values}"},
    {.SemaNoteCallHasNoNamedArguments,             "sema_note_call_has_no_named_arguments",             .Note,    "this call has no named parameters"},
    {.SemaHelpMissingSpecOp,                       "sema_help_missing_spec_op",                         .Help,    "operator overload '{spec-op}' is not implemented for current-module type '{decl-sym}'"},
    {.SemaErrCstStructMemberType,                  "sema_err_cst_struct_member_type",                   .Error,   "struct field type '{type}' cannot be evaluated at compile time; [help] use a field type that is known at compile time"},
    {.SemaErrSymbolPrivate,                        "sema_err_symbol_private",                           .Error,   "'{sym}' is private to file '{value}'; [help] declare it 'internal' to share it with the other files of the module"},
    {.SemaNotePrivateSymbolDeclaredHere,           "sema_note_private_symbol_declared_here",            .Note,    "private '{sym}' is declared here"},
    {.SemaErrCannotInferAggregateFieldType,        "sema_err_cannot_infer_aggregate_field_type",        .Error,   "cannot infer the type of this value in the aggregate literal; [help] provide explicit type context, for example qualify an enum value as '<Type>.value'"},
    {.SemaNotePreviousStructFieldInitializer,      "sema_note_previous_struct_field_initializer",       .Note,    "previous initializer of field '{value}' is here"},
    {.SemaNoteTemporaryCopyHere,                   "sema_note_temporary_copy_here",                     .Note,    "temporary copy of type '{type}' originates here"},
    {.SemaNoteExpressionNotAddressable,            "sema_note_expression_not_addressable",              .Note,    "this expression is not addressable"},
    {.SemaNoteEnclosingScopeHere,                  "sema_note_enclosing_scope_here",                    .Note,    "the enclosing 'scope' starts here"},
    {.SemaNoteEnumUnderlyingCast,                  "sema_note_enum_underlying_cast",                    .Note,    "the enum's underlying type is '{opt-type}'"},
    {.SemaNoteSwitchMissingEnumValueHere,          "sema_note_switch_missing_enum_value_here",          .Note,    "missing enum value is declared here"},
    {.SemaNoteAssignmentTargetHere,                "sema_note_assignment_target_here",                  .Note,    "while checking this assignment target"},
    {.SemaHelpDereferencePointerOperand,           "sema_help_dereference_pointer_operand",             .Help,    "the operand points to a '{type}': write 'deref' before it to use the value it points to"},
    {.SemaNoteUnsignedSigned,                      "sema_note_unsigned_signed",                         .Note,    "value exceeds the maximum of the signed target type"},
    {.SemaNoteCyclicDependencyLink,                "sema_note_cyclic_dependency_link",                  .Note,    "depends on '{tok}' here"},
    {.StrictErrEndedView,                          "strict_err_ended_view",                             .Error,   "'{sym}' can show storage that '{what}' ended, as far as the signature says; [help] add 'where {tok}' when the callers can prove it, or read the value before '{what}'"},
    {.StrictErrEndedView,                          "strict_err_ended_view",                             .Error,   "this view can show storage that '{what}' ended, as far as the signature says; [help] add 'where {tok}' when the callers can prove it, or read the value before '{what}'"},
    {.StrictErrEndedView,                          "strict_err_ended_view",                             .Error,   "'{field}' still shows storage that '{what}' ended when the function ends or calls another one; [help] give '{field}' another value before"},
    {.StrictErrEndedView,                          "strict_err_ended_view",                             .Error,   "'{sym}' shows storage that '{call}' ended, as far as its signature says; [help] add 'where never writes' to '{call}' if it ends nothing, or take the view again after '{call}'"},
    {.StrictErrEndedView,                          "strict_err_ended_view",                             .Error,   "this view shows storage that '{call}' ended, as far as its signature says; [help] add 'where never writes' to '{call}' if it ends nothing, or take the view again after '{call}'"},
    {.StrictErrEndedView,                          "strict_err_ended_view",                             .Error,   "'{sym}' shows storage that '{what}' ended; [help] take the view again after '{what}'"},
    {.StrictErrEndedView,                          "strict_err_ended_view",                             .Error,   "this view shows storage that '{what}' ended; [help] take the view again after '{what}'"},
    {.StrictErrEndedView,                          "strict_err_ended_view",                             .Error,   "'opDrop' cannot use a '{owner}' that can own its object: it can be ending too; [help] do this in the end of '{owner}'"},
    {.StrictErrMovedValue,                         "strict_err_moved_value",                            .Error,   "'{sym}' has no value here because it was moved; [help] give '{sym}' another value first"},
    {.StrictErrMovedValue,                         "strict_err_moved_value",                            .Error,   "'{capture}' has no value for the next call of this closure because it was moved; [help] use '{capture}' in place"},
    {.StrictErrMovedValue,                         "strict_err_moved_value",                            .Error,   "the function ends without a value in '{value}' because it was moved; [help] exchange it with another value, or make its type 'maybe'"},
    {.StrictErrMovedValue,                         "strict_err_moved_value",                            .Error,   "this releases a value of '{arg}' that was moved out, which another value owns now; [help] fill the place with '= #nodrop' before anything releases it"},
    {.StrictErrMovedValue,                         "strict_err_moved_value",                            .Error,   "this place has no value here because it was moved; [help] give it another value first"},
    {.StrictErrEscapingView,                       "strict_err_escaping_view",                          .Error,   "this view of '{sym}' leaves for a place that outlives it; [help] copy what '{sym}' has, or move '{sym}' itself"},
    {.StrictErrEscapingView,                       "strict_err_escaping_view",                          .Error,   "'{field}' can show a part of its own '{type}' after this, which only the source of '{type}' can do; [help] do it in a method of '{type}'"},
    {.StrictErrEscapingView,                       "strict_err_escaping_view",                          .Error,   "this is only a part of a '{whole}', which cannot be released without the rest; [help] give or delete the whole '{whole}'"},
    {.StrictErrEscapingView,                       "strict_err_escaping_view",                          .Error,   "this closure keeps '{param}' in {what}, and a call through its type does not say it; [help] keep the view in the function that calls the closure, or copy what '{param}' has"},
    {.StrictErrEscapingView,                       "strict_err_escaping_view",                          .Error,   "this view of the '{type}' of the thread leaves for a place that outlives it, since 'System.pushContext' installs one that ends; [help] keep it in a local variable, or copy the values that you need"},
    {.StrictErrEscapingView,                       "strict_err_escaping_view",                          .Error,   "this view leaves for a place that outlives what it shows; [help] keep an owner of its own in this place"},
    {.StrictErrEscapingView,                       "strict_err_escaping_view",                          .Error,   "'{tok}' ends before the task that uses it; [help] declare it before the group of the task"},
    {.StrictErrEscapingView,                       "strict_err_escaping_view",                          .Error,   "a task of this group can still use '{loan}', and this moves the group; [help] wait for its tasks before the move"},
    {.StrictErrEqualsCondition,                    "strict_err_equals_condition",                       .Error,   "'==' calls 'opEquals' from code that cannot prove '{value}'; [help] compare without a condition, or give the method another name"},
    {.StrictErrMissingClause,                      "strict_err_missing_clause",                         .Error,   "several tasks can run the closure '{closure}' at the same time, and the signature does not say it; [help] add 'where lends {closure}', without a group"},
    {.StrictErrMissingClause,                      "strict_err_missing_clause",                         .Error,   "'{value}' keeps '{name}', and the signature of this function does not say it; [help] add 'where <place> keeps {name}', with the fields that lead there from '{param}'"},
    {.StrictErrMissingClause,                      "strict_err_missing_clause",                         .Error,   "'{value}' needs a clause in the signature of this function; [help] add 'where {what}'"},
    {.StrictErrMissingClause,                      "strict_err_missing_clause",                         .Error,   "'{value}' keeps something far behind '{param}', which no clause can say; [help] take what is kept as a parameter of its own"},
    {.StrictErrMissingClause,                      "strict_err_missing_clause",                         .Error,   "'{sym}' has a clause '{tok}' and cannot be called through a type that does not say it; [help] call '{sym}' by its name"},
    {.StrictErrMissingClause,                      "strict_err_missing_clause",                         .Error,   "the interface says '{what}' for '{sym}', and this function does not; [help] add 'where {what}' to it"},
    {.StrictErrMissingClause,                      "strict_err_missing_clause",                         .Error,   "this takes {sym}, which is not {value} or above it as the signature says; [help] correct the clause 'locks' of the function"},
    {.StrictErrMissingClause,                      "strict_err_missing_clause",                         .Error,   "this can wait for {what}, and the signature only says {tok}; [help] name in the clause 'waits' the lowest level that the function waits for"},
    {.StrictErrMissingClause,                      "strict_err_missing_clause",                         .Error,   "'{type}' runs on executor '{value}' only; [help] call it from a function 'where on {value}', or submit it there"},
    {.StrictErrMissingClause,                      "strict_err_missing_clause",                         .Error,   "the closure of '{param}' can run after the call, and the signature does not say it; [help] add 'where <place> keeps {param}' to the function, or give the closure only to a parameter that runs it during the call"},
    {.StrictErrMissingClause,                      "strict_err_missing_clause",                         .Error,   "another task can run on this thread during this, and the signature does not say it; [help] add 'where ends {type}' to the function"},
    {.StrictErrMissingClause,                      "strict_err_missing_clause",                         .Error,   "this waits, and the signature does not say it; [help] add 'where {tok}' to the function"},
    {.StrictErrUnsaidEffect,                       "strict_err_unsaid_effect",                          .Error,   "'{value}' does not say {what}, which '{sym}' does; [help] add {values} to the method of the interface"},
    {.StrictErrUnsaidEffect,                       "strict_err_unsaid_effect",                          .Error,   "the signature of '{sym}' does not say {what}, which its body does; [help] add {values} to it"},
    {.StrictErrWrongResult,                        "strict_err_wrong_result",                           .Error,   "the result cannot show '{type}', which no clause can say for a result; [help] take what it shows as a parameter of its own"},
    {.StrictErrWrongResult,                        "strict_err_wrong_result",                           .Error,   "the new object shows '{name}', which the signature does not say; [help] add 'where result keeps {name}'"},
    {.StrictErrWrongResult,                        "strict_err_wrong_result",                           .Error,   "the result cannot show '{value}', which the signature does not say; [help] add 'where result from {value}', or 'where result keeps {value}' when the result is new"},
    {.StrictErrWrongResult,                        "strict_err_wrong_result",                           .Error,   "the new object shows the one that '{what}' returns, and no clause can say what this one shows; [help] let the new object own it"},
    {.StrictErrWrongResult,                        "strict_err_wrong_result",                           .Error,   "'{sym}' needs a clause that says which parameter its result shows; [help] add 'where result from <parameter>'"},
    {.StrictErrSharedCapture,                      "strict_err_shared_capture",                         .Error,   "this closure ends what '{value}' shows, and needs '{sym}' to lead to nothing of it, as long as it stays; [help] capture another object, or say 'apart from' in the signature of this function"},
    {.StrictErrSharedArgument,                     "strict_err_shared_argument",                        .Error,   "'{value}' needs an argument '{sym}' that leads to nothing it ends; [help] give another object, or say 'apart from' in the signature of this function"},
    {.StrictErrSharedArgument,                     "strict_err_shared_argument",                        .Error,   "this argument can show what '{value}' ends, as far as the signature says; [help] add 'where {tok}' when the callers can prove it, or copy the argument before the call"},
    {.StrictErrSharedArgument,                     "strict_err_shared_argument",                        .Error,   "this argument cannot show what '{value}' ends; [help] copy the argument before the call"},
    {.StrictErrSharedArgument,                     "strict_err_shared_argument",                        .Error,   "the call leaves '{sym}' to a task, and another argument leads to it too; [help] give storage that is apart"},
    {.StrictErrSharedArgument,                     "strict_err_shared_argument",                        .Error,   "this field cannot show what '{field}' ends through another field of the object; [help] copy the value"},
    {.StrictErrStoredCapture,                      "strict_err_stored_capture",                         .Error,   "this closure stays after the call, and '{sym}' is a {what} of this function; [help] capture its value"},
    {.StrictErrStoredCapture,                      "strict_err_stored_capture",                         .Error,   "this closure stays after the call with '{sym}', a '{type}' that can end before it; [help] capture a value, such as a number that finds the object again"},
    {.StrictErrStoredCapture,                      "strict_err_stored_capture",                         .Error,   "this closure stays after the call with '{sym}', a text or a list that can end before it; [help] capture a value, such as a number that finds it again"},
    {.StrictErrStoredCapture,                      "strict_err_stored_capture",                         .Error,   "'{param}' goes to a field that does not say that it shows something; [help] add 'where {what}' to this function, or '#[Swag.View]' to the field"},
    {.StrictErrStoredCapture,                      "strict_err_stored_capture",                         .Error,   "'{param}' goes to a field that does not say that it shows something; [help] add '#[Swag.View]' to the field, or 'where <place> keeps {param}' to this function, with the object that has the field"},
    {.StrictErrStoredCapture,                      "strict_err_stored_capture",                         .Error,   "this field does not say that it shows something, and nothing tells what the closure that goes there captured; [help] add '#[Swag.View]' to the field"},
    {.StrictErrUntrustedOperation,                 "strict_err_untrusted_operation",                    .Error,   "several tasks can run this closure at the same time, and it writes '{shared}'; [help] make it atomic, give each task its own part with a 'parallel for' over 'Swag.partsOf', or let the signature of the callee say 'lends <closure> to <group>' when one task runs it"},
    {.StrictErrUntrustedOperation,                 "strict_err_untrusted_operation",                    .Error,   "{what} is not proven here; [help] use a type that knows its bounds, such as a slice, an 'Array' or an 'Own'"},
    {.StrictErrUnmarkedPointer,                    "strict_err_unmarked_pointer",                       .Error,   "pointer field '{sym}' needs a mark that says who owns what it shows; [help] add '#[Swag.View]', or use an owner such as 'Own'"},
    {.StrictErrSealedView,                         "strict_err_sealed_view",                            .Error,   "'{sym}' keeps data of a caller, in an object that implements '{type}', which is 'Swag.SelfContained'; [help] own a copy, or remove the mark"},
    {.StrictErrPossibleCircle,                     "strict_err_possible_circle",                        .Error,   "this value can have the '{type}' that receives it inside, and nobody would release them; [help] add a field '#[Swag.Up]' to '{type}', and hold it in 'Children'"},
    {.StrictErrFunctionTooLarge,                   "strict_err_function_too_large",                     .Error,   "'{sym}' handles more places than the memory checker can follow; [help] move a part of its body to another function"},
    {.StrictErrUpOutsideChildren,                  "strict_err_up_outside_children",                    .Error,   "'{type}' has a field 'Swag.Up' and can only be held by 'Children'; [help] hold it in a field of this type"},
    {.StrictErrUnguardedStorage,                   "strict_err_unguarded_storage",                      .Error,   "'{sym}' is used without its lock '{value}'; [help] take the lock of the same object with 'Swag.scopedLock', or add 'where holds' to the function"},
    {.StrictErrUnguardedStorage,                   "strict_err_unguarded_storage",                      .Error,   "'{what}' needs the lock '{value}' of the same object; [help] take it with 'Swag.scopedLock' before the call"},
    {.StrictErrUnguardedStorage,                   "strict_err_unguarded_storage",                      .Error,   "the {what} of '{tok}' can write what others see; [help] only read there, and write after the wait"},
    {.StrictErrUnguardedStorage,                   "strict_err_unguarded_storage",                      .Error,   "'{tok}' cannot be written with a lock that others can hold too; [help] take the lock with 'Swag.scopedLock'"},
    {.StrictErrUnguardedStorage,                   "strict_err_unguarded_storage",                      .Error,   "'{sym}' is bound to executor '{type}'; [help] use it in a function 'where on {type}', or in work submitted there"},
    {.StrictErrUnguardedStorage,                   "strict_err_unguarded_storage",                      .Error,   "variable '{type}' can be written by every task; [help] make it atomic or 'tls', or guard it with 'Swag.GuardedBy'"},
    {.StrictErrUnguardedStorage,                   "strict_err_unguarded_storage",                      .Error,   "the condition of '{value}' reads what its lock does not guard; [help] read only what changes under this lock, or wait on a promise"},
    {.StrictErrUnguardedStorage,                   "strict_err_unguarded_storage",                      .Error,   "this writes what '{param}' owns, which is 'const' here, and another task can read it; [help] take '{param}' without 'const', or make what changes atomic"},
    {.StrictErrUnguardedStorage,                   "strict_err_unguarded_storage",                      .Error,   "a lock held at the start of this loop is not held when it starts again; [help] take and release each lock in one scope"},
    {.StrictErrLockOrder,                          "strict_err_lock_order",                             .Error,   "the end of '{func}' can take a lock or wait, and the owner that '{sym}' returns does not tell; [help] keep it in an owner of its own type"},
    {.StrictErrLockOrder,                          "strict_err_lock_order",                             .Error,   "'{owner}' of an allocator can run under any lock, and can only take a lock that has the level \"Swag\"; [help] add '#[Swag.Level(\"Swag\")]' to its lock, and call nothing else under it"},
    {.StrictErrLockOrder,                          "strict_err_lock_order",                             .Error,   "'{left}' is the level of the locks of the runtime, above all those of this module; [help] remove it from 'Swag.LevelOrder'"},
    {.StrictErrLockOrder,                          "strict_err_lock_order",                             .Error,   "'{right}' can take a lock, ask for memory or wait, and a lock with the level \"Swag\" is held here; [help] release this lock before"},
    {.StrictErrLockOrder,                          "strict_err_lock_order",                             .Error,   "'{name}' is an end of a channel with {value}, and it goes where the channel has {sym}; [help] give the same 'Swag.Level' to everything that holds an end of this channel"},
    {.StrictErrLockOrder,                          "strict_err_lock_order",                             .Error,   "'{what}' can take any lock, and {value} is held here; [help] call it without the lock, or say what it takes with 'where locks' or 'where never locks'"},
    {.StrictErrLockOrder,                          "strict_err_lock_order",                             .Error,   "'{type}' waits, and {value} is held here; [help] call it without the lock"},
    {.StrictErrLockOrder,                          "strict_err_lock_order",                             .Error,   "{sym} is not above {value}, which is held here; [help] take the lowest level first, or release the held lock before"},
    {.StrictErrLockOrder,                          "strict_err_lock_order",                             .Error,   "'{tok}' appears more than once in the order of the levels of this module; [help] keep one 'Swag.LevelOrder' with each level once"},
    {.StrictErrLockOrder,                          "strict_err_lock_order",                             .Error,   "'{type}' gives back a lock that is not the last one taken; [help] release the other locks before the wait"},
    {.StrictErrLockOrder,                          "strict_err_lock_order",                             .Error,   "this can wait for executor '{value}', which runs it; [help] submit the rest of the work, and do not wait for it"},
    {.StrictErrLockOrder,                          "strict_err_lock_order",                             .Error,   "'{tok}' waits here while the function has '{param}', and who sends to both channels can wait for a place in the other one; [help] send the values of both sources through one channel, or receive from each one in its own task"},
    {.StrictErrLockOrder,                          "strict_err_lock_order",                             .Error,   "this can wait, and another task can wait for '{param}'; [help] give its value or end it before, move '{param}' to another task, or give levels to the two channels"},
    {.StrictErrLockOrder,                          "strict_err_lock_order",                             .Error,   "'{name}' goes back to the caller, and another task can wait for it; [help] give its value, or move '{name}' to a variable, which ends it with the function"},
    {.StrictErrLockOrder,                          "strict_err_lock_order",                             .Error,   "an error can end where a lock is held, and the end of '{what}' can take one or wait; [help] add 'where never locks' to what it runs, or give an error that owns less"},
    {.StrictErrLockOrder,                          "strict_err_lock_order",                             .Error,   "an error can end where a lock is held, and nothing tells what the end of this 'any' does; [help] give a value of a known type, or the error of a 'catch'"},
    {.StrictErrUnboundedWait,                      "strict_err_unbounded_wait",                         .Error,   "'{sym}' waits without a limit of time for what no task owes; [help] use the function with a time limit"},
    {.StrictErrUnboundedWait,                      "strict_err_unbounded_wait",                         .Error,   "'{type}' waits for the other parts of a barrier, which no task owes; [help] start the next step after the 'join' of a group, or give each result by a promise"},
    {.StrictErrEffect,                             "strict_err_effect",                                 .Error,   "{what} conflicts with clause 'never {value}'"},
    {.StrictErrEffect,                             "strict_err_effect",                                 .Error,   "this takes {sym} in a function that never locks; [help] remove the call, or the clause 'never locks'"},
    {.StrictErrEffect,                             "strict_err_effect",                                 .Error,   "the end of '{value}' can write what others see, and the owner that '{sym}' returns does not tell; [help] keep it in an owner of its own type"},
    {.StrictErrUntrustedOperation,                 "strict_err_untrusted_operation",                    .Error,   "field '{sym}' of '{type}' goes with the block '{value}', which has no bound, and only the functions of this type can write it here; [help] make it 'readonly', and write it by a method of '{type}'"},
    {.StrictErrUntrustedOperation,                 "strict_err_untrusted_operation",                    .Error,   "'{sym}' is dangerous to call: {reason}; [help] call a function that proves it, or that takes a type which knows its bounds"},
    {.StrictErrUntrustedOperation,                 "strict_err_untrusted_operation",                    .Error,   "the bytes of '{type}' leave the function, and a caller cannot tell whose they are; [help] take the view of the numbers as a parameter"},
    {.StrictErrUntrustedOperation,                 "strict_err_untrusted_operation",                    .Error,   "'{sym}' takes or releases a lock by hand; [help] use 'Swag.scopedLock', which releases it at the end of the scope"},
    {.StrictErrUntrustedOperation,                 "strict_err_untrusted_operation",                    .Error,   "'{value}' counts bytes, and nothing proves that they are there; [help] use a function of 'Slice', which takes the counts from its slices"},
    {.StrictErrUntrustedOperation,                 "strict_err_untrusted_operation",                    .Error,   "'{func}' can run this closure in several tasks at the same time, and it can write what it captured; [help] use a 'parallel for', or give a closure that only reads"},
    {.StrictErrUntrustedOperation,                 "strict_err_untrusted_operation",                    .Error,   "without the tests of '{test}', nothing stops a mistake here; [help] keep these tests, and only turn off '.Overflow', '.Math', '.NaN' or '.Assert'"},
    {.StrictErrUntrustedOperation,                 "strict_err_untrusted_operation",                    .Error,   "the locks held here are not the same on each path; [help] take and release each lock in one scope"},
    {.StrictErrUnprovenCondition,                  "strict_err_unproven_condition",                     .Error,   "function '{sym}' needs '{value}', and nothing here proves it; [help] test it before the call, or ask the same with 'where'"},
    {.StrictErrUnprovenCondition,                  "strict_err_unproven_condition",                     .Error,   "function '{sym}' needs '{value}', and the call to '{what}' can change it; [help] add 'where never writes' to '{what}' if it writes nothing, or test it after this call"},
    {.StrictErrUnprovenCondition,                  "strict_err_unproven_condition",                     .Error,   "this step needs a proof of '{value}', and the call to '{what}' can change it; [help] add 'where never writes' to '{what}' if it writes nothing, or test it after this call"},
    {.StrictErrUnprovenCondition,                  "strict_err_unproven_condition",                     .Error,   "this step needs a proof of '{value}' from what comes before; [help] test it, or add the step that is missing"},
    {.StrictErrUnprovenCondition,                  "strict_err_unproven_condition",                     .Error,   "a condition can only read values, found {what}"},
    {.StrictErrMissingClause,                      "strict_err_missing_clause",                         .Error,   "parameter '{what}' goes to a task, and the signature does not say it; [help] add 'where lends {what}' with the group that the task belongs to"},
    {.StrictErrLentStorage,                        "strict_err_lent_storage",                           .Error,   "a task can still use '{sym}'; [help] wait for the task with 'join' before"},
    {.StrictErrNotSendable,                        "strict_err_not_sendable",                           .Error,   "a task cannot receive '{sym}', which others can reach; [help] give the task its own value, or guard it with a lock"},
    {.StrictErrNotSendable,                        "strict_err_not_sendable",                           .Error,   "this task keeps '{name}' after the end of the closure that starts it, and nothing tells the function that made the closure; [help] start the task in this function"},
    {.StrictErrNotSendable,                        "strict_err_not_sendable",                           .Error,   "nobody would owe there what another task waits for from '{param}'; [help] keep an end of a promise or of a channel in a variable, a parameter handed over, a result or a capture"},
    {.StrictErrSharedWrite,                        "strict_err_shared_write",                           .Error,   "'{sym}' goes to two tasks, and one of them can write it; [help] give each task its own storage, or make it atomic"},
    {.StrictErrOneValue,                           "strict_err_one_value",                              .Error,   "'{type}' shows one value, and this slice takes more; [help] make the type '[*]', which says that there are several"},
    {.StrictErrStaleValue,                         "strict_err_stale_value",                            .Error,   "'{sym}' is written from what an earlier lock showed of it, which another task can have changed; [help] test it again under this lock, or write 'Swag.stale(value)' where an old value is right"},
    {.StrictErrStaleValue,                         "strict_err_stale_value",                            .Error,   "an atomic is stored from its own 'load', and another task can write it between the two; [help] use 'add', 'exchange' or 'compareExchange'"},
    {.StrictErrSharedWrite,                        "strict_err_shared_write",                           .Error,   "'{what}' is not reached in the same way by each access of a turn, so that two turns can meet; [help] use only the element of the index, or 'index * step + k' with 'k' below 'step'"}]
