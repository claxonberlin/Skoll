// Shared pieces of the provider pages' pane (Safety).

import { esc, sym } from "./common.js";

export function glyph(option, big = false) {
  if (!option) return `<span class="app-glyph none ${big ? "big" : ""}">${sym("nosign", big ? 20 : 16)}</span>`;
  return `<span class="app-glyph ${big ? "big" : ""}" style="--c:${esc(option.accent)}">${sym(option.symbol, big ? 20 : 16)}</span>`;
}
