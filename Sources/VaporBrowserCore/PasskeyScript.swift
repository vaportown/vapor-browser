// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

/// Name of the `WKScriptMessageHandlerWithReply` the passkey page script posts to.
public let passkeyMessageHandlerName = "vaporPasskey"

/// Page-world script, injected at document start in every frame, that makes Vapor Browser the
/// page's passkey provider: `navigator.credentials.create()` and `.get()` calls with a
/// `publicKey` member go to the native authenticator; every other credential type reaches
/// WebKit unchanged.
///
/// The script captures the built-ins it needs before any page script runs and defines its
/// methods non-writable and non-configurable. Tampering can only change what the page tells
/// itself: the native side takes the origin from WebKit's record of the calling frame and
/// builds `clientDataJSON` itself, so a page cannot claim another site's origin.
///
/// The script stays out of opaque-origin documents (`self.origin === 'null'`: sandboxed frames,
/// `data:` pages), which keep WebKit's own methods. `create()` needs transient user activation
/// (a click or key press within the last few seconds), as WebKit's own WebAuthn does on macOS.
/// In frames, capability checks and sign-in requests both require a grant from the main page.
///
/// Results are objects whose prototypes are the page's own `PublicKeyCredential` and
/// `AuthenticatorAttestationResponse` / `AuthenticatorAssertionResponse`, so `instanceof`
/// checks in libraries such as @simplewebauthn/browser pass. Own properties shadow the
/// prototypes' native getters, which would refuse an object WebKit did not create.
public let passkeyUserScriptJS = #"""
(() => {
  'use strict';
  const w = window;
  const handlers = w.webkit && w.webkit.messageHandlers;
  const handler = handlers && handlers.vaporPasskey;
  const CC = w.CredentialsContainer;
  // navigator.credentials exists only in secure contexts; WebAuthn needs one.
  if (!handler || typeof handler.postMessage !== 'function' || typeof CC !== 'function' || !w.navigator.credentials) return;
  // An opaque origin has no site to bind a passkey to; WebKit's own methods refuse it.
  if (w.origin === 'null') return;

  const O = Object;
  const defineProperty = O.defineProperty;
  const create = O.create;
  const setPrototypeOf = O.setPrototypeOf;
  const apply = Reflect.apply;
  const objectToString = O.prototype.toString;
  const postMessage = handler.postMessage;
  const PromiseC = w.Promise;
  const then = PromiseC.prototype.then;
  const DOMExceptionC = w.DOMException;
  const TypeErrorC = w.TypeError;
  const ArrayBufferC = w.ArrayBuffer;
  const Uint8ArrayC = w.Uint8Array;
  const isView = ArrayBufferC.isView;
  const sliceBuffer = ArrayBufferC.prototype.slice;
  const addEventListener = w.EventTarget.prototype.addEventListener;
  const removeEventListener = w.EventTarget.prototype.removeEventListener;
  const StringC = w.String;
  const NumberC = w.Number;
  const origCreate = CC.prototype.create;
  const origGet = CC.prototype.get;
  const post = (body) => apply(postMessage, handler, [body]);
  let inFrame = true;
  try { inFrame = w.top !== w.self; } catch (_) {}
  // Read through the captured getter, so a page cannot fake a click by redefining isActive.
  const activation = w.navigator.userActivation;
  const activationDescriptor = w.UserActivation && O.getOwnPropertyDescriptor(w.UserActivation.prototype, 'isActive');
  const isActiveGetter = activationDescriptor && activationDescriptor.get;
  const hasActivation = () => {
    try { return !!(activation && isActiveGetter && apply(isActiveGetter, activation, [])); } catch (_) { return false; }
  };

  const ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
  const LOOKUP = create(null);
  for (let i = 0; i < 64; i++) LOOKUP[ALPHABET[i]] = i;

  const viewOf = (value, name) => {
    if (value !== null && typeof value === 'object') {
      if (isView(value)) return new Uint8ArrayC(value.buffer, value.byteOffset, value.byteLength);
      if (apply(objectToString, value, []) === '[object ArrayBuffer]') return new Uint8ArrayC(value);
    }
    throw new TypeErrorC(name + ' must be an ArrayBuffer or ArrayBufferView.');
  };
  const encode = (value, name) => {
    const v = viewOf(value, name);
    let out = '';
    let i = 0;
    for (; i + 2 < v.length; i += 3) {
      const n = (v[i] << 16) | (v[i + 1] << 8) | v[i + 2];
      out += ALPHABET[(n >> 18) & 63] + ALPHABET[(n >> 12) & 63] + ALPHABET[(n >> 6) & 63] + ALPHABET[n & 63];
    }
    if (v.length - i === 1) {
      const n = v[i] << 16;
      out += ALPHABET[(n >> 18) & 63] + ALPHABET[(n >> 12) & 63];
    } else if (v.length - i === 2) {
      const n = (v[i] << 16) | (v[i + 1] << 8);
      out += ALPHABET[(n >> 18) & 63] + ALPHABET[(n >> 12) & 63] + ALPHABET[(n >> 6) & 63];
    }
    return out;
  };
  const decode = (text) => {
    const s = StringC(text);
    const buffer = new ArrayBufferC((s.length * 3) >> 2);
    const out = new Uint8ArrayC(buffer);
    let acc = 0, bits = 0, j = 0;
    for (let i = 0; i < s.length; i++) {
      const n = LOOKUP[s[i]];
      if (n === undefined) throw new TypeErrorC('Invalid base64url.');
      acc = ((acc << 6) | n) & 0xffffff;
      bits += 6;
      if (bits >= 8) { bits -= 8; out[j++] = (acc >> bits) & 255; }
    }
    return buffer;
  };
  const copyBuffer = (buffer) => apply(sliceBuffer, buffer, [0]);
  const strings = (list) => {
    if (list === undefined || list === null) return undefined;
    const out = [];
    for (let i = 0; i < list.length; i++) out[out.length] = StringC(list[i]);
    return out;
  };
  const required = (value, name) => {
    if (value === undefined || value === null) throw new TypeErrorC('Missing required member ' + name + '.');
    return value;
  };
  const descriptors = (list, name) => {
    if (list === undefined || list === null) return [];
    const out = [];
    for (let i = 0; i < list.length; i++) {
      const d = required(list[i], name + '[' + i + ']');
      const item = { type: StringC(required(d.type, 'type')), id: encode(required(d.id, 'id'), name + '[' + i + '].id') };
      const transports = strings(d.transports);
      if (transports) item.transports = transports;
      out[out.length] = item;
    }
    return out;
  };
  const optionalString = (value) => (value === undefined || value === null) ? undefined : StringC(value);
  const optionalNumber = (value) => (value === undefined || value === null) ? undefined : NumberC(value);
  const prune = (object) => {
    const out = {};
    const keys = O.keys(object);
    for (let i = 0; i < keys.length; i++) if (object[keys[i]] !== undefined) out[keys[i]] = object[keys[i]];
    return out;
  };

  const creationOptions = (pk) => {
    const rp = required(pk.rp, 'rp');
    const user = required(pk.user, 'user');
    const params = required(pk.pubKeyCredParams, 'pubKeyCredParams');
    const pubKeyCredParams = [];
    for (let i = 0; i < params.length; i++) {
      pubKeyCredParams[pubKeyCredParams.length] = { type: StringC(required(params[i].type, 'type')), alg: NumberC(required(params[i].alg, 'alg')) };
    }
    const selection = pk.authenticatorSelection;
    const extensions = pk.extensions;
    return prune({
      rp: prune({ id: optionalString(rp.id), name: StringC(required(rp.name, 'rp.name')) }),
      user: {
        id: encode(required(user.id, 'user.id'), 'user.id'),
        name: StringC(required(user.name, 'user.name')),
        displayName: StringC(user.displayName === undefined || user.displayName === null ? '' : user.displayName),
      },
      challenge: encode(required(pk.challenge, 'challenge'), 'challenge'),
      pubKeyCredParams,
      timeout: optionalNumber(pk.timeout),
      excludeCredentials: descriptors(pk.excludeCredentials, 'excludeCredentials'),
      authenticatorSelection: selection ? prune({
        authenticatorAttachment: optionalString(selection.authenticatorAttachment),
        residentKey: optionalString(selection.residentKey),
        requireResidentKey: selection.requireResidentKey === undefined ? undefined : !!selection.requireResidentKey,
        userVerification: optionalString(selection.userVerification),
      }) : undefined,
      attestation: optionalString(pk.attestation),
      credProps: !!(extensions && extensions.credProps),
    });
  };
  const requestOptions = (pk) => prune({
    challenge: encode(required(pk.challenge, 'challenge'), 'challenge'),
    timeout: optionalNumber(pk.timeout),
    rpId: optionalString(pk.rpId),
    allowCredentials: descriptors(pk.allowCredentials, 'allowCredentials'),
    userVerification: optionalString(pk.userVerification),
    hints: strings(pk.hints),
  });

  const fail = (name, message) => name === 'TypeError' ? new TypeErrorC(message) : new DOMExceptionC(message, name);
  const rejected = (error) => new PromiseC((resolve, reject) => reject(error));
  const resolved = (value) => new PromiseC((resolve) => resolve(value));
  const abortReason = (signal) => signal.reason !== undefined ? signal.reason : new DOMExceptionC('The operation was aborted.', 'AbortError');
  const own = (object, key, value, enumerable) => defineProperty(object, key, { value, enumerable: !!enumerable, writable: false, configurable: false });
  const prototypeOf = (C, fallback) => (typeof C === 'function' && C.prototype) ? C.prototype : fallback;

  // WebKit exposes these interfaces; define stand-ins only if a build does not.
  const ensureInterface = (name, base) => {
    if (typeof w[name] === 'function') return w[name];
    const C = function () { throw new TypeErrorC('Illegal constructor'); };
    defineProperty(C, 'name', { value: name });
    if (base) setPrototypeOf(C.prototype, base.prototype);
    defineProperty(w, name, { value: C, writable: true, configurable: true, enumerable: false });
    return C;
  };
  const CredentialC = typeof w.Credential === 'function' ? w.Credential : null;
  const PKC = ensureInterface('PublicKeyCredential', CredentialC);
  const ResponseC = ensureInterface('AuthenticatorResponse', null);
  const AttestationC = ensureInterface('AuthenticatorAttestationResponse', ResponseC);
  const AssertionC = ensureInterface('AuthenticatorAssertionResponse', ResponseC);

  const credential = (id, response, responseJSON, extensions, authenticatorAttachment) => {
    const rawId = decode(id);
    const cred = create(PKC.prototype);
    own(cred, 'id', id, true);
    own(cred, 'rawId', rawId, true);
    own(cred, 'type', 'public-key', true);
    own(cred, 'response', response, true);
    own(cred, 'authenticatorAttachment', authenticatorAttachment, true);
    own(cred, 'getClientExtensionResults', function getClientExtensionResults() { return extensions(); });
    own(cred, 'toJSON', function toJSON() {
      return { id, rawId: id, type: 'public-key', authenticatorAttachment, response: responseJSON(), clientExtensionResults: extensions() };
    });
    return cred;
  };
  const registration = (r) => {
    const transports = strings(r.transports) || [];
    const authenticatorData = decode(r.authenticatorData);
    const publicKey = decode(r.publicKey);
    const algorithm = NumberC(r.publicKeyAlgorithm);
    const response = create(prototypeOf(AttestationC, O.prototype));
    own(response, 'clientDataJSON', decode(r.clientDataJSON), true);
    own(response, 'attestationObject', decode(r.attestationObject), true);
    own(response, 'getTransports', function getTransports() { return strings(transports); });
    own(response, 'getAuthenticatorData', function getAuthenticatorData() { return copyBuffer(authenticatorData); });
    own(response, 'getPublicKey', function getPublicKey() { return copyBuffer(publicKey); });
    own(response, 'getPublicKeyAlgorithm', function getPublicKeyAlgorithm() { return algorithm; });
    const json = () => ({
      clientDataJSON: r.clientDataJSON, authenticatorData: r.authenticatorData, transports: strings(transports),
      publicKey: r.publicKey, publicKeyAlgorithm: algorithm, attestationObject: r.attestationObject,
    });
    own(response, 'toJSON', function toJSON() { return json(); });
    const credProps = !!r.credProps;
    return credential(StringC(r.id), response, json, () => credProps ? { credProps: { rk: true } } : {}, r.authenticatorAttachment || 'platform');
  };
  const assertion = (r) => {
    const response = create(prototypeOf(AssertionC, O.prototype));
    own(response, 'clientDataJSON', decode(r.clientDataJSON), true);
    own(response, 'authenticatorData', decode(r.authenticatorData), true);
    own(response, 'signature', decode(r.signature), true);
    own(response, 'userHandle', r.userHandle == null ? null : decode(r.userHandle), true);
    const json = () => ({
      clientDataJSON: r.clientDataJSON, authenticatorData: r.authenticatorData, signature: r.signature, userHandle: r.userHandle,
    });
    own(response, 'toJSON', function toJSON() { return json(); });
    return credential(StringC(r.id), response, json, () => ({}), r.authenticatorAttachment || 'platform');
  };

  const nonce = w.crypto.randomUUID();
  let counter = 0;
  const run = (op, publicKey, signal) => new PromiseC((resolve, reject) => {
    if (signal && signal.aborted) { reject(abortReason(signal)); return; }
    const id = nonce + '-' + (++counter);
    let settled = false;
    const onAbort = () => {
      if (settled) return;
      settled = true;
      try { post({ op: 'abort', id }); } catch (_) {}
      finish();
      reject(signal && signal.aborted ? abortReason(signal) : new DOMExceptionC('The operation was aborted.', 'AbortError'));
    };
    if (signal) apply(addEventListener, signal, ['abort', onAbort, { once: true }]);
    if (inFrame) apply(addEventListener, w, ['pagehide', onAbort, { once: true }]);
    const finish = () => {
      settled = true;
      if (inFrame) apply(removeEventListener, w, ['pagehide', onAbort]);
      if (signal) apply(removeEventListener, signal, ['abort', onAbort]);
    };
    let reply;
    try { reply = post({ op, id, publicKey }); } catch (_) {
      finish();
      reject(fail('NotAllowedError', 'Vapor Browser could not handle this passkey request.'));
      return;
    }
    apply(then, reply, [(answer) => {
      if (settled) return;
      finish();
      if (!answer || answer.ok !== true) {
        reject(fail(StringC((answer && answer.name) || 'NotAllowedError'), StringC((answer && answer.message) || 'The operation failed.')));
        return;
      }
      try { resolve(op === 'create' ? registration(answer.credential) : assertion(answer.credential)); }
      catch (_) { reject(fail('NotAllowedError', 'Vapor Browser returned an unreadable credential.')); }
    }, () => {
      if (settled) return;
      finish();
      reject(fail('NotAllowedError', 'The operation failed.'));
    }]);
  });

  const hasPublicKey = (options) => options !== null && typeof options === 'object' && options.publicKey !== undefined && options.publicKey !== null;
  const createCredential = function create(options) {
    if (!hasPublicKey(options)) return apply(origCreate, this, arguments);
    if (options.mediation === 'conditional') {
      return rejected(fail('NotAllowedError', 'Vapor Browser does not create passkeys without a request from the page.'));
    }
    let publicKey;
    try { publicKey = creationOptions(options.publicKey); } catch (error) { return rejected(error); }
    if (options.signal && options.signal.aborted) return rejected(abortReason(options.signal));
    if (!hasActivation()) {
      return rejected(fail('NotAllowedError', 'Saving a passkey needs a click or key press on the page first.'));
    }
    return run('create', publicKey, options.signal);
  };
  const getCredential = function get(options) {
    if (!hasPublicKey(options)) return apply(origGet, this, arguments);
    let publicKey;
    try { publicKey = requestOptions(options.publicKey); } catch (error) { return rejected(error); }
    // Every embedded assertion requires the person's approval. Silent requests cannot ask.
    if (inFrame && options.mediation === 'silent') {
      const signal = options.signal;
      return signal && signal.aborted ? rejected(abortReason(signal)) : resolved(null);
    }
    if (options.mediation === 'conditional') {
      // Vapor Browser reports no conditional mediation (no passkey autofill); a request that
      // asks for it anyway waits, as in a browser where the person never picks a passkey,
      // until the page aborts it.
      const signal = options.signal;
      return new PromiseC((resolve, reject) => {
        if (!signal) return;
        if (signal.aborted) { reject(abortReason(signal)); return; }
        apply(addEventListener, signal, ['abort', () => reject(abortReason(signal)), { once: true }]);
      });
    }
    return run('get', publicKey, options.signal);
  };
  const lock = (object, key, value) => {
    try { defineProperty(object, key, { value, writable: false, configurable: false, enumerable: true }); } catch (_) {}
  };
  // A permission belongs to this document. Ask the bridge on every probe.
  const frameProbe = () => post({ op: 'frame-probe', id: 'frame-probe' });
  let isHttps = false;
  try { isHttps = w.location && w.location.protocol === 'https:'; } catch (_) {}
  lock(CC.prototype, 'create', createCredential);
  lock(CC.prototype, 'get', getCredential);
  lock(PKC, 'isUserVerifyingPlatformAuthenticatorAvailable', function isUserVerifyingPlatformAuthenticatorAvailable() {
    if (!inFrame) return resolved(true);
    return apply(then, frameProbe(), [(answer) => answer?.platform === true, () => false]);
  });
  lock(PKC, 'isConditionalMediationAvailable', function isConditionalMediationAvailable() { return resolved(false); });
  lock(PKC, 'getClientCapabilities', function getClientCapabilities() {
    const capabilities = (hybridTransport, platform = !inFrame) => ({
      conditionalCreate: false, conditionalGet: false, hybridTransport,
      passkeyPlatformAuthenticator: platform, userVerifyingPlatformAuthenticator: platform,
      relatedOrigins: !inFrame && isHttps, signalAllAcceptedCredentials: false, signalCurrentUserDetails: false,
      signalUnknownCredential: false, 'extension:credProps': true,
    });
    if (inFrame) {
      return apply(then, frameProbe(), [
        (answer) => capabilities(answer?.available === true, answer?.platform === true),
        () => capabilities(false),
      ]);
    }
    return apply(then, post({ op: 'hybrid-capability', id: 'hybrid-capability' }), [
      (answer) => capabilities(!!(answer && answer.available === true)),
      () => capabilities(false),
    ]);
  });
})();
"""#
