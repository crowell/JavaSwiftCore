#if os(macOS)
public enum WebDOMInterface: Equatable {
    case node, element, scriptElement, document, parentNode, characterData, documentType, documentFragment, nonDocumentTypeChildNode

    case htmlElement(String)

    func accepts(nodeType: Int, htmlInterface: String?) -> Bool {
        switch self {
        case .node: return nodeType > 0
        case .element: return nodeType == 1
        case .scriptElement: return htmlInterface == "HTMLScriptElement"
        case .htmlElement(let name): return name == "HTMLElement" ? htmlInterface != nil : htmlInterface == name
        case .document: return nodeType == 9
        case .documentType: return nodeType == 10
        case .documentFragment: return nodeType == 11
        case .parentNode: return nodeType == 1 || nodeType == 9 || nodeType == 11
        case .characterData: return [3, 4, 7, 8].contains(nodeType)
        case .nonDocumentTypeChildNode: return nodeType == 1 || WebDOMInterface.characterData.accepts(nodeType: nodeType, htmlInterface: htmlInterface)
        }
    }
}
public enum WebDOMMember {
    case getter, childNodesGetter, rootNode, method, stringMethod, nullableTextSetter, characterDataSetter
    case nodeMethod, nullableNodeMethod, twoNodeMethod, nodeAndNullableNodeMethod, createElement

    case stringSetter, scalarStringSetter, booleanSetter, longSetter, unsignedLongSetter

    var isGetter: Bool { self == .getter || self == .childNodesGetter }

    var isSetter: Bool {
        switch self {
        case .nullableTextSetter, .characterDataSetter, .stringSetter, .scalarStringSetter, .booleanSetter, .longSetter, .unsignedLongSetter: return true
        default: return false
        }
    }

    var length: Int {
        switch self {
        case .getter, .childNodesGetter, .rootNode, .method: return 0
        case .twoNodeMethod, .nodeAndNullableNodeMethod: return 2
        default: return 1
        }
    }
}

public struct WebDOMArguments {
    public var text: [UInt16] = []
    public var firstNode: Int64 = 0
    public var secondNode: Int64 = 0
    public var boolean = false
    public var integer: Int64 = 0
    public var usesNullRegistry = false
}

public enum WebDOMResult {
    case invalidReceiver, null, undefined, document
    case boolean(Bool), number(Int64), string([UInt16])
    case nodeList(length: () -> UInt32, item: (UInt32) -> WebDOMResult)
    case element(Int64, AnyObject)
    case node(Int64, type: Int, owner: AnyObject)
    case scriptElement(Int64, AnyObject)
    case htmlElement(Int64, interface: String, owner: AnyObject)
    case argument(Int)
    case typeError([UInt16])
    case exception(name: [UInt16], message: [UInt16])
}
#endif
