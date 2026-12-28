// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

extension WebKitEngine {
    /// A single call in the snapshot's WebKit content world. All events are
    /// untrusted DOM events. Never redirect a sequence to a new hit or retry a click.
    static let pointerClickScript = #"""
    const fail = error => JSON.stringify({ok: false, error});
    const buttons = 'button,[role="button"],[role="tab"],[role="menuitem"]';
    const controlOf = el => el?.closest(buttons) ?? el?.closest('canvas,svg');
    const excluded = 'form,input,textarea,select,label,a[href],iframe,object,embed,[contenteditable],' +
                     '[inert],[hidden],:disabled,[disabled],[aria-disabled="true" i],[aria-hidden="true" i]';
    const resolve = () => {
      const matches = document.querySelectorAll('[data-vapor-ref="' + CSS.escape(ref) + '"]');
      const node = matches[0];
      return matches.length === 1 && globalThis.__vaporSnapshotRefs?.get(node) === ref ? node : null;
    };
    let control;
    if (ref) {
      control = resolve();
      if (!control) return fail('The snapshot target changed. Take another snapshot.');
      const rect = control.getBoundingClientRect();
      x = rect.left + rect.width / 2;
      y = rect.top + rect.height / 2;
    }
    if (!(x >= 0 && y >= 0 && x < innerWidth && y < innerHeight)) {
      return fail('The point is outside the viewport. Check the page before continuing.');
    }
    const hit = document.elementFromPoint(x, y);
    if (!ref) control = controlOf(hit);
    if (!control || controlOf(hit) !== control) {
      return fail('Choose an uncovered button, tab, menu item, or chart in this page.');
    }
    const bounds = control.getBoundingClientRect();
    const ready = () => {
      if ((ref && resolve() !== control) || document.elementFromPoint(x, y) !== hit ||
          controlOf(hit) !== control || hit.closest(excluded) || control.form) return false;
      for (let el = hit; el; el = el.parentElement) {
        const style = getComputedStyle(el);
        if (style.visibility !== 'visible' || style.opacity === '0') return false;
      }
      const rect = control.getBoundingClientRect();
      return rect.x === bounds.x && rect.y === bounds.y && rect.width === bounds.width && rect.height === bounds.height;
    };
    const sequence = ['pointerover','pointerenter','mouseover','mouseenter','pointermove','mousemove',
                      'pointerdown','mousedown','pointerup','mouseup','click'];
    // A release handler can click the control itself, even before the event bubbles.
    let requestedClick;
    let pageClicked = false;
    const observe = event => { if (event !== requestedClick) pageClicked = true; };
    window.addEventListener('click', observe, true);
    try {
      for (const type of sequence) {
        if (!ready()) return fail('The target changed or is unavailable. Check the page before continuing.');
        const enter = type.endsWith('enter');
        const init = {bubbles: !enter, cancelable: !enter, view: window, clientX: x, clientY: y,
                      buttons: type.endsWith('down') ? 1 : 0, detail: type === 'click' ? 1 : 0};
        const event = type.startsWith('pointer')
          ? new PointerEvent(type, {...init, pointerType: 'mouse', isPrimary: true})
          : new MouseEvent(type, init);
        // Enter events do not bubble. A child label can cover the center of a button.
        const recipient = enter ? control : hit;
        if (type === 'click') requestedClick = event;
        const accepted = recipient.dispatchEvent(event);
        // Let the handler's queued DOM updates run before checking the next hit.
        await Promise.resolve();
        if (pageClicked) return fail('The page sent a click. Its outcome is unknown. Check the page before continuing.');
        if (!accepted && type !== 'click') {
          return fail('The control stopped the pointer sequence. Check the page before continuing.');
        }
      }
    } finally {
      window.removeEventListener('click', observe, true);
    }
    return JSON.stringify({ok: true});
    """#
}
