// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

/// Resolve, check, and act in a single WebKit call. A prior wait or preflight
/// cannot authorize a replacement control. The locator and input travel as
/// arguments, separate from the package's isolated-world predicate.
///
/// A scope selector may cross open shadow roots with `>>>`, as in
/// `rs-app >>> rs-room >>> rs-message-composer`. Each part before the last
/// must match a host with an open shadow root, and the whole selector must
/// still resolve to exactly one displayed scope. Unlike `wait_for` and
/// `click`, a checked lookup never falls back to a host's light DOM, and an
/// invalid selector finds no scope.
///
/// A `checked_click` with `value: "press"` sends pointer and mouse down and up
/// events before the click, for pages that act on the press.
public enum CheckedUIAction {
    public static func program(for step: CapabilityUIStep) throws -> String {
        guard step.kind == .checkedClick || step.kind == .checkedFill, let check = step.targetCheckJS else {
            throw SiteCapabilityProblem("A checked action requires a target check.")
        }
        return ShadowSelectorScript.splitTopLevel + #"""
        const filling = \#(step.kind == .checkedFill ? "true" : "false");
        const pressing = \#(step.kind == .checkedClick && step.value == "press" ? "true" : "false");
        const locator = JSON.parse(locatorJSON);
        const parentOf = el => el.parentElement || el.getRootNode().host;
        const displayed = el => {
          if (!el?.isConnected) return false;
          for (let node = el; node; node = parentOf(node)) {
            if (node.matches('[hidden], [inert], [aria-hidden="true"]')) return false;
            const style = getComputedStyle(node);
            if (style.display === 'none' || style.visibility !== 'visible' ||
                style.contentVisibility === 'hidden' || Number(style.opacity) === 0) return false;
          }
          return true;
        };
        const isActionVisible = el => displayed(el) && Array.from(el.getClientRects()).some(
          r => r.width > 0 && r.height > 0);
        const normalize = value => String(value).replace(/\r\n?/g, '\n');
        // innerText collapses spaces and inserts two newlines between paragraphs.
        // Count a lone break in an empty paragraph as its editor placeholder.
        const structuralText = (root, depth = 0) => {
          if (depth > 64) return null;
          let value = '', previousBlock = false, started = false;
          for (const node of root.childNodes) {
            const literal = node.nodeType === Node.TEXT_NODE;
            if (literal && node.data === '') continue;
            if (!literal && (node.nodeType !== Node.ELEMENT_NODE || !node.matches('p, div, br, span') ||
                node.shadowRoot || node.isContentEditable !== root.isContentEditable || !displayed(node))) return null;
            const block = !literal && node.matches('p, div');
            if (started && (block || previousBlock)) value += '\n';
            if (literal) {
              value += node.data;
            } else if (node.matches('br')) {
              if (root.childNodes.length !== 1 || !root.matches('p, div')) value += '\n';
            } else {
              const nested = structuralText(node, depth + 1);
              if (nested === null) return null;
              value += nested;
            }
            started = true;
            previousBlock = block;
          }
          return value;
        };
        const editorMatches = (el, text) => {
          if (!isActionVisible(el) || typeof text !== 'string') return false;
          if (el.matches('textarea, input[type="text"], input[type="url"]')) return !el.readOnly && el.value === normalize(text);
          if (!el.isContentEditable || el.shadowRoot) return false;
          if (text === '' && (el.querySelectorAll('br').length > 1 || el.querySelectorAll('p, div').length > 1)) return false;
          const value = structuralText(el);
          return value !== null && normalize(value) === normalize(text);
        };
        const nameOf = el => (el.getAttribute('aria-label') || el.innerText || el.value || '').trim().replace(/\s+/g, ' ');
        // Search each part inside the open shadow roots of the previous part's
        // matches. A closed or missing shadow root ends that path.
        const queryScopes = selector => {
          if (!selector.includes('>>>')) return Array.from(document.querySelectorAll(selector));
          const found = new Set();
          try {
            for (const branch of splitTopLevel(selector, ',')) {
              const parts = splitTopLevel(branch, '>>>');
              let roots = [document];
              parts.forEach((part, index) => {
                const matches = roots.flatMap(root => Array.from(root.querySelectorAll(part)));
                roots = index < parts.length - 1 ? matches.map(el => el.shadowRoot).filter(Boolean) : matches;
              });
              for (const el of roots) found.add(el);
            }
          } catch (_) {
            return [];
          }
          return Array.from(found);
        };
        const lookup = () => {
          if (location.origin !== expectedOrigin || !locator.scopeSelector) return null;
          const scopes = queryScopes(locator.scopeSelector).filter(displayed);
          if (scopes.length !== 1) return null;
          const scope = scopes[0];
          const controls = [];
          for (const root of [scope, scope.shadowRoot]) {
            if (!root) continue;
            for (const el of root.querySelectorAll(locator.cssSelector || 'button, [role], input[type=button], input[type=submit]')) {
              if (!isActionVisible(el)) continue;
              if (!locator.cssSelector) {
                const role = el.getAttribute('role') || (el.matches('button, input') ? 'button' : '');
                if (role !== locator.role || nameOf(el) !== locator.name) continue;
              }
              controls.push(el);
            }
          }
          const el = controls[0];
          if (controls.length !== 1 || el.matches(':disabled, [disabled], [aria-disabled="true"]')) return null;
          return el;
        };
        const allows = target => {
          \#(check)
        };
        const target = lookup();
        const ready = () => target && lookup() === target && (!filling || editorMatches(target, '')) &&
          allows(target) === true;
        if (!ready()) return false;
        target.scrollIntoView({block: 'nearest', inline: 'nearest'});
        if (!filling) {
          if (!ready()) return false;
          if (pressing) {
            // Some lists open an item on the press, not on the click. Send the
            // pointer and mouse sequence a person's click makes, at the center.
            const box = target.getBoundingClientRect();
            const at = {bubbles: true, cancelable: true, composed: true, view: window, button: 0,
              clientX: box.left + box.width / 2, clientY: box.top + box.height / 2};
            const pointer = {pointerId: 1, pointerType: 'mouse', isPrimary: true};
            target.dispatchEvent(new PointerEvent('pointerdown', {...at, ...pointer, buttons: 1}));
            target.dispatchEvent(new MouseEvent('mousedown', {...at, buttons: 1}));
            target.dispatchEvent(new PointerEvent('pointerup', {...at, ...pointer, buttons: 0}));
            target.dispatchEvent(new MouseEvent('mouseup', {...at, buttons: 0}));
          }
          target.click();
          return true;
        }
        target.focus({preventScroll: true});
        const focused = () => target.getRootNode().activeElement === target;
        if (!focused() || !ready()) return false;
        if (target.isContentEditable) {
          const selection = window.getSelection();
          if (selection?.rangeCount !== 1 || !selection.isCollapsed ||
              !target.contains(selection.anchorNode) || !target.contains(selection.focusNode)) return false;
          if (!document.execCommand('insertText', false, valueText)) return false;
          // Editors such as Lexical cancel beforeinput and commit their own
          // update in a later task or microtask. Give the editor a bounded
          // time to render the text before comparing it. A hidden tab can
          // delay the last timer past the deadline.
          const deadline = Date.now() + 1500;
          for (let turn = 0; !editorMatches(target, valueText) && Date.now() < deadline; turn += 1) {
            await new Promise(resolve => turn < 4 ? queueMicrotask(resolve) : setTimeout(resolve, 25));
            if (lookup() !== target) return false;
          }
        } else {
          target.value = valueText;
          target.dispatchEvent(new InputEvent('input', {bubbles: true, composed: true, inputType: 'insertText', data: valueText}));
          if (!editorMatches(target, valueText)) return false;
          target.dispatchEvent(new Event('change', {bubbles: true}));
        }
        return editorMatches(target, valueText) && lookup() === target;
        """#
    }
}
