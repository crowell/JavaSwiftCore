#pragma once

#include <cstdint>
#include <memory>
#include <string>

namespace SwiftDOM {

// Web IDL DOMString can contain unpaired UTF-16 surrogates.
class Text {
public:
    size_t size() const { return m_units.size(); }
    uint16_t unitAt(size_t index) const { return m_units.at(index); }
    void append(uint16_t unit) { m_units.push_back(unit); }

private:
    std::u16string m_units;
};

#include "HTMLInterface.h"

class NodeListOwner;

struct Result {
    enum class Kind { invalidReceiver, nullValue, undefined, boolean, number, text, node, scriptElement, document, nodeList, exception, typeError, argument };
    Result() = default;
    Result(Kind tag, int64_t value = 0) : kind(tag), number(value) { }
    Kind kind { Kind::invalidReceiver };
    int64_t number { 0 };
    unsigned nodeType { 0 };
    HTMLInterface htmlInterface { HTMLInterface::none };
    Text text;
    Text exceptionName;
    // The native reference follows the lifetime of the Swift wrapper.
    std::shared_ptr<void> owner;
    std::shared_ptr<NodeListOwner> list;
    uint32_t listLength() const;
    Result listItem(uint32_t) const;
};

#include "DOMMembers.h"

struct Arguments {
    Text text;
    int64_t firstNode { 0 };
    int64_t secondNode { 0 };
    int64_t integerValue { 0 };
    bool booleanValue { false };
    bool usesNullRegistry { false };
};

Result read(uint64_t document, int64_t receiver, Member, const Arguments&);
Result lookupNode(uint64_t document, int64_t identifier);
}
