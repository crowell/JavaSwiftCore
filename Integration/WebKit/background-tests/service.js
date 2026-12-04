importScripts("helper.js");
addEventListener("install", e => e.waitUntil(self.skipWaiting()));
addEventListener("activate", e => e.waitUntil(clients.claim()));
addEventListener("message", e => e.ports[0].postMessage([engine(),e.data+1]));
addEventListener("fetch", e => {
    if (e.request.url.endsWith("/intercept"))
        e.respondWith(Promise.resolve(new Response(engine())));
});
