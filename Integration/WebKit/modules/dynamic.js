import data from "./data.json" with { type: "json" };
export const answer = await Promise.resolve(data.answer);
