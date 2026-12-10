// An arrow passed directly to a method can stay in the caller's registers
// while all intervening functions only forward it. Neither the arrow nor the
// enclosing environment has a guest identity until the first observable use.
final class InlineCallback {
    let callee: AccessPath
    let forward: ForwardingCall
    let preparation: FunctionPreparation
    let cost: Int
    let captures: [Units:Int]
    let slots: [Int:Int]
    let projection: ForwardingCall.Projection?

    init?(_ function: FunctionCode) {
        let body = function.body, code = body.code
        guard body.strict, function.parameters.simple, body.declarations.isEmpty,
              let layout = body.activation, !code.isEmpty else { return nil }
        let start: Int
        if case .clearCompletion = code[0] { start = 1 } else { start = 0 }
        guard start < code.count, let callee = AccessPath(code,at:start), callee.callee else { return nil }
        let pc = start + callee.length
        guard pc+3 == code.count, case .closure(let arrow) = code[pc],
              arrow.arrow, !arrow.asynchronous, !arrow.generator, !arrow.usesComputedName,
              case .forwardingCall(let forward,_) = arrow.body.code.first,
              forward.callPC+1 < arrow.body.code.count, case .finishReturn = arrow.body.code[forward.callPC+1],
              case .call(1,false) = code[pc+1], case .complete = code[pc+2] else { return nil }
        self.callee = callee
        self.forward = forward
        preparation = arrow.preparation
        cost = start + callee.cost + 3
        let positions = Dictionary(uniqueKeysWithValues:layout.parameterSlots.enumerated().map { ($0.element,$0.offset) })
        slots = positions
        captures = layout.slots.compactMapValues { positions[$0] }
        projection = forward.projection(captures:captures)
    }

    struct Binding {
        let plan: InlineCallback
        let arguments: RegisterFunction.Arguments
        let receiver: Value?

        let deferredLast: Bool

        // A missing actual argument is undefined. A deferred argument has
        // no value until the original closure instruction executes.
        func argument(_ index: Int) -> Value? {
            if deferredLast && index == arguments.count { return nil }
            return index < arguments.count ? arguments[index] : .undefined
        }
    }

    func run(in realm: JavaScriptRealm, arguments: RegisterFunction.Arguments, receiver: Value?, budget: Int, depth: Int = 0, deferredLast: Bool = false) -> Int? {
        guard depth < 5, preparation.called, budget > cost else { return nil }
        let binding = Binding(plan:self,arguments:arguments,receiver:receiver,deferredLast:deferredLast)
        guard let (target,base) = callee.read(valueAt:{ slots[$0].flatMap(binding.argument) },receiver:receiver,realm:realm),
              let fn = realm.relayCallee(target),
              let program = fn.function.preparation.relay(for:fn.function,parameter:0),
              case .returned(_,let spent) = program.relay(in:realm,closure:fn,receiver:base,
                  arguments:.values([]),binding:binding,budget:budget-cost,depth:depth+1) else { return nil }
        return spent + cost
    }
}
