import { identity } from "./extra.mjs";
addEventListener("install", e => e.waitUntil(skipWaiting()));
addEventListener("activate", e => e.waitUntil(clients.claim()));
addEventListener("message", e => e.ports[0].postMessage([identity(), e.data + 1]));
addEventListener("fetch", e => {
    if (e.request.url.endsWith("/intercept"))
        e.respondWith(Promise.resolve(new Response(identity())));
});
