// WebKit content rules compile a restricted legacy ECMAScript regular expression
// into network-filter transitions. Numeric escapes in this grammar are octal or
// identity escapes even when the pattern contains a capturing group.
#if os(macOS)
@objc(WebJavaSwiftCoreFilterToken)
#endif
public enum WebKitFilterToken: Int {
    case character, dot, beginClass, classRange, beginGroup, endGroup
    case start, end, optional, star, plus
    case unsupportedClass, unsupportedClassMember, unsupportedGroup, backReference
    case wordBoundary, disjunction, invalidQuantifier, nonASCII
}

struct ContentRulePattern {
    private enum Group { case ordinary, lookahead, lookbehind }
    private var lexer: RXParser
    private struct Scope {
        let group: Group
        var alternative: Set<Units> = []
        var previousAlternatives: Set<Units> = []
    }
    private var scopes = [Scope(group: .ordinary)]
    private var activeNames: Set<Units> = []
    private var namedCaptures: Set<Units> = []
    private var unresolvedNamedEscape = false

    init(_ units: Units) throws {
        guard units.count <= 1024 * 1024 else { throw RXSyntax.pattern("pattern is too large") }
        lexer = RXParser(units, try RXFlags([]))
    }

    mutating func parse(_ emit: (WebKitFilterToken, UInt32, UInt32) -> Void) throws {
        var quantifiable = false
        while let character = lexer.peek() {
            if let (minimum, maximum) = try lexer.quantifier(forContentRule: true) {
                guard quantifiable else { throw RXSyntax.pattern("unexpected quantifier") }
                _ = lexer.take(63) // Greediness has no effect on a URL-filter transition.
                switch (minimum, maximum) {
                case (0, 1): emit(.optional, 0, 0)
                case (0, nil): emit(.star, 0, 0)
                case (1, nil): emit(.plus, 0, 0)
                default: emit(.invalidQuantifier, 0, 0)
                }
                quantifiable = false
                continue
            }
            lexer.i += 1
            quantifiable = true
            switch character {
            case 40:
                try beginGroup(emit)
                quantifiable = false
            case 41:
                guard scopes.count > 1 else { throw RXSyntax.pattern("unmatched parenthesis") }
                let scope = scopes.removeLast()
                activeNames.formUnion(scope.previousAlternatives)
                scopes[scopes.count - 1].alternative.formUnion(scope.alternative)
                scopes[scopes.count - 1].alternative.formUnion(scope.previousAlternatives)
                emit(.endGroup, 0, 0)
                quantifiable = scope.group != .lookbehind
            case 124:
                // Names in sibling alternatives can repeat. Names inherited
                // from an enclosing alternative stay active across this bar.
                var scope = scopes.removeLast()
                activeNames.subtract(scope.alternative)
                scope.previousAlternatives.formUnion(scope.alternative)
                scope.alternative.removeAll()
                scopes.append(scope)
                emit(.disjunction, 0, 0)
                quantifiable = false
            case 36, 94:
                emit(character == 36 ? .end : .start, 0, 0)
                quantifiable = false
            case 46: emit(.dot, 0, 0)
            case 91:
                let inverted = lexer.peek() == 94
                let set = try lexer.characterClass(0)
                emit(.beginClass, inverted ? 1 : 0, 0)
                let members: RXSet
                if case .inverse(let inner) = set { members = inner } else { members = set }
                guard case .union(let ranges) = members else { throw InterpreterFault.invalidProgram }
                for item in ranges {
                    if case .range(let first, let last) = item {
                        emit(last > 127 ? .nonASCII : .classRange, first, last)
                    } else { emit(.unsupportedClassMember, 0, 0) }
                }
            case 92:
                if lexer.take(98) || lexer.take(66) {
                    emit(.wordBoundary, 0, 0)
                    quantifiable = false
                } else if lexer.peek() == 107 && !namedCaptures.isEmpty {
                    lexer.i += 1
                    guard lexer.take(60), namedCaptures.contains(try lexer.groupName()) else {
                        throw RXSyntax.pattern("invalid named backreference")
                    }
                    emit(.backReference, 0, 0)
                } else {
                    if lexer.peek() == 107 { unresolvedNamedEscape = true }
                    let escaped = try lexer.escape(inClass: false)
                    if case .range(let value, _) = escaped { emit(value > 127 ? .nonASCII : .character, value, 0) }
                    else { emit(.unsupportedClass, 0, 0) }
                }
            default: emit(character > 127 ? .nonASCII : .character, character, 0)
            }
        }
        guard scopes.count == 1, !(unresolvedNamedEscape && !namedCaptures.isEmpty) else {
            throw RXSyntax.pattern("invalid group or forward reference")
        }
    }

    private mutating func beginGroup(_ emit: (WebKitFilterToken, UInt32, UInt32) -> Void) throws {
        guard lexer.take(63), !lexer.take(58) else {
            scopes.append(Scope(group: .ordinary))
            emit(.beginGroup, 0, 0)
            return
        }
        if lexer.take(61) || lexer.take(33) {
            scopes.append(Scope(group: .lookahead))
        } else if lexer.take(60) {
            if lexer.take(61) || lexer.take(33) {
                scopes.append(Scope(group: .lookbehind))
            } else {
                let name = try lexer.groupName()
                guard activeNames.insert(name).inserted else { throw RXSyntax.pattern("duplicate group name") }
                scopes[scopes.count - 1].alternative.insert(name)
                namedCaptures.insert(name)
                scopes.append(Scope(group: .ordinary))
                emit(.beginGroup, 0, 0)
                return
            }
        } else {
            var flags: Set<UInt32> = []
            var removing = false
            var removedFlag = false
            while let flag = lexer.peek(), flag == 45 || [105, 109, 115].contains(flag) {
                if flag == 45 {
                    guard !removing else { throw RXSyntax.flags }
                    removing = true
                } else {
                    guard flags.insert(flag).inserted else { throw RXSyntax.flags }
                    if removing { removedFlag = true }
                }
                lexer.i += 1
            }
            guard !flags.isEmpty, !removing || removedFlag, lexer.take(58) else { throw RXSyntax.flags }
            scopes.append(Scope(group: .ordinary))
        }
        emit(.unsupportedGroup, 0, 0)
    }
}
