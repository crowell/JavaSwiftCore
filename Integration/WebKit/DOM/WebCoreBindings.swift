import Foundation
import Interpreter
import WebCoreDOM

private func units(_ text: SwiftDOM.Text) -> [UInt16] {
    (0..<text.size()).map { text.unitAt($0) }
}

private final class NodeOwner {
    let result: SwiftDOM.Result
    init(_ result: SwiftDOM.Result) { self.result = result }
}

@objc(WebJavaSwiftDOMBindings)
public final class WebCoreBindings: NSObject {
    private static func node(_ result: SwiftDOM.Result) -> WebDOMResult {
        if let name = htmlInterfaceName(result.htmlInterface) {
            return .htmlElement(result.number, interface: name, owner: NodeOwner(result))
        }
        switch result.kind {
        case .node: return .node(result.number, type: Int(result.nodeType), owner: NodeOwner(result))
        case .scriptElement: return .scriptElement(result.number, NodeOwner(result))
        default: return .invalidReceiver
        }
    }

    @objc(installIn:documentIdentifier:)
    public static func install(in realm: WebKitDocumentRealm, documentIdentifier: UInt64) {
        realm.installDOMNodeInterface(constants: webCoreNodeConstants)
        realm.installDOMNodeLists()
        realm.installDOMNodeLookup { identifier in
            let result = SwiftDOM.lookupNode(documentIdentifier, identifier)
            return node(result)
        }
        installGeneratedDOM { name, surface, kind, member in
            realm.bindDOMMember(name, on: surface, kind: kind) { receiver, argument in
                var args = SwiftDOM.Arguments()
                var text = SwiftDOM.Text()
                for unit in argument.text { text.append(unit) }
                args.text = text
                args.firstNode = argument.firstNode
                args.secondNode = argument.secondNode
                args.booleanValue = argument.boolean
                args.integerValue = argument.integer
                args.usesNullRegistry = argument.usesNullRegistry
                let result = SwiftDOM.read(documentIdentifier, receiver, member, args)
                switch result.kind {
                case .invalidReceiver: return .invalidReceiver
                case .nullValue: return .null
                case .undefined: return .undefined
                case .boolean: return .boolean(result.number != 0)
                case .number: return .number(result.number)
                case .text:
                    return .string(units(result.text))
                case .exception: return .exception(name: units(result.exceptionName), message: units(result.text))
                case .typeError: return .typeError(units(result.text))
                case .nodeList:
                    let owner = NodeOwner(result)
                    return .nodeList(length: { owner.result.listLength() }, item: { index in
                        let child = owner.result.listItem(index)
                        return child.kind == .document ? .document : child.kind == .nullValue ? .null : node(child)
                    })
                case .node, .scriptElement: return node(result)
                case .argument: return .argument(Int(result.number))
                case .document: return .document
                @unknown default: return .invalidReceiver
                }
            }
        }
    }
}
