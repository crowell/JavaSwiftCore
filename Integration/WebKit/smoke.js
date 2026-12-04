stages.push("external classic");

function finish() {
    if (!ready.modules || !ready.load || ready.finished) return;
    ready.finished = true;
    const button = document.getElementById("button");
    const attribute = button.onclick;
    if (typeof attribute === "function" && attribute === button.onclick) stages.push("handler getter");
    const removed = () => stages.push("removed listener fired");
    button.addEventListener("click", removed);
    button.removeEventListener("click", removed);
    function once(event) {
        if (this === button && event.currentTarget === button && event.defaultPrevented)
            stages.push("registered listener");
    }
    button.addEventListener("click", once, { once: true });
    button.addEventListener("click", once);
    button.click();
    button.onclick = function(event) {
        if (this === button && event.type === "click") stages.push("property handler");
    };
    button.click();
    queueMicrotask(() => stages.push("microtask"));
    const timer = setInterval(function(value) {
        clearInterval(timer);
        if (this === window && value === 42 && eval("moduleRuns") === 1) stages.push("timer");
        document.getElementById("report").click();
    }, 5, 42);
}

function reportPage() {
    const expected = "classic,promise,external classic,external module,live binding,dynamic import,handler getter,attribute,registered listener,property handler,microtask,timer";
    const engine = typeof document.createElement === "function" ? "JavaScriptCore" : "JavaSwiftCore";
    document.title = stages.join(",") === expected ? engine + " — page scripts passed" : "FAIL — " + stages.join(",");
    // The test server observes the title through a same-origin link.
    return "<!doctype html><meta charset=utf-8><title>" + document.title + "</title><p>" + document.title + "</p>" + testObservation();
}

function testObservation() { return ""; }
