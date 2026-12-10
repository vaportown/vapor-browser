// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
import WebKit

/// The `town.vapor.view` script. It runs in its own content world, so the page cannot
/// read or replace it, and in every frame it can reach. It reports damage hints, the
/// focused field's kind, sensitive fields, and content a snapshot may leave out; it
/// stops native popups from opening in the page and asks for a picker instead.
public enum RemoteViewPageScript {
    public static let worldName = "town.vapor.view"
    public static let handlerName = "townVaporView"

    @MainActor public static var world: WKContentWorld { .world(name: worldName) }

    public static let source = #"""
    (() => {
      if (window.__townVaporView) return;
      const post = (message) => {
        try { window.webkit.messageHandlers.townVaporView.postMessage(message); } catch (_) {}
      };
      const top = window === window.top;

      // Damage hints, coalesced to one message per display frame.
      const pending = new Set();
      let scheduled = false;
      const flush = () => {
        scheduled = false;
        if (!pending.size) return;
        post({ type: 'damage', kinds: [...pending].sort(), top });
        pending.clear();
      };
      const hint = (kind) => {
        pending.add(kind);
        if (scheduled) return;
        scheduled = true;
        requestAnimationFrame(flush);
      };
      const watch = () => {
        // The observer's callback runs as a microtask, so it needs no animation frame: a
        // hidden page, which runs none, still sends this hint at once.
        new MutationObserver(() => { hint('mutation'); post({ type: 'mutated', top }); }).observe(document, {
          subtree: true, childList: true, attributes: true, characterData: true,
        });
      };
      if (document.documentElement) watch(); else document.addEventListener('DOMContentLoaded', watch, { once: true });
      addEventListener('scroll', () => hint('scroll'), { capture: true, passive: true });
      addEventListener('resize', () => hint('resize'), { passive: true });
      for (const kind of ['animationstart', 'animationend', 'transitionrun', 'transitionend']) {
        addEventListener(kind, () => hint('animation'), { capture: true, passive: true });
      }
      for (const kind of ['play', 'pause', 'ended']) {
        addEventListener(kind, () => hint('media'), { capture: true, passive: true });
      }

      // The focused field: its kind and rectangle, never its value.
      const kindOf = (el) => {
        if (!el) return null;
        const auto = (el.getAttribute && (el.getAttribute('autocomplete') || '')).toLowerCase();
        if (auto.split(/\s+/).includes('one-time-code')) return 'one-time-code';
        if (el.isContentEditable) return 'contenteditable';
        if (el.tagName === 'TEXTAREA') return 'textarea';
        if (el.tagName !== 'INPUT') return null;
        const type = (el.type || 'text').toLowerCase();
        return ['text', 'email', 'number', 'tel', 'url', 'search', 'password'].includes(type) ? type : null;
      };
      const sensitiveField = (el) => {
        if (!el || !el.getAttribute) return false;
        if ((el.type || '').toLowerCase() === 'password') return true;
        const tokens = (el.getAttribute('autocomplete') || '').toLowerCase().split(/\s+/);
        return tokens.some((t) => t === 'current-password' || t === 'new-password' || t === 'one-time-code' || t.startsWith('cc-'));
      };
      addEventListener('focusin', (event) => {
        const el = event.target;
        const kind = kindOf(el);
        hint('focus');
        if (!kind) return;
        const r = el.getBoundingClientRect();
        post({ type: 'focus', kind, sensitive: sensitiveField(el), top,
               rect: [r.left, r.top, r.width, r.height] });
      }, true);
      addEventListener('focusout', () => hint('focus'), true);

      // Native popups: a select, a date or colour input, and the context menu never open
      // on the host. The viewer draws a picker and answers with a value.
      const pickerKinds = new Set(['date', 'time', 'datetime-local', 'month', 'week', 'color']);
      const pickerKind = (el) => {
        if (!el || !el.tagName) return null;
        if (el.tagName === 'SELECT') return 'select';
        if (el.tagName === 'INPUT' && pickerKinds.has((el.type || '').toLowerCase())) return el.type.toLowerCase();
        return null;
      };
      let nextPicker = 1;
      const pickers = new Map();
      const askPicker = (el, kind) => {
        let id = el.__townVaporViewPicker;
        if (!id) { id = nextPicker++; el.__townVaporViewPicker = id; pickers.set(id, el); }
        const options = kind === 'select' ? [...el.options].map((o) => ({ value: o.value, label: o.label })) : undefined;
        post({ type: 'picker', id, kind, value: el.value, options, top });
      };
      const stopPicker = (event) => {
        const el = event.target && event.target.closest ? event.target.closest('select, input') : null;
        const kind = pickerKind(el);
        if (!kind || el.disabled) return;
        event.preventDefault();
        event.stopImmediatePropagation();
        if (event.type === 'mousedown' || event.type === 'keydown') {
          try { el.focus({ preventScroll: true }); } catch (_) {}
          askPicker(el, kind);
        }
      };
      addEventListener('mousedown', stopPicker, true);
      addEventListener('click', stopPicker, true);
      addEventListener('keydown', (event) => {
        if ([' ', 'Enter', 'ArrowDown', 'ArrowUp'].includes(event.key)) stopPicker(event);
      }, true);
      addEventListener('contextmenu', (event) => {
        event.preventDefault();
        post({ type: 'contextmenu-suppressed', top });
      }, true);

      // Content a software snapshot may leave out, reported with its rectangle.
      const inView = (r) => r.width > 0 && r.height > 0 && r.bottom > 0 && r.right > 0 &&
        r.top < innerHeight && r.left < innerWidth;
      const report = () => {
        const items = [];
        const add = (kind, el) => {
          const r = el.getBoundingClientRect();
          if (inView(r)) items.push({ kind, rect: [r.left, r.top, r.width, r.height] });
        };
        // This world cannot tell a WebGL canvas from a 2D one without creating a context,
        // so every canvas is reported.
        document.querySelectorAll('canvas').forEach((el) => add('canvas', el));
        document.querySelectorAll('video').forEach((el) => add('video', el));
        document.querySelectorAll('iframe, frame').forEach((el) => {
          let crossOrigin = false;
          try { crossOrigin = !el.contentDocument; } catch (_) { crossOrigin = true; }
          if (crossOrigin) add('cross_origin_frame', el);
        });
        let sensitive = false;
        document.querySelectorAll('input, textarea').forEach((el) => { sensitive = sensitive || sensitiveField(el); });
        return { items, sensitive };
      };

      window.__townVaporView = {
        report,
        answerPicker(id, value) {
          const el = pickers.get(id);
          if (!el) return false;
          el.value = value;
          el.dispatchEvent(new Event('input', { bubbles: true }));
          el.dispatchEvent(new Event('change', { bubbles: true }));
          return true;
        },
      };
    })();
    """#

    /// Install the script and its message handler into a configuration.
    @MainActor
    public static func install(into configuration: WKWebViewConfiguration, handler: WKScriptMessageHandler) {
        let controller = configuration.userContentController
        controller.add(handler, contentWorld: world, name: handlerName)
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false, in: world))
    }
}
#endif
