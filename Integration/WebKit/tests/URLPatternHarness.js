// Run the pinned WPT URLPattern data driver in batches so each case gets
// a fresh script task. The WebKit fixture observes the rendered result.
const cases = [];
function test(fn, name) { cases.push([fn, name]); }
function assert_equals(actual, expected, label) {
    if (!Object.is(actual, expected))
        throw Error(label + " expected " + String(expected) + ", got " + String(actual));
}
function assert_object_equals(actual, expected, label) {
    if (expected === null || typeof expected !== "object") {
        assert_equals(actual, expected, label);
        return;
    }
    const keys = Object.keys(expected).sort();
    assert_equals(JSON.stringify(Object.keys(actual).sort()), JSON.stringify(keys), label + " keys");
    for (const key of keys) assert_object_equals(actual[key], expected[key], label + "." + key);
}
function assert_throws_js(type, fn, label) {
    try { fn(); } catch (error) {
        if (error instanceof type) return;
        throw Error(label + " threw " + error);
    }
    throw Error(label + " did not throw");
}
function reportFailure(error) {
    fetch("/probe-failed/" + encodeURIComponent(String(error).slice(0, 512)));
}
function promise_test(load) {
    load().then(() => {
        if (!cases.length) throw Error("The URLPattern driver registered no cases");
        const tasks = new MessageChannel();
        let index = 0;
        function next() {
            try {
                const end = Math.min(index + 4, cases.length);
                for (; index < end; ++index) cases[index][0]();
                if (index < cases.length) tasks.port2.postMessage(null);
                else {
                    tasks.port1.close();
                    tasks.port2.close();
                    document.getElementById("result").id = "passed";
                }
            } catch (error) { reportFailure("Case " + index + " " + cases[index][1] + " " + error); }
        }
        tasks.port1.onmessage = next;
        next();
    }).catch(reportFailure);
}
