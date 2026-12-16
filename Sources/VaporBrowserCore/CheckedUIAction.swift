// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

/// Resolve, check, and act in a single WebKit call. A prior wait or preflight
/// cannot authorize a replacement control. The locator and input travel as
/// arguments, separate from the package's isolated-world predicate.
public enum CheckedUIAction {
    public static func program(for step: CapabilityUIStep) throws -> String {
        guard step.kind == .checkedClick || step.kind == .checkedFill, let check = step.targetCheckJS else {
            throw SiteCapabilityProblem("A checked action requires a target check.")
        }
        return #"""
        const filling = \#(step.kind == .checkedFill ? "true" : "false");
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
        const editorMatches = (el, text) => {
          if (!isActionVisible(el) || typeof text !== 'string') return false;
          if (el.matches('textarea, input[type="text"]')) return !el.readOnly && el.value === normalize(text);
          if (!el.isContentEditable) return false;
          // A textless image or a hidden restoration is also a draft. Empty
          // editors may have a placeholder paragraph with a trailing break.
          for (const child of el.querySelectorAll('*')) {
            if (!child.matches('p, div, br, span') || !child.isContentEditable || !displayed(child)) return false;
          }
          if (text === '') return el.textContent === '' && el.querySelectorAll('br').length <= 1 &&
            el.querySelectorAll('p, div').length <= 1;
          return normalize(el.innerText) === normalize(text) &&
            el.textContent.replace(/[\r\n]/g, '') === text.replace(/[\r\n]/g, '');
        };
        const nameOf = el => (el.getAttribute('aria-label') || el.innerText || el.value || '').trim().replace(/\s+/g, ' ');
        const lookup = () => {
          if (location.origin !== expectedOrigin || !locator.scopeSelector) return null;
          const scopes = Array.from(document.querySelectorAll(locator.scopeSelector)).filter(displayed);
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
          target.click();
          return true;
        }
        target.focus({preventScroll: true});
        const focused = () => target.getRootNode().activeElement === target;
        if (!focused() || !ready()) return false;
        if (target.isContentEditable) {
          const selection = window.getSelection();
          if (!selection || !selection.isCollapsed || !target.contains(selection.anchorNode)) return false;
          if (!document.execCommand('insertText', false, valueText)) return false;
        } else {
          target.value = valueText;
          target.dispatchEvent(new InputEvent('input', {bubbles: true, composed: true, inputType: 'insertText', data: valueText}));
          if (!editorMatches(target, valueText)) return false;
          target.dispatchEvent(new Event('change', {bubbles: true}));
        }
        return editorMatches(target, valueText);
        """#
    }
}
