// Built into the Swift realm before page scripts can modify its intrinsics.
const exceptionSlots = new WeakMap();
const exceptionGet = WeakMap.prototype.get.bind(exceptionSlots);
const exceptionSet = WeakMap.prototype.set.bind(exceptionSlots);
const ownExceptionCode = Object.prototype.hasOwnProperty.bind(exceptionCodes);
const illegalExceptionReceiver = TypeError;
function exceptionData(value) {
    const data = exceptionGet(value);
    if (!data) throw new illegalExceptionReceiver("Illegal invocation");
    return data;
}
class DOMException extends Error {
    constructor(message = "", name = "Error") {
        super();
        message = `${message}`;
        name = `${name}`;
        exceptionSet(this, {message, name, code:ownExceptionCode(name) ? +exceptionCodes[name] : 0});
    }
    get message() { return exceptionData(this).message; }
    get name() { return exceptionData(this).name; }
    get code() { return exceptionData(this).code; }
}
for (const key of ["message", "name", "code"])
    Object.defineProperty(DOMException.prototype, key, {enumerable:true});
Object.defineProperty(DOMException.prototype, Symbol.toStringTag, {value:"DOMException", configurable:true});
for (const [key, value] of Object.entries(exceptionConstants)) {
    Object.defineProperty(DOMException, key, {value, enumerable:true});
    Object.defineProperty(DOMException.prototype, key, {value, enumerable:true});
}
function makeDOMException(message, name) { return new DOMException(message, name); }
