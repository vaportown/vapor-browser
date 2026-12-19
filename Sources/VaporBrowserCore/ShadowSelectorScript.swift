// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

/// Page script helpers for selectors that cross open shadow roots with `>>>`.
public enum ShadowSelectorScript {
    /// `splitTopLevel(selector, token)` splits outside quotes, brackets, and parentheses.
    public static let splitTopLevel = #"""
    const splitTopLevel = (sel, token) => {
      const out = [];
      let cur = '';
      let depth = 0;
      let quote = '';
      let escaped = false;
      for (let i = 0; i < sel.length; i += 1) {
        const ch = sel[i];
        if (quote) {
          cur += ch;
          if (escaped) {
            escaped = false;
          } else if (ch === '\\') {
            escaped = true;
          } else if (ch === quote) {
            quote = '';
          }
        } else if (ch === '"' || ch === "'") {
          quote = ch;
          cur += ch;
        } else if (ch === '[' || ch === '(') {
          depth += 1;
          cur += ch;
        } else if (ch === ']' || ch === ')') {
          depth = Math.max(0, depth - 1);
          cur += ch;
        } else if (depth === 0 && sel.startsWith(token, i)) {
          if (cur.trim()) out.push(cur.trim());
          cur = '';
          i += token.length - 1;
        } else {
          cur += ch;
        }
      }
      if (cur.trim()) out.push(cur.trim());
      return out;
    };

    """#
}
