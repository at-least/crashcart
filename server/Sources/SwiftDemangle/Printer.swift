// Copyright (c) 2014 - 2019 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).
// Guards from getsentry/symbolic: Copyright (c) 2017 Sentry (https://sentry.io) and individual contributors; MIT (THIRD_PARTY_NOTICES.md).

/// Substitutions let a short mangling print exponentially long, so printing stops at this many bytes.
let maxOutputBytes = 4096

/// Past this depth a node prints as "<<too complex>>".
let maxPrintDepth = 768

struct Output {
  private(set) var bytes: [UInt8] = []
  private(set) var isFull = false

  /// Whether a write fits; the first one past the bound marks the output full, which ends the printing.
  private mutating func admitsWrite() -> Bool {
    if bytes.count >= maxOutputBytes {
      isFull = true
    }
    return !isFull
  }

  mutating func write(_ text: String) {
    if admitsWrite() {
      bytes += text.utf8
    }
  }

  private mutating func write(byte: UInt8) {
    if admitsWrite() {
      bytes.append(byte)
    }
  }

  mutating func write(_ number: UInt64) {
    write(String(number))
  }

  mutating func write(_ number: Int64) {
    write(String(number))
  }

  mutating func write(hex number: UInt64) {
    write(String(number, radix: 16, uppercase: true))
  }

  mutating func write(quoted value: String) {
    let hexDigits = Array("0123456789ABCDEF".utf8)
    write("\"")
    for byte in value.utf8 {
      switch byte {
      case UInt8(ascii: "\\"):
        write("\\\\")
      case UInt8(ascii: "\t"):
        write("\\t")
      case UInt8(ascii: "\n"):
        write("\\n")
      case UInt8(ascii: "\r"):
        write("\\r")
      case UInt8(ascii: "\""):
        write("\\\"")
      case 0:
        write("\\0")
      default:
        if byte < 0x20 || byte >= 0x7F {
          write("\\x")
          write(byte: hexDigits[Int(byte >> 4)])
          write(byte: hexDigits[Int(byte & 0xF)])
        } else {
          write(byte: byte)
        }
      }
    }
    write("\"")
  }
}

/// A name printed inside another's counts on from `depth`, so maxPrintDepth bounds the printer whatever the
/// nesting.
func printed(_ root: Node?, options: DemangleOptions, depth: Int) throws(Failure) -> String {
  guard let root else {
    return ""
  }
  var printer = Printer(options: options)
  try printer.print(root, depth: depth)
  return printer.text
}

/// The name itself when it does not demangle, where the public `demangle` throws.
func demangleNested(_ name: String, depth: Int) throws(Failure) -> String {
  let root: Node
  do throws(Failure) {
    root = try demangleTree(name)
  } catch .malformed {
    return name
  }
  let text = try printed(root, options: DemangleOptions(), depth: depth)
  return text.isEmpty ? name : text
}

struct Printer {
  var output = Output()
  var options: DemangleOptions
  /// Set once a specialization prints as "specialized ", so the specializations under it print nothing.
  var printedSpecializedPrefix = false
  /// Cleared by a function type too malformed to print; the whole text is then empty.
  var isValid = true

  init(options: DemangleOptions) {
    self.options = options
  }

  var text: String {
    isValid ? String(decoding: output.bytes, as: UTF8.self) : ""
  }

  mutating func printChildren(of node: Node?, depth: Int, separator: String = "") throws(Failure) {
    guard let node else {
      return
    }
    let children = node.children
    for (position, child) in children.enumerated() {
      try print(child, depth: depth + 1)
      if !separator.isEmpty && position + 1 != children.count {
        output.write(separator)
      }
    }
  }

  mutating func print(_ phrase: String, then node: Node, depth: Int) throws(Failure) {
    output.write(phrase)
    try print(node.childIfPresent(at: 0), depth: depth + 1)
  }

  /// Returns the context of a declaration printed after its name ("x in f()") that this call left for its caller to
  /// print; a nil node prints as "<null node pointer>", as swift-demangle prints a missing child it does not
  /// dereference.
  @discardableResult
  mutating func print(_ node: Node?, depth: Int, asPrefixContext: Bool = false) throws(Failure)
    -> Node?
  {
    if depth > maxPrintDepth {
      output.write("<<too complex>>")
      return nil
    }
    if output.isFull {
      return nil
    }
    guard let node else {
      output.write("<null node pointer>")
      return nil
    }
    let context = asPrefixContext
    switch node.kind {
    // Declarations, which may leave their context for the caller.
    case .variable:
      return try printDeclaration(node, depth: depth, asPrefixContext: context, style: .afterColon)
    case .function, .boundGenericFunction:
      return try printDeclaration(node, depth: depth, asPrefixContext: context, style: .function)
    case .subscript:
      return try printDeclaration(
        node, depth: depth, asPrefixContext: context, style: .function, hasName: false,
        replacingName: "subscript")
    case .macro:
      return try printDeclaration(
        node, depth: depth, asPrefixContext: context,
        style: node.children.count == 3 ? .afterColon : .function)
    case .freestandingMacroExpansion:
      return try printDeclaration(
        node, depth: depth, asPrefixContext: context, style: .omitted,
        suffix: "freestanding macro expansion #", number: oneBasedIndex(of: node, at: 2))
    case .accessorAttachedMacroExpansion:
      return try printAttachedMacroExpansion(
        node, role: "accessor", depth: depth, asPrefixContext: context)
    case .memberAttributeAttachedMacroExpansion:
      return try printAttachedMacroExpansion(
        node, role: "memberAttribute", depth: depth, asPrefixContext: context)
    case .memberAttachedMacroExpansion:
      return try printAttachedMacroExpansion(
        node, role: "member", depth: depth, asPrefixContext: context)
    case .peerAttachedMacroExpansion:
      return try printAttachedMacroExpansion(
        node, role: "peer", depth: depth, asPrefixContext: context)
    case .conformanceAttachedMacroExpansion:
      return try printAttachedMacroExpansion(
        node, role: "conformance", depth: depth, asPrefixContext: context)
    case .extensionAttachedMacroExpansion:
      return try printAttachedMacroExpansion(
        node, role: "extension", depth: depth, asPrefixContext: context)
    case .preambleAttachedMacroExpansion:
      return try printAttachedMacroExpansion(
        node, role: "preamble", depth: depth, asPrefixContext: context)
    case .bodyAttachedMacroExpansion:
      return try printAttachedMacroExpansion(
        node, role: "body", depth: depth, asPrefixContext: context)
    case .macroExpansionLoc:
      try printMacroExpansionLocation(node, depth: depth)
    case .macroExpansionUniqueName:
      return try printDeclaration(
        node, depth: depth, asPrefixContext: context, style: .omitted, suffix: "unique name #",
        number: oneBasedIndex(of: node, at: 2))
    case .genericTypeParamDecl, .class, .structure, .enum, .protocol, .typeAlias, .otherNominalType:
      return try printDeclaration(node, depth: depth, asPrefixContext: context, style: .omitted)
    case .explicitClosure:
      return try printDeclaration(
        node, depth: depth, asPrefixContext: context, style: closureType, hasName: false,
        suffix: "closure #", number: oneBasedIndex(of: node, at: 1))
    case .implicitClosure:
      return try printDeclaration(
        node, depth: depth, asPrefixContext: context, style: closureType, hasName: false,
        suffix: "implicit closure #", number: oneBasedIndex(of: node, at: 1))
    case .initializer:
      return try printDeclaration(
        node, depth: depth, asPrefixContext: context, style: .omitted, hasName: false,
        suffix: "variable initialization expression")
    case .propertyWrapperBackingInitializer:
      return try printDeclaration(
        node, depth: depth, asPrefixContext: context, style: .omitted, hasName: false,
        suffix: "property wrapper backing initializer")
    case .propertyWrappedFieldInitAccessor:
      return try printDeclaration(
        node, depth: depth, asPrefixContext: context, style: .omitted, hasName: false,
        suffix: "property wrapped field init accessor")
    case .propertyWrapperInitFromProjectedValue:
      return try printDeclaration(
        node, depth: depth, asPrefixContext: context, style: .omitted, hasName: false,
        suffix: "property wrapper init from projected value")
    case .defaultArgumentInitializer:
      return try printDeclaration(
        node, depth: depth, asPrefixContext: context, style: .omitted, hasName: false,
        suffix: "default argument ",
        number: Int(truncatingIfNeeded: node.child(at: 1).requiredIndex))
    case .allocator:
      return try printDeclaration(
        node, depth: depth, asPrefixContext: context, style: .function, hasName: false,
        suffix: node.child(at: 0).kind == .class ? "__allocating_init" : "init")
    case .constructor:
      return try printDeclaration(
        node, depth: depth, asPrefixContext: context, style: .function,
        hasName: node.children.count > 2, suffix: "init")
    case .destructor:
      return try printDeclaration(
        node, depth: depth, asPrefixContext: context, style: .omitted, hasName: false,
        suffix: "deinit")
    case .deallocator:
      return try printDeclaration(
        node, depth: depth, asPrefixContext: context, style: .omitted, hasName: false,
        suffix: node.child(at: 0).kind == .class ? "__deallocating_deinit" : "deinit")
    case .isolatedDeallocator:
      return try printDeclaration(
        node, depth: depth, asPrefixContext: context, style: .omitted, hasName: false,
        suffix: node.child(at: 0).kind == .class ? "__isolated_deallocating_deinit" : "deinit")
    case .iVarInitializer:
      return try printDeclaration(
        node, depth: depth, asPrefixContext: context, style: .omitted, hasName: false,
        suffix: "__ivar_initializer")
    case .iVarDestroyer:
      return try printDeclaration(
        node, depth: depth, asPrefixContext: context, style: .omitted, hasName: false,
        suffix: "__ivar_destroyer")
    case .owningAddressor:
      return try printAccessor(
        node, named: "owningAddressor", depth: depth, asPrefixContext: context)
    case .owningMutableAddressor:
      return try printAccessor(
        node, named: "owningMutableAddressor", depth: depth, asPrefixContext: context)
    case .nativeOwningAddressor:
      return try printAccessor(
        node, named: "nativeOwningAddressor", depth: depth, asPrefixContext: context)
    case .nativeOwningMutableAddressor:
      return try printAccessor(
        node, named: "nativeOwningMutableAddressor", depth: depth, asPrefixContext: context)
    case .nativePinningAddressor:
      return try printAccessor(
        node, named: "nativePinningAddressor", depth: depth, asPrefixContext: context)
    case .nativePinningMutableAddressor:
      return try printAccessor(
        node, named: "nativePinningMutableAddressor", depth: depth, asPrefixContext: context)
    case .unsafeAddressor:
      return try printAccessor(
        node, named: "unsafeAddressor", depth: depth, asPrefixContext: context)
    case .unsafeMutableAddressor:
      return try printAccessor(
        node, named: "unsafeMutableAddressor", depth: depth, asPrefixContext: context)
    case .globalGetter, .getter:
      return try printAccessor(node, named: "getter", depth: depth, asPrefixContext: context)
    case .setter:
      return try printAccessor(node, named: "setter", depth: depth, asPrefixContext: context)
    case .materializeForSet:
      return try printAccessor(
        node, named: "materializeForSet", depth: depth, asPrefixContext: context)
    case .willSet:
      return try printAccessor(node, named: "willset", depth: depth, asPrefixContext: context)
    case .didSet:
      return try printAccessor(node, named: "didset", depth: depth, asPrefixContext: context)
    case .readAccessor:
      return try printAccessor(node, named: "read", depth: depth, asPrefixContext: context)
    case .yieldingBorrowAccessor:
      return try printAccessor(
        node, named: "yielding_borrow", depth: depth, asPrefixContext: context)
    case .modifyAccessor:
      return try printAccessor(node, named: "modify", depth: depth, asPrefixContext: context)
    case .yieldingMutateAccessor:
      return try printAccessor(
        node, named: "yielding_mutate", depth: depth, asPrefixContext: context)
    case .initAccessor:
      return try printAccessor(node, named: "init", depth: depth, asPrefixContext: context)
    case .borrowAccessor:
      return try printAccessor(node, named: "borrow", depth: depth, asPrefixContext: context)
    case .mutateAccessor:
      return try printAccessor(node, named: "mutate", depth: depth, asPrefixContext: context)

    // Names and contexts.
    case .global:
      try printChildren(of: node, depth: depth)
    case .suffix:
      try printUnmangledSuffix(node)
    case .module:
      try printModule(node)
    case .identifier, .clangType, .builtinTypeName, .metatypeRepresentation, .implConvention,
      .implFunctionAttribute:
      output.write(try node.requiredText)
    case .localDeclName:
      try printLocalName(node, depth: depth)
    case .privateDeclName:
      try printPrivateName(node, depth: depth)
    case .relatedEntityDeclName:
      try printRelatedEntityName(node, depth: depth)
    case .infixOperator:
      try printOperator(node, fixity: "infix")
    case .prefixOperator:
      try printOperator(node, fixity: "prefix")
    case .postfixOperator:
      try printOperator(node, fixity: "postfix")
    case .extension:
      try printExtension(node, depth: depth)
    case .anonymousContext:
      try printAnonymousContext(node, depth: depth)
    case .static:
      try print("static ", then: node, depth: depth)
    case .declContext, .type:
      try print(node.childIfPresent(at: 0), depth: depth + 1)
    case .typeMangling:
      try printTypeMangling(node, depth: depth)
    case .index, .number, .specializationPassID, .integer:
      output.write(try node.requiredIndex)
    case .negativeInteger:
      output.write(Int64(bitPattern: try node.requiredIndex))
    case .unknownIndex:
      output.write("unknown index")
    case .labelList, .associatedType, .opaqueReturnTypeIndex:
      break

    // Types.
    case .functionType, .uncurriedFunctionType, .noEscapeFunctionType, .autoClosureType,
      .escapingAutoClosureType, .thinFunctionType, .cFunctionPointer, .objCBlock,
      .escapingObjCBlock:
      try printFunctionType(node, labels: nil, depth: depth)
    case .argumentTuple:
      try printParameters(
        of: node, labels: nil, depth: depth, showingTypes: options.showFunctionArgumentTypes)
    case .returnType:
      try printReturnType(node, depth: depth)
    case .tuple:
      try printDelimited(node, opening: "(", closing: ")", depth: depth)
    case .tupleElement:
      try printTupleElement(node, depth: depth)
    case .tupleElementName:
      output.write(try node.requiredText)
      output.write(": ")
    case .pack:
      try printDelimited(node, opening: "Pack{", closing: "}", depth: depth)
    case .silPackDirect:
      try printDelimited(node, opening: "@direct Pack{", closing: "}", depth: depth)
    case .silPackIndirect:
      try printDelimited(node, opening: "@indirect Pack{", closing: "}", depth: depth)
    case .packExpansion:
      try print("repeat ", then: node, depth: depth)
    case .packElement:
      try printPackElement(node, depth: depth)
    case .boundGenericClass, .boundGenericStructure, .boundGenericEnum, .boundGenericProtocol,
      .boundGenericOtherNominalType, .boundGenericTypeAlias:
      try printBoundGeneric(node, depth: depth)
    case .sugaredOptional:
      try printParenthesizedIfComplex(node.childIfPresent(at: 0), depth: depth)
      output.write("?")
    case .sugaredArray:
      try printSugaredArray(element: node.childIfPresent(at: 0), depth: depth)
    case .sugaredInlineArray:
      try printSugaredInlineArray(node, depth: depth)
    case .sugaredDictionary:
      try printSugaredDictionary(
        key: node.childIfPresent(at: 0), value: node.childIfPresent(at: 1), depth: depth)
    case .sugaredParen:
      try printEnclosed(node.childIfPresent(at: 0), opening: "(", closing: ")", depth: depth)
    case .metatype:
      try printMetatype(node, depth: depth)
    case .existentialMetatype:
      try printExistentialMetatype(node, depth: depth)
    case .constrainedExistential:
      try printConstrainedExistential(node, depth: depth)
    case .constrainedExistentialRequirementList:
      try printChildren(of: node, depth: depth, separator: ", ")
    case .dynamicSelf, .constrainedExistentialSelf:
      output.write("Self")
    case .protocolList:
      try printProtocolList(node, depth: depth)
    case .protocolListWithClass:
      try printProtocolListWithClass(node, depth: depth)
    case .protocolListWithAnyObject:
      try printProtocolListWithAnyObject(node, depth: depth)
    case .associatedTypeRef:
      try printAssociatedTypeReference(node, depth: depth)
    case .builtinTupleType:
      output.write("Builtin.TheTupleType")
    case .builtinFixedArray:
      try printBuiltinFixedArray(node, depth: depth)
    case .builtinBorrow:
      try printEnclosed(
        node.childIfPresent(at: 0), opening: "Builtin.Borrow<", closing: ">", depth: depth)
    case .weak:
      try print("weak ", then: node, depth: depth)
    case .unowned:
      try print("unowned ", then: node, depth: depth)
    case .unmanaged:
      try print("unowned(unsafe) ", then: node, depth: depth)
    case .inOut:
      try print("inout ", then: node, depth: depth)
    case .isolated:
      try print("isolated ", then: node, depth: depth)
    case .sending:
      try print("sending ", then: node, depth: depth)
    case .compileTimeLiteral:
      try print("_const ", then: node, depth: depth)
    case .constValue:
      try print("@const ", then: node, depth: depth)
    case .shared:
      try print("__shared ", then: node, depth: depth)
    case .owned:
      try print("__owned ", then: node, depth: depth)
    case .noDerivative:
      try print("@noDerivative ", then: node, depth: depth)
    case .silBoxType:
      try print("@box ", then: node, depth: depth)
    case .silBoxTypeWithLayout:
      try printBoxTypeWithLayout(node, depth: depth)
    case .silBoxLayout:
      try printBoxLayout(node, depth: depth)
    case .silBoxImmutableField:
      try printBoxField(node, introducer: "let ", depth: depth)
    case .silBoxMutableField:
      try printBoxField(node, introducer: "var ", depth: depth)
    case .errorType:
      output.write("<ERROR TYPE>")
    case .opaqueReturnType:
      output.write("some")
    case .opaqueReturnTypeOf:
      try printDelimited(
        node, opening: "<<opaque return type of ", closing: ">>", separator: "", depth: depth)
    case .opaqueType:
      try printOpaqueType(node, depth: depth)
    case .typeSymbolicReference:
      try printSymbolicReference(node, named: "type", ifAny: true)
    case .opaqueTypeDescriptorSymbolicReference:
      try printSymbolicReference(node, named: "opaque type", ifAny: true)
    case .protocolSymbolicReference:
      try printSymbolicReference(node, named: "protocol", ifAny: false)
    case .objectiveCProtocolSymbolicReference:
      try printSymbolicReference(node, named: "objective-c protocol", ifAny: false)
    case .uniqueExtendedExistentialTypeShapeSymbolicReference:
      try printSymbolicReference(node, named: "unique existential shape", ifAny: false)
    case .nonUniqueExtendedExistentialTypeShapeSymbolicReference:
      try printSymbolicReference(node, named: "non-unique existential shape", ifAny: false)
    case .symbolicExtendedExistentialType:
      try printSymbolicExtendedExistentialType(node, depth: depth)
    case .extendedExistentialTypeShape:
      try printExtendedExistentialTypeShape(node, depth: depth)
    case .concurrentFunctionType:
      output.write("@Sendable ")
    case .differentiableFunctionType:
      try printDifferentiableFunctionType(node)
    case .globalActorFunctionType:
      try printGlobalActor(node, depth: depth)
    case .isolatedAnyFunctionType:
      output.write("@isolated(any) ")
    case .nonIsolatedCallerFunctionType:
      output.write("nonisolated(nonsending) ")
    case .sendingResultFunctionType:
      output.write("sending ")
    case .asyncAnnotation:
      output.write(" async")
    case .throwsAnnotation:
      output.write(" throws")
    case .typedThrowsAnnotation:
      try printTypedThrows(node, depth: depth)
    case .emptyList:
      output.write(" empty-list ")
    case .firstElementMarker:
      output.write(" first-element-marker ")
    case .variadicMarker:
      output.write(" variadic-marker ")
    case .packElementLevel:
      throw .malformed("a pack element level printed outside its pack element")

    // Generics.
    case .dependentGenericSignature, .dependentPseudogenericSignature:
      try printGenericSignature(node, depth: depth)
    case .dependentGenericParamCount, .dependentGenericParamPackMarker,
      .dependentGenericParamValueMarker:
      throw .malformed("a generic parameter list entry printed outside its signature")
    case .dependentGenericConformanceRequirement:
      try printRequirement(node, relation: ": ", depth: depth)
    case .dependentGenericSameTypeRequirement:
      try printRequirement(node, relation: " == ", depth: depth)
    case .dependentGenericSameShapeRequirement:
      try printSameShapeRequirement(node, depth: depth)
    case .dependentGenericInverseConformanceRequirement:
      try printInverseRequirement(node, depth: depth)
    case .dependentGenericLayoutRequirement:
      try printLayoutRequirement(node, depth: depth)
    case .dependentGenericParamType:
      try printGenericParameter(node)
    case .dependentGenericType:
      try printDependentGenericType(node, depth: depth)
    case .dependentMemberType:
      try printDependentMemberType(node, depth: depth)
    case .dependentAssociatedTypeRef:
      try printDependentAssociatedTypeReference(node, depth: depth)
    case .assocTypePath:
      try printChildren(of: node, depth: depth, separator: ".")
    case .associatedTypeGenericParamRef:
      output.write("generic parameter reference for associated type ")
      try printChildren(of: node, depth: depth)

    // Impl function types.
    case .implFunctionType:
      try printImplFunctionType(node, depth: depth)
    case .implParameter, .implResult:
      try printImplParameter(node, depth: depth)
    case .implErrorResult:
      try printImplAttributed(node, attribute: "@error ", depth: depth)
    case .implYield:
      try printImplAttributed(node, attribute: "@yields ", depth: depth)
    case .implDifferentiabilityKind:
      try printImplDifferentiability(node)
    case .implEscaping:
      output.write("@escaping")
    case .implNonisolatedNonsendingIsolation:
      output.write("@caller_isolated")
    case .implErasedIsolation:
      output.write("@isolated(any)")
    case .implSendingResult:
      output.write("sending")
    case .implCoroutineKind:
      try printImplCoroutineKind(node)
    case .implParameterResultDifferentiability, .implParameterSending, .implParameterIsolated,
      .implParameterImplicitLeading:
      try printImplParameterAttribute(node)
    case .implFunctionConvention:
      try printImplFunctionConvention(node, depth: depth)
    case .implFunctionConventionName:
      throw .malformed("an impl function convention's name printed outside its convention")
    case .implInvocationSubstitutions:
      try printImplInvocationSubstitutions(node, depth: depth)
    case .implPatternSubstitutions:
      try printImplPatternSubstitutions(node, depth: depth)

    // Specializations.
    case .functionSignatureSpecialization:
      try printSpecialization(node, named: "function signature specialization", depth: depth)
    case .genericPartialSpecialization:
      try printSpecialization(
        node, named: "generic partial specialization", parameterPrefix: "Signature = ", depth: depth
      )
    case .genericPartialSpecializationNotReAbstracted:
      try printSpecialization(
        node, named: "generic not-reabstracted partial specialization",
        parameterPrefix: "Signature = ",
        depth: depth)
    case .genericSpecialization, .genericSpecializationInResilienceDomain:
      try printSpecialization(node, named: "generic specialization", depth: depth)
    case .genericSpecializationPrespecialized:
      try printSpecialization(node, named: "generic pre-specialization", depth: depth)
    case .genericSpecializationNotReAbstracted:
      try printSpecialization(node, named: "generic not re-abstracted specialization", depth: depth)
    case .inlinedGenericFunction:
      try printSpecialization(node, named: "inlined generic function", depth: depth)
    case .isSerialized:
      output.write("serialized")
    case .droppedArgument:
      try printDroppedArgument(node)
    case .genericSpecializationParam:
      try printSpecializationArgument(node, depth: depth)
    case .functionSignatureSpecializationParam, .functionSignatureSpecializationReturn:
      throw .malformed("a specialized parameter printed outside its specialization")
    case .functionSignatureSpecializationParamPayload:
      try printSpecializedParameterPayload(node, depth: depth)
    case .functionSignatureSpecializationParamKind:
      try printSpecializedParameterKind(node)
    case .asyncRemoved:
      try print("async demotion of ", then: node, depth: depth)
    case .representationChanged:
      try print("representation changed of ", then: node, depth: depth)

    // Thunks, attributes and outlined code.
    case .curryThunk:
      try print("curry thunk of ", then: node, depth: depth)
    case .silThunkIdentity:
      try print("identity thunk of ", then: node, depth: depth)
    case .dispatchThunk:
      try print("dispatch thunk of ", then: node, depth: depth)
    case .partialApplyForwarder:
      try printPartialApply(node, forwarder: "partial apply forwarder", depth: depth)
    case .partialApplyObjCForwarder:
      try printPartialApply(node, forwarder: "partial apply ObjC forwarder", depth: depth)
    case .reabstractionThunk:
      try printReabstractionThunk(node, named: "reabstraction thunk ", depth: depth)
    case .reabstractionThunkHelper:
      try printReabstractionThunk(node, named: "reabstraction thunk helper ", depth: depth)
    case .reabstractionThunkHelperWithSelf:
      try printReabstractionThunkWithSelf(node, depth: depth)
    case .reabstractionThunkHelperWithGlobalActor:
      try printReabstractionThunkWithGlobalActor(node, depth: depth)
    case .keyPathGetterThunkHelper:
      try printKeyPathAccessorThunk(node, named: "key path getter for ", depth: depth)
    case .keyPathSetterThunkHelper:
      try printKeyPathAccessorThunk(node, named: "key path setter for ", depth: depth)
    case .keyPathUnappliedMethodThunkHelper:
      try printKeyPathAccessorThunk(node, named: "key path unapplied method ", depth: depth)
    case .keyPathAppliedMethodThunkHelper:
      try printKeyPathAccessorThunk(node, named: "key path applied method ", depth: depth)
    case .keyPathEqualsThunkHelper:
      try printKeyPathIndexThunk(node, operation: "equality", depth: depth)
    case .keyPathHashThunkHelper:
      try printKeyPathIndexThunk(node, operation: "hash", depth: depth)
    case .autoDiffFunction:
      try printAutoDiffFunction(node, isVTableThunk: false, depth: depth)
    case .autoDiffDerivativeVTableThunk:
      try printAutoDiffFunction(node, isVTableThunk: true, depth: depth)
    case .autoDiffSelfReorderingReabstractionThunk:
      try printAutoDiffSelfReorderingThunk(node, depth: depth)
    case .autoDiffSubsetParametersThunk:
      try printAutoDiffSubsetParametersThunk(node, depth: depth)
    case .autoDiffFunctionKind:
      if let kind = AutoDiffFunctionKind(stored: try node.requiredIndex) {
        output.write(kind.description)
      }
    case .differentiabilityWitness:
      try printDifferentiabilityWitness(node, depth: depth)
    case .indexSubset:
      try printIndexSubset(node)
    case .vTableThunk:
      try printVTableThunk(node, depth: depth)
    case .objCAttribute:
      output.write("@objc ")
    case .nonObjCAttribute:
      output.write("@nonobjc ")
    case .directMethodReferenceAttribute:
      output.write("super ")
    case .dynamicAttribute:
      output.write("dynamic ")
    case .vTableAttribute:
      output.write("override ")
    case .mergedFunction:
      printUnlessShortened("merged ")
    case .distributedThunk:
      printUnlessShortened("distributed thunk ")
    case .distributedAccessor:
      printUnlessShortened("distributed accessor for ")
    case .accessibleFunctionRecord:
      printUnlessShortened("accessible function runtime record for ")
    case .dynamicallyReplaceableFunctionKey:
      printUnlessShortened("dynamically replaceable key for ")
    case .dynamicallyReplaceableFunctionImpl:
      printUnlessShortened("dynamically replaceable thunk for ")
    case .dynamicallyReplaceableFunctionVar:
      printUnlessShortened("dynamically replaceable variable for ")
    case .backDeploymentThunk:
      printUnlessShortened("back deployment thunk for ")
    case .backDeploymentFallback:
      output.write("back deployment fallback for ")
    case .asyncFunctionPointer:
      output.write("async function pointer to ")
    case .coroFunctionPointer:
      output.write("coro function pointer to ")
    case .defaultOverride:
      output.write("default override of ")
    case .hasSymbolQuery:
      output.write("#_hasSymbol query for ")
    case .asyncAwaitResumePartialFunction:
      try printAsyncResumePartialFunction(
        node, named: " await resume partial function for ", depth: depth)
    case .asyncSuspendResumePartialFunction:
      try printAsyncResumePartialFunction(
        node, named: " suspend resume partial function for ", depth: depth)
    case .outlinedBridgedMethod:
      output.write("outlined bridged method (")
      output.write(try node.requiredText)
      output.write(") of ")
    case .outlinedVariable:
      try printOutlinedObject(node, named: "outlined variable #")
    case .outlinedReadOnlyObject:
      try printOutlinedObject(node, named: "outlined read-only object #")
    case .outlinedCopy:
      try printOutlinedValueOperation(node, named: "outlined copy of ", depth: depth)
    case .outlinedConsume:
      try printOutlinedValueOperation(node, named: "outlined consume of ", depth: depth)
    case .outlinedRetain:
      try print("outlined retain of ", then: node, depth: depth)
    case .outlinedRelease:
      try print("outlined release of ", then: node, depth: depth)
    case .outlinedInitializeWithTake, .outlinedInitializeWithTakeNoValueWitness:
      try print("outlined init with take of ", then: node, depth: depth)
    case .outlinedInitializeWithCopy, .outlinedInitializeWithCopyNoValueWitness:
      try print("outlined init with copy of ", then: node, depth: depth)
    case .outlinedAssignWithTake, .outlinedAssignWithTakeNoValueWitness:
      try print("outlined assign with take of ", then: node, depth: depth)
    case .outlinedAssignWithCopy, .outlinedAssignWithCopyNoValueWitness:
      try print("outlined assign with copy of ", then: node, depth: depth)
    case .outlinedDestroy, .outlinedDestroyNoValueWitness:
      try print("outlined destroy of ", then: node, depth: depth)
    case .outlinedEnumProjectDataForLoad:
      try print("outlined enum project data for load of ", then: node, depth: depth)
    case .outlinedEnumTagStore:
      try print("outlined enum tag store of ", then: node, depth: depth)
    case .outlinedEnumGetTag:
      try print("outlined enum get tag of ", then: node, depth: depth)
    case .checkedObjCAsyncCompletionHandlerImpl:
      try printCompletionHandlerImplementation(node, isChecked: true, depth: depth)
    case .objCAsyncCompletionHandlerImpl:
      try printCompletionHandlerImplementation(node, isChecked: false, depth: depth)

    // Metadata, descriptors and witness tables.
    case .typeMetadata:
      try print("type metadata for ", then: node, depth: depth)
    case .fullTypeMetadata:
      try print("full type metadata for ", then: node, depth: depth)
    case .typeMetadataAccessFunction:
      try print("type metadata accessor for ", then: node, depth: depth)
    case .typeMetadataInstantiationCache:
      try print("type metadata instantiation cache for ", then: node, depth: depth)
    case .typeMetadataInstantiationFunction:
      try print("type metadata instantiation function for ", then: node, depth: depth)
    case .typeMetadataSingletonInitializationCache:
      try print("type metadata singleton initialization cache for ", then: node, depth: depth)
    case .typeMetadataCompletionFunction:
      try print("type metadata completion function for ", then: node, depth: depth)
    case .typeMetadataDemanglingCache:
      try print("demangling cache variable for type metadata for ", then: node, depth: depth)
    case .typeMetadataMangledNameRef:
      try print("mangled name ref for type metadata for ", then: node, depth: depth)
    case .typeMetadataLazyCache:
      try print("lazy cache variable for type metadata for ", then: node, depth: depth)
    case .genericTypeMetadataPattern:
      try print("generic type metadata pattern for ", then: node, depth: depth)
    case .metaclass:
      try print("metaclass for ", then: node, depth: depth)
    case .canonicalSpecializedGenericMetaclass:
      try print("specialized generic metaclass for ", then: node, depth: depth)
    case .canonicalSpecializedGenericTypeMetadataAccessFunction:
      try print(
        "canonical specialized generic type metadata accessor for ", then: node, depth: depth)
    case .metadataInstantiationCache:
      try print("metadata instantiation cache for ", then: node, depth: depth)
    case .noncanonicalSpecializedGenericTypeMetadata:
      try print("noncanonical specialized generic type metadata for ", then: node, depth: depth)
    case .noncanonicalSpecializedGenericTypeMetadataCache:
      try print(
        "cache variable for noncanonical specialized generic type metadata for ", then: node,
        depth: depth)
    case .canonicalPrespecializedGenericTypeCachingOnceToken:
      try print(
        "flag for loading of canonical specialized generic type metadata for ", then: node,
        depth: depth)
    case .classMetadataBaseOffset:
      try print("class metadata base offset for ", then: node, depth: depth)
    case .objCMetadataUpdateFunction:
      try print("ObjC metadata update function for ", then: node, depth: depth)
    case .objCResilientClassStub:
      try print("ObjC resilient class stub for ", then: node, depth: depth)
    case .fullObjCResilientClassStub:
      try print("full ObjC resilient class stub for ", then: node, depth: depth)
    case .methodDescriptor:
      try print("method descriptor for ", then: node, depth: depth)
    case .methodLookupFunction:
      try print("method lookup function for ", then: node, depth: depth)
    case .propertyDescriptor:
      try print("property descriptor for ", then: node, depth: depth)
    case .nominalTypeDescriptor:
      try print("nominal type descriptor for ", then: node, depth: depth)
    case .nominalTypeDescriptorRecord:
      try print("nominal type descriptor runtime record for ", then: node, depth: depth)
    case .opaqueTypeDescriptor:
      try print("opaque type descriptor for ", then: node, depth: depth)
    case .opaqueTypeDescriptorRecord:
      try print("opaque type descriptor runtime record for ", then: node, depth: depth)
    case .opaqueTypeDescriptorAccessor:
      try print("opaque type descriptor accessor for ", then: node, depth: depth)
    case .opaqueTypeDescriptorAccessorImpl:
      try print("opaque type descriptor accessor impl for ", then: node, depth: depth)
    case .opaqueTypeDescriptorAccessorKey:
      try print("opaque type descriptor accessor key for ", then: node, depth: depth)
    case .opaqueTypeDescriptorAccessorVar:
      try print("opaque type descriptor accessor var for ", then: node, depth: depth)
    case .protocolDescriptor:
      try print("protocol descriptor for ", then: node, depth: depth)
    case .protocolDescriptorRecord:
      try print("protocol descriptor runtime record for ", then: node, depth: depth)
    case .protocolRequirementsBaseDescriptor:
      try print("protocol requirements base descriptor for ", then: node, depth: depth)
    case .protocolSelfConformanceDescriptor:
      try print("protocol self-conformance descriptor for ", then: node, depth: depth)
    case .protocolConformanceDescriptor:
      try print("protocol conformance descriptor for ", then: node, depth: depth)
    case .protocolConformanceDescriptorRecord:
      try print("protocol conformance descriptor runtime record for ", then: node, depth: depth)
    case .associatedTypeDescriptor:
      try print("associated type descriptor for ", then: node, depth: depth)
    case .defaultAssociatedTypeMetadataAccessor:
      try print("default associated type metadata accessor for ", then: node, depth: depth)
    case .moduleDescriptor:
      try print("module descriptor ", then: node, depth: depth)
    case .anonymousDescriptor:
      try print("anonymous descriptor ", then: node, depth: depth)
    case .extensionDescriptor:
      try print("extension descriptor ", then: node, depth: depth)
    case .reflectionMetadataBuiltinDescriptor:
      try print("reflection metadata builtin descriptor ", then: node, depth: depth)
    case .reflectionMetadataFieldDescriptor:
      try print("reflection metadata field descriptor ", then: node, depth: depth)
    case .reflectionMetadataAssocTypeDescriptor:
      try print("reflection metadata associated type descriptor ", then: node, depth: depth)
    case .reflectionMetadataSuperclassDescriptor:
      try print("reflection metadata superclass descriptor ", then: node, depth: depth)
    case .coroutineContinuationPrototype:
      try print("coroutine continuation prototype for ", then: node, depth: depth)
    case .uniquable:
      try print("uniquable ", then: node, depth: depth)
    case .enumCase:
      try print("enum case for ", then: node, depth: depth)
    case .fieldOffset:
      try printFieldOffset(node, depth: depth)
    case .directness:
      try printDirectness(node)
    case .valueWitness:
      try printValueWitness(node, depth: depth)
    case .valueWitnessTable:
      try print("value witness table for ", then: node, depth: depth)
    case .protocolWitnessTable:
      try print("protocol witness table for ", then: node, depth: depth)
    case .protocolWitnessTableAccessor:
      try print("protocol witness table accessor for ", then: node, depth: depth)
    case .protocolWitnessTablePattern:
      try print("protocol witness table pattern for ", then: node, depth: depth)
    case .protocolSelfConformanceWitnessTable:
      try print("protocol self-conformance witness table for ", then: node, depth: depth)
    case .genericProtocolWitnessTable:
      try print("generic protocol witness table for ", then: node, depth: depth)
    case .genericProtocolWitnessTableInstantiationFunction:
      try print(
        "instantiation function for generic protocol witness table for ", then: node, depth: depth)
    case .resilientProtocolWitnessTable:
      try print("resilient protocol witness table for ", then: node, depth: depth)
    case .lazyProtocolWitnessTableAccessor:
      try printLazyWitnessTable(
        node, named: "lazy protocol witness table accessor for type ", depth: depth)
    case .lazyProtocolWitnessTableCacheVariable:
      try printLazyWitnessTable(
        node, named: "lazy protocol witness table cache variable for type ", depth: depth)
    case .protocolWitness:
      try printProtocolWitness(node, depth: depth)
    case .protocolSelfConformanceWitness:
      try print("protocol self-conformance witness for ", then: node, depth: depth)
    case .associatedConformanceDescriptor:
      try printAssociatedConformance(
        node, named: "associated conformance descriptor for ", depth: depth)
    case .defaultAssociatedConformanceAccessor:
      try printAssociatedConformance(
        node, named: "default associated conformance accessor for ", depth: depth)
    case .baseConformanceDescriptor:
      try printBaseConformanceDescriptor(node, depth: depth)
    case .associatedTypeMetadataAccessor:
      try printAssociatedTypeMetadataAccessor(node, depth: depth)
    case .associatedTypeWitnessTableAccessor:
      try printAssociatedTypeWitnessTableAccessor(node, depth: depth)
    case .baseWitnessTableAccessor:
      try printBaseWitnessTableAccessor(node, depth: depth)
    case .globalVariableOnceToken:
      try printGlobalVariableOnce(node, named: "one-time initialization token for ", depth: depth)
    case .globalVariableOnceFunction:
      try printGlobalVariableOnce(
        node, named: "one-time initialization function for ", depth: depth)
    case .globalVariableOnceDeclList:
      try printGlobalVariableOnceDeclarations(node, depth: depth)
    case .accessorFunctionReference:
      output.write("accessor function at ")
      output.write(try node.requiredIndex)
    case .protocolConformance:
      try printProtocolConformance(node, depth: depth)

    // Protocol conformances.
    case .anyProtocolConformanceList:
      try printConformanceList(node, depth: depth)
    case .concreteProtocolConformance:
      try printConcreteConformance(node, depth: depth)
    case .packProtocolConformance:
      output.write("pack protocol conformance ")
      try printChildren(of: node, depth: depth)
    case .dependentAssociatedConformance:
      output.write("dependent associated conformance ")
      try printChildren(of: node, depth: depth)
    case .dependentProtocolConformanceAssociated:
      try printDependentConformance(
        node, named: "dependent associated protocol conformance ", depth: depth)
    case .dependentProtocolConformanceInherited:
      try printDependentConformance(
        node, named: "dependent inherited protocol conformance ", depth: depth)
    case .dependentProtocolConformanceRoot:
      try printDependentConformance(
        node, named: "dependent root protocol conformance ", depth: depth)
    case .dependentProtocolConformanceOpaque:
      try printOpaqueConformance(node, depth: depth)
    case .protocolConformanceRefInTypeModule:
      output.write("protocol conformance ref (type's module) ")
      try printChildren(of: node, depth: depth)
    case .protocolConformanceRefInProtocolModule:
      output.write("protocol conformance ref (protocol's module) ")
      try printChildren(of: node, depth: depth)
    case .protocolConformanceRefInOtherModule:
      output.write("protocol conformance ref (retroactive) ")
      try printChildren(of: node, depth: depth)
    case .retroactiveConformance:
      try printRetroactiveConformance(node, depth: depth)
    case .typeList:
      try printChildren(of: node, depth: depth)
    }
    return nil
  }
}
