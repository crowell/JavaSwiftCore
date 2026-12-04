import { value, increment } from "./value.mjs";
increment();
const again = await import("./value.mjs");
const extra = await import("./extra.mjs");
postMessage({identity:extra.identity(), count:again.value+value, isolated:typeof document === "undefined"});
