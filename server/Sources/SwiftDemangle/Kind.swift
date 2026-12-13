// Copyright (c) 2014 - 2017 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

enum Kind: UInt16, Sendable, CaseIterable {
  case allocator
  case anonymousContext
  case anyProtocolConformanceList
  case argumentTuple
  case associatedType
  case associatedTypeRef
  case associatedTypeMetadataAccessor
  case defaultAssociatedTypeMetadataAccessor
  case accessorAttachedMacroExpansion
  case associatedTypeWitnessTableAccessor
  case baseWitnessTableAccessor
  case autoClosureType
  case bodyAttachedMacroExpansion
  case boundGenericClass
  case boundGenericEnum
  case boundGenericStructure
  case boundGenericProtocol
  case boundGenericOtherNominalType
  case boundGenericTypeAlias
  case boundGenericFunction
  case builtinTypeName
  case builtinTupleType
  case builtinFixedArray
  case builtinBorrow
  case cFunctionPointer
  case clangType
  case `class`
  case classMetadataBaseOffset
  case concreteProtocolConformance
  case packProtocolConformance
  case conformanceAttachedMacroExpansion
  case constructor
  case coroutineContinuationPrototype
  case deallocator
  case declContext
  case defaultArgumentInitializer
  case dependentAssociatedConformance
  case dependentAssociatedTypeRef
  case dependentGenericConformanceRequirement
  case dependentGenericParamCount
  case dependentGenericParamType
  case dependentGenericSameTypeRequirement
  case dependentGenericSameShapeRequirement
  case dependentGenericLayoutRequirement
  case dependentGenericParamPackMarker
  case dependentGenericSignature
  case dependentGenericType
  case dependentMemberType
  case dependentPseudogenericSignature
  case dependentProtocolConformanceRoot
  case dependentProtocolConformanceInherited
  case dependentProtocolConformanceAssociated
  case dependentProtocolConformanceOpaque
  case destructor
  case didSet
  case directness
  case distributedThunk
  case distributedAccessor
  case dynamicAttribute
  case directMethodReferenceAttribute
  case dynamicSelf
  case dynamicallyReplaceableFunctionImpl
  case dynamicallyReplaceableFunctionKey
  case dynamicallyReplaceableFunctionVar
  case `enum`
  case enumCase
  case errorType
  case escapingAutoClosureType
  case noEscapeFunctionType
  case concurrentFunctionType
  case globalActorFunctionType
  case differentiableFunctionType
  case existentialMetatype
  case explicitClosure
  case `extension`
  case extensionAttachedMacroExpansion
  case fieldOffset
  case freestandingMacroExpansion
  case fullTypeMetadata
  case function
  case functionSignatureSpecialization
  case functionSignatureSpecializationParam
  case functionSignatureSpecializationReturn
  case functionSignatureSpecializationParamKind
  case functionSignatureSpecializationParamPayload
  case functionType
  case constrainedExistential
  case constrainedExistentialRequirementList
  case constrainedExistentialSelf
  case genericPartialSpecialization
  case genericPartialSpecializationNotReAbstracted
  case genericProtocolWitnessTable
  case genericProtocolWitnessTableInstantiationFunction
  case resilientProtocolWitnessTable
  case genericSpecialization
  case genericSpecializationNotReAbstracted
  case genericSpecializationInResilienceDomain
  case genericSpecializationParam
  case genericSpecializationPrespecialized
  case inlinedGenericFunction
  case genericTypeMetadataPattern
  case getter
  case global
  case globalGetter
  case identifier
  case index
  case iVarInitializer
  case iVarDestroyer
  case implEscaping
  case implConvention
  case implDifferentiabilityKind
  case implNonisolatedNonsendingIsolation
  case implErasedIsolation
  case implSendingResult
  case implParameterResultDifferentiability
  case implParameterSending
  case implParameterIsolated
  case implParameterImplicitLeading
  case implFunctionAttribute
  case implFunctionConvention
  case implFunctionConventionName
  case implFunctionType
  case implCoroutineKind
  case implInvocationSubstitutions
  case implicitClosure
  case implParameter
  case implPatternSubstitutions
  case implResult
  case implYield
  case implErrorResult
  case inOut
  case infixOperator
  case initializer
  case initAccessor
  case isolated
  case isolatedDeallocator
  case sending
  case isolatedAnyFunctionType
  case nonIsolatedCallerFunctionType
  case sendingResultFunctionType
  case keyPathGetterThunkHelper
  case keyPathSetterThunkHelper
  case keyPathUnappliedMethodThunkHelper
  case keyPathAppliedMethodThunkHelper
  case keyPathEqualsThunkHelper
  case keyPathHashThunkHelper
  case lazyProtocolWitnessTableAccessor
  case lazyProtocolWitnessTableCacheVariable
  case localDeclName
  case macro
  case macroExpansionLoc
  case macroExpansionUniqueName
  case materializeForSet
  case memberAttachedMacroExpansion
  case memberAttributeAttachedMacroExpansion
  case mergedFunction
  case metatype
  case metatypeRepresentation
  case metaclass
  case methodLookupFunction
  case objCMetadataUpdateFunction
  case objCResilientClassStub
  case fullObjCResilientClassStub
  case modifyAccessor
  case yieldingMutateAccessor
  case module
  case nativeOwningAddressor
  case nativeOwningMutableAddressor
  case nativePinningAddressor
  case nativePinningMutableAddressor
  case nominalTypeDescriptor
  case nominalTypeDescriptorRecord
  case nonObjCAttribute
  case number
  case objCAsyncCompletionHandlerImpl
  case checkedObjCAsyncCompletionHandlerImpl
  case objCAttribute
  case objCBlock
  case escapingObjCBlock
  case otherNominalType
  case owningAddressor
  case owningMutableAddressor
  case partialApplyForwarder
  case partialApplyObjCForwarder
  case peerAttachedMacroExpansion
  case postfixOperator
  case preambleAttachedMacroExpansion
  case prefixOperator
  case privateDeclName
  case propertyDescriptor
  case propertyWrapperBackingInitializer
  case propertyWrappedFieldInitAccessor
  case propertyWrapperInitFromProjectedValue
  case `protocol`
  case protocolSymbolicReference
  case protocolConformance
  case protocolConformanceRefInTypeModule
  case protocolConformanceRefInProtocolModule
  case protocolConformanceRefInOtherModule
  case protocolDescriptor
  case protocolDescriptorRecord
  case protocolConformanceDescriptor
  case protocolConformanceDescriptorRecord
  case protocolList
  case protocolListWithClass
  case protocolListWithAnyObject
  case protocolSelfConformanceDescriptor
  case protocolSelfConformanceWitness
  case protocolSelfConformanceWitnessTable
  case protocolWitness
  case protocolWitnessTable
  case protocolWitnessTableAccessor
  case protocolWitnessTablePattern
  case reabstractionThunk
  case reabstractionThunkHelper
  case reabstractionThunkHelperWithSelf
  case reabstractionThunkHelperWithGlobalActor
  case readAccessor
  case yieldingBorrowAccessor
  case relatedEntityDeclName
  case retroactiveConformance
  case returnType
  case shared
  case owned
  case silBoxType
  case silBoxTypeWithLayout
  case silBoxLayout
  case silBoxMutableField
  case silBoxImmutableField
  case setter
  case specializationPassID
  case isSerialized
  case `static`
  case structure
  case `subscript`
  case suffix
  case thinFunctionType
  case tuple
  case tupleElement
  case tupleElementName
  case pack
  case silPackDirect
  case silPackIndirect
  case packExpansion
  case packElement
  case packElementLevel
  case type
  case typeSymbolicReference
  case typeAlias
  case typeList
  case typeMangling
  case typeMetadata
  case typeMetadataAccessFunction
  case typeMetadataCompletionFunction
  case typeMetadataInstantiationCache
  case typeMetadataInstantiationFunction
  case typeMetadataSingletonInitializationCache
  case typeMetadataDemanglingCache
  case typeMetadataMangledNameRef
  case typeMetadataLazyCache
  case uncurriedFunctionType
  case unknownIndex
  case weak
  case unowned
  case unmanaged
  case unsafeAddressor
  case unsafeMutableAddressor
  case valueWitness
  case valueWitnessTable
  case variable
  case vTableThunk
  case vTableAttribute
  case willSet
  case reflectionMetadataBuiltinDescriptor
  case reflectionMetadataFieldDescriptor
  case reflectionMetadataAssocTypeDescriptor
  case reflectionMetadataSuperclassDescriptor
  case genericTypeParamDecl
  case curryThunk
  case silThunkIdentity
  case dispatchThunk
  case methodDescriptor
  case protocolRequirementsBaseDescriptor
  case associatedConformanceDescriptor
  case defaultAssociatedConformanceAccessor
  case baseConformanceDescriptor
  case associatedTypeDescriptor
  case asyncAnnotation
  case throwsAnnotation
  case typedThrowsAnnotation
  case emptyList
  case firstElementMarker
  case variadicMarker
  case outlinedBridgedMethod
  case outlinedCopy
  case outlinedConsume
  case outlinedRetain
  case outlinedRelease
  case outlinedInitializeWithTake
  case outlinedInitializeWithCopy
  case outlinedAssignWithTake
  case outlinedAssignWithCopy
  case outlinedDestroy
  case outlinedVariable
  case outlinedReadOnlyObject
  case assocTypePath
  case labelList
  case moduleDescriptor
  case extensionDescriptor
  case anonymousDescriptor
  case associatedTypeGenericParamRef
  case sugaredOptional
  case sugaredArray
  case sugaredDictionary
  case sugaredInlineArray
  case sugaredParen
  case accessorFunctionReference
  case opaqueType
  case opaqueTypeDescriptorSymbolicReference
  case opaqueTypeDescriptor
  case opaqueTypeDescriptorRecord
  case opaqueTypeDescriptorAccessor
  case opaqueTypeDescriptorAccessorImpl
  case opaqueTypeDescriptorAccessorKey
  case opaqueTypeDescriptorAccessorVar
  case opaqueReturnType
  case opaqueReturnTypeOf
  case canonicalSpecializedGenericMetaclass
  case canonicalSpecializedGenericTypeMetadataAccessFunction
  case metadataInstantiationCache
  case noncanonicalSpecializedGenericTypeMetadata
  case noncanonicalSpecializedGenericTypeMetadataCache
  case globalVariableOnceFunction
  case globalVariableOnceToken
  case globalVariableOnceDeclList
  case canonicalPrespecializedGenericTypeCachingOnceToken
  case asyncFunctionPointer
  case autoDiffFunction
  case autoDiffFunctionKind
  case autoDiffSelfReorderingReabstractionThunk
  case autoDiffSubsetParametersThunk
  case autoDiffDerivativeVTableThunk
  case differentiabilityWitness
  case noDerivative
  case indexSubset
  case asyncAwaitResumePartialFunction
  case asyncSuspendResumePartialFunction
  case accessibleFunctionRecord
  case compileTimeLiteral
  case backDeploymentThunk
  case backDeploymentFallback
  case extendedExistentialTypeShape
  case uniquable
  case uniqueExtendedExistentialTypeShapeSymbolicReference
  case nonUniqueExtendedExistentialTypeShapeSymbolicReference
  case symbolicExtendedExistentialType
  case droppedArgument
  case hasSymbolQuery
  case opaqueReturnTypeIndex
  case outlinedEnumTagStore
  case outlinedEnumProjectDataForLoad
  case outlinedEnumGetTag
  case asyncRemoved
  case representationChanged
  case objectiveCProtocolSymbolicReference
  case outlinedInitializeWithTakeNoValueWitness
  case outlinedInitializeWithCopyNoValueWitness
  case outlinedAssignWithTakeNoValueWitness
  case outlinedAssignWithCopyNoValueWitness
  case outlinedDestroyNoValueWitness
  case dependentGenericInverseConformanceRequirement
  case integer
  case negativeInteger
  case dependentGenericParamValueMarker
  case coroFunctionPointer
  case defaultOverride
  case constValue
  case borrowAccessor
  case mutateAccessor
}

extension Kind {
  /// A kind that can hold an entity, and so be the context of another.
  var isContext: Bool {
    switch self {
    case .allocator,
      .anonymousContext,
      .class,
      .constructor,
      .deallocator,
      .defaultArgumentInitializer,
      .destructor,
      .didSet,
      .enum,
      .explicitClosure,
      .extension,
      .function,
      .getter,
      .globalGetter,
      .iVarInitializer,
      .iVarDestroyer,
      .implicitClosure,
      .initializer,
      .initAccessor,
      .isolatedDeallocator,
      .materializeForSet,
      .modifyAccessor,
      .yieldingMutateAccessor,
      .module,
      .nativeOwningAddressor,
      .nativeOwningMutableAddressor,
      .nativePinningAddressor,
      .nativePinningMutableAddressor,
      .otherNominalType,
      .owningAddressor,
      .owningMutableAddressor,
      .propertyWrapperBackingInitializer,
      .propertyWrappedFieldInitAccessor,
      .propertyWrapperInitFromProjectedValue,
      .protocol,
      .protocolSymbolicReference,
      .readAccessor,
      .yieldingBorrowAccessor,
      .setter,
      .static,
      .structure,
      .subscript,
      .typeSymbolicReference,
      .typeAlias,
      .unsafeAddressor,
      .unsafeMutableAddressor,
      .variable,
      .willSet,
      .opaqueReturnTypeOf,
      .autoDiffFunction,
      .borrowAccessor,
      .mutateAccessor,
      .builtinTupleType:
      true
    default:
      false
    }
  }

  /// An attribute the global node holds beside the function it describes.
  var isFunctionAttribute: Bool {
    switch self {
    case .functionSignatureSpecialization,
      .genericSpecialization,
      .genericSpecializationPrespecialized,
      .inlinedGenericFunction,
      .genericSpecializationNotReAbstracted,
      .genericPartialSpecialization,
      .genericPartialSpecializationNotReAbstracted,
      .genericSpecializationInResilienceDomain,
      .objCAttribute,
      .nonObjCAttribute,
      .dynamicAttribute,
      .directMethodReferenceAttribute,
      .vTableAttribute,
      .partialApplyForwarder,
      .partialApplyObjCForwarder,
      .outlinedVariable,
      .outlinedReadOnlyObject,
      .outlinedBridgedMethod,
      .mergedFunction,
      .distributedThunk,
      .distributedAccessor,
      .dynamicallyReplaceableFunctionImpl,
      .dynamicallyReplaceableFunctionKey,
      .dynamicallyReplaceableFunctionVar,
      .asyncFunctionPointer,
      .asyncAwaitResumePartialFunction,
      .asyncSuspendResumePartialFunction,
      .accessibleFunctionRecord,
      .backDeploymentThunk,
      .backDeploymentFallback,
      .hasSymbolQuery,
      .coroFunctionPointer,
      .defaultOverride:
      true
    default:
      false
    }
  }

  var isDeclName: Bool {
    switch self {
    case .identifier, .localDeclName, .privateDeclName, .relatedEntityDeclName, .prefixOperator,
      .postfixOperator, .infixOperator, .typeSymbolicReference, .protocolSymbolicReference,
      .objectiveCProtocolSymbolicReference:
      true
    default:
      false
    }
  }

  /// A nominal type, or what a mangling binds generic arguments to as one.
  var isAnyGeneric: Bool {
    switch self {
    case .structure, .class, .enum, .protocol, .protocolSymbolicReference,
      .objectiveCProtocolSymbolicReference, .otherNominalType, .typeAlias, .typeSymbolicReference,
      .builtinTupleType:
      true
    default:
      false
    }
  }

  var isEntity: Bool { self == .type || isContext }

  var isRequirement: Bool {
    switch self {
    case .dependentGenericParamPackMarker, .dependentGenericParamValueMarker,
      .dependentGenericSameTypeRequirement, .dependentGenericSameShapeRequirement,
      .dependentGenericLayoutRequirement, .dependentGenericConformanceRequirement,
      .dependentGenericInverseConformanceRequirement:
      true
    default:
      false
    }
  }

  var isAnyProtocolConformance: Bool {
    switch self {
    case .concreteProtocolConformance, .packProtocolConformance, .dependentProtocolConformanceRoot,
      .dependentProtocolConformanceInherited, .dependentProtocolConformanceAssociated,
      .dependentProtocolConformanceOpaque:
      true
    default:
      false
    }
  }

  var isDependentProtocolConformance: Bool {
    switch self {
    case .dependentProtocolConformanceRoot, .dependentProtocolConformanceInherited,
      .dependentProtocolConformanceAssociated:
      true
    default:
      false
    }
  }

  var isMacroExpansion: Bool {
    switch self {
    case .accessorAttachedMacroExpansion, .memberAttributeAttachedMacroExpansion,
      .freestandingMacroExpansion, .memberAttachedMacroExpansion, .peerAttachedMacroExpansion,
      .conformanceAttachedMacroExpansion, .extensionAttachedMacroExpansion, .macroExpansionLoc:
      true
    default:
      false
    }
  }

  /// Whether a nominal of this kind takes a level of generic arguments; a variable or closure is bound through its
  /// context alone.
  var consumesGenericArguments: Bool {
    switch self {
    case .variable, .subscript, .implicitClosure, .explicitClosure, .defaultArgumentInitializer,
      .initializer, .propertyWrapperBackingInitializer, .propertyWrappedFieldInitAccessor,
      .propertyWrapperInitFromProjectedValue, .static:
      false
    default:
      true
    }
  }
}
