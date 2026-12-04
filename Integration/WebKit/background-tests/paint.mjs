import { identity } from "./extra.mjs";
registerPaint("swift-tile", class {
    paint(ctx, size) {
        ctx.fillStyle = "green";
        ctx.fillRect(0, 0, size.width, size.height);
        console.log("background-paint-callback " + identity());
    }
});
