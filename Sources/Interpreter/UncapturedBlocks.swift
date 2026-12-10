// A strict function with no way to capture its local environment can keep
// distinct block bindings in its activation. Clear each block's slots on
// entry for the TDZ and on exit to release references at the original point.
struct UncapturedBlocks {
    let bindings: [Units: BindingKind]
    private let resets: [(pc: Int, names: [Units])]
    private let iterations: [Int]

    private let branches: [(pc: Int, target: Int)]

    init?(_ program: Program, parameters: Parameters, generator: Bool = false) {
        let code = program.code
        guard code.count <= 1024, program.strict, parameters.simple, program.declarations.isEmpty,
              generator || code.contains(where: {
                  switch $0 { case .nextIteration, .freshIteration: true; default: false }
              }),
              code.contains(where: { if case .call = $0 { true } else { false } }) else { return nil }
        var bindings = program.bindings
        let parameters = Set(parameters.names.map { Units($0.utf16) })
        var stack: [(pc: Int, names: [Units])] = []
        var ranges: [Units: Range<Int>] = [:]
        var references: [(pc: Int, key: Units)] = []
        var resets: [(pc: Int, names: [Units])] = []
        var iterations: [Int] = []
        var branches: [(pc: Int, target: Int)] = []
        for (pc, op) in code.enumerated() {
            switch op {
            case .enterBlock(let kinds, let functions):
                guard functions.isEmpty else { return nil }
                for (name, kind) in kinds {
                    guard kind == .mutable || kind == .constant,
                          bindings[name] == nil, !parameters.contains(name) else { return nil }
                    bindings[name] = kind
                }
                let block = (pc:pc, names:Array(kinds.keys))
                stack.append(block)
                resets.append(block)
            case .leave:
                guard let block = stack.popLast() else { return nil }
                for name in block.names { ranges[name] = block.pc..<pc }
                resets.append((pc,block.names))
            case .freshIteration:
                // Unlike a counted loop, for-of initializes the binding
                // afresh. Clear it before the next binding initialization.
                guard let block = stack.last else { return nil }
                resets.append((pc,block.names))
            case .nextIteration:
                guard !stack.isEmpty else { return nil }
                iterations.append(pc)
            case .name(let name), .initialize(let name), .storeName(let name,_):
                guard name != "eval", name != "arguments" else { return nil }
                references.append((pc,Units(name.utf16)))
            case .branch(let target,let count,let handlers):
                guard handlers == 0 else { return nil }
                if count != 0 {
                    // All intervening scopes have been flattened. No handler
                    // or iterator cleanup may be skipped on an abrupt edge.
                    guard generator, count <= stack.count else { return nil }
                    branches.append((pc,target))
                }
            case .iterate, .advanceIterator, .closeIteration:
                guard !generator else { return nil }
            case .yieldValue, .yieldDelegate, .argumentList, .appendArgument:
                guard generator else { return nil }
            case .push, .read, .property, .thisValue, .prepareCall, .call, .finishReturn,
                 .jump, .jumpIfFalse, .duplicate, .readForUpdate, .discard, .update,
                 .clearCompletion, .unary, .binary, .assign, .shortCircuit, .complete,
                 .raise, .patternObject, .patternKey, .patternProperty, .swap:
                break
            default:
                // Closures, direct eval, handlers and instructions with
                // additional scope effects continue to use real block scopes.
                return nil
            }
        }
        guard stack.isEmpty, !ranges.isEmpty else { return nil }
        for (pc,key) in references {
            if let range = ranges[key], !range.contains(pc) { return nil }
        }
        self.bindings = bindings
        self.resets = resets
        self.iterations = iterations
        self.branches = branches
    }

    func apply(to code: inout [Instruction], layout: SimpleActivation) {
        for reset in resets {
            code[reset.pc] = .resetBlockLocals(reset.names.map { layout.slots[$0]! })
        }
        // No closure can distinguish consecutive bindings for the counter.
        for branch in branches { code[branch.pc] = .jump(branch.target) }
        for pc in iterations { code[pc] = .jump(pc+1) }
    }
}
