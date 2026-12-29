// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

/* One module per process. The guest receives only its explicit JSON input.
 * Without arguments the worker answers one request and reports through its exit
 * status. With --batch it evaluates one module against a stream of inputs, each
 * in a fresh runtime under its own VM deadline and kernel timer. */
#include <quickjs.h>
#include <arpa/inet.h>
#include <errno.h>
#include <math.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/time.h>
#include <time.h>

#define SOURCE_LIMIT (64 * 1024)
#define INPUT_JSON_LIMIT (4 * 1024 * 1024)
#define JSON_LIMIT (256 * 1024)
#define VM_MILLIS 200
#define VM_MILLIS_LARGE 500

enum { OK, BAD_MODULE, MISSING_TRANSFORM, BAD_RESULT, LIMIT, BAD_INPUT };

/* The VM budget counts this process's own processor time. On a busy Mac a module can wait
 * for a processor longer than it runs, and that wait says nothing about the module. The
 * kernel timer below bounds the wall clock. */
static uint64_t cpu_millis(void) {
    struct timespec t;
    if (clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &t) != 0) return UINT64_MAX;
    return (uint64_t)t.tv_sec * 1000 + (uint64_t)t.tv_nsec / 1000000;
}

static int interrupt(JSContext *ctx, void *deadline) {
    (void)ctx;
    return cpu_millis() >= *(uint64_t *)deadline;
}

/* Avoid JSON.stringify's lossy conversions (undefined, accessors, NaN, holes,
 * toJSON). Capture intrinsics before guest code can modify the global objects.
 * This private serializer is retained in C and never passed to a module. */
static const char serializer[] =
    "'use strict'; (() => {"
    " const {stringify} = JSON, {ownKeys} = Reflect, {isArray} = Array;"
    " const {getPrototypeOf, getOwnPropertyDescriptor, prototype} = Object;"
    " const arrayProto = Array.prototype, {isFinite, isSafeInteger, isInteger} = Number;"
    " const {create} = Object, normalize = Function.call.bind(String.prototype.normalize);"
    " delete Math.random;"
    " return function encodeRoot(root) {"
    "  let count = 0, output = '';"
    "  function append(text) {"
    "   if (output.length + text.length > 262144) throw 0;"
    "   output += text;"
    "  }"
    "  function encode(value, depth) {"
    "   if (++count > 32768 || depth > 64) throw 0;"
    "   if (value === null || typeof value === 'boolean' || typeof value === 'string' || typeof value === 'number') {"
    "    if (typeof value === 'string' && value.length > 262144) throw 0;"
    "    if (typeof value === 'number' && (!isFinite(value) || (isInteger(value) && !isSafeInteger(value)))) throw 0;"
    "    append(stringify(value)); return;"
    "   }"
    "   if (typeof value !== 'object') throw 0;"
    "   const proto = getPrototypeOf(value), array = isArray(value);"
    "   if (array ? proto !== arrayProto : proto !== prototype && proto !== null) throw 0;"
    "   const keys = ownKeys(value);"
    "   if (keys.length > 32769 || (array && keys.length !== value.length + 1)) throw 0;"
    "   append(array ? '[' : '{');"
    "   const n = array ? value.length : keys.length, seen = array ? null : create(null);"
    "   for (let i = 0; i < n; ++i) {"
    "    const key = array ? i : keys[i];"
    "    if (!array && (typeof key !== 'string' || key.length > 262144)) throw 0;"
    "    if (!array) {const k = normalize(key); if (seen[k]) throw 0; seen[k] = true;}"
    "    const d = getOwnPropertyDescriptor(value, key);"
    "    if (!d || !d.enumerable || !getOwnPropertyDescriptor(d, 'value')) throw 0;"
    "    if (i) append(','); if (!array) {append(stringify(key)); append(':');}"
    "    encode(d.value, depth + 1);"
    "   }"
    "   append(array ? ']' : '}');"
    "  }"
    "  encode(root, 0); return output;"
    " };"
    "})()";

static int execute(JSContext *ctx, const char *source, size_t source_len,
                   const char *json, size_t json_len, uint64_t deadline, char **out, size_t *out_len) {
    int status = BAD_MODULE;
    JSValue encode = JS_UNDEFINED, input = JS_UNDEFINED, compiled = JS_UNDEFINED;
    JSValue evaluated = JS_UNDEFINED, ns = JS_UNDEFINED, fn = JS_UNDEFINED;
    JSValue result = JS_UNDEFINED, output = JS_UNDEFINED;

    /* Raw contexts omit date, performance, atomics, weak refs and host modules. */
    if (JS_AddIntrinsicBaseObjects(ctx) || JS_AddIntrinsicEval(ctx) || JS_AddIntrinsicJSON(ctx) ||
        JS_AddIntrinsicRegExp(ctx) || JS_AddIntrinsicMapSet(ctx) || JS_AddIntrinsicPromise(ctx)) goto done;
    encode = JS_Eval(ctx, serializer, sizeof(serializer) - 1, "serializer", JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(encode)) goto done;
    input = JS_ParseJSON(ctx, json, json_len, "input");
    if (JS_IsException(input)) { status = BAD_INPUT; goto done; }

    compiled = JS_Eval(ctx, source, source_len, "engram", JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
    if (JS_IsException(compiled)) goto done;
    JSModuleDef *module = JS_VALUE_GET_PTR(compiled);
    evaluated = JS_EvalFunction(ctx, compiled);  /* consumes compiled */
    compiled = JS_UNDEFINED;
    if (JS_IsException(evaluated) || JS_PromiseState(ctx, evaluated) != JS_PROMISE_FULFILLED) goto done;
    ns = JS_GetModuleNamespace(ctx, module);
    if (JS_IsException(ns)) goto done;
    fn = JS_GetPropertyStr(ctx, ns, "transform");
    if (!JS_IsFunction(ctx, fn)) { status = MISSING_TRANSFORM; goto done; }
    result = JS_Call(ctx, fn, JS_UNDEFINED, 1, &input);
    if (JS_IsException(result)) goto done;
    status = BAD_RESULT;
    output = JS_Call(ctx, encode, JS_UNDEFINED, 1, &result);
    if (JS_IsException(output)) goto done;
    size_t n = 0;
    const char *bytes = JS_ToCStringLen(ctx, &n, output);
    if (bytes) {
        if (n <= JSON_LIMIT && cpu_millis() < deadline && (*out = malloc(n ? n : 1))) {
            memcpy(*out, bytes, n);
            *out_len = n;
            status = OK;
        }
        JS_FreeCString(ctx, bytes);
    }
done:
    JS_FreeValue(ctx, output);
    JS_FreeValue(ctx, result);
    JS_FreeValue(ctx, fn);
    JS_FreeValue(ctx, ns);
    JS_FreeValue(ctx, evaluated);
    JS_FreeValue(ctx, compiled);
    JS_FreeValue(ctx, input);
    JS_FreeValue(ctx, encode);
    return cpu_millis() >= deadline ? LIMIT : status;
}

#define REQUEST_SECONDS 2
/* A batch worker waiting for its next input runs nothing guest-supplied. The host
 * closes its input to end it; this bound only reaps a worker whose host stopped. */
#define IDLE_SECONDS 60

static int arm_timer(time_t seconds) {
    struct itimerval timer = {.it_value = {.tv_sec = seconds}};
    return setitimer(ITIMER_REAL, &timer, NULL);
}

/* Evaluates one input in a fresh runtime. On OK, *out holds the encoded result. */
static int evaluate(const char *source, size_t source_len, const char *json, size_t json_len,
                    char **out, size_t *out_len) {
    JSRuntime *rt = JS_NewRuntime();
    if (!rt) return LIMIT;
    JS_SetMemoryLimit(rt, 32 * 1024 * 1024);
    JS_SetMaxStackSize(rt, 512 * 1024);
    JS_SetCanBlock(rt, false);
    uint64_t budget_ms = json_len > JSON_LIMIT ? VM_MILLIS_LARGE : VM_MILLIS;
    uint64_t deadline = cpu_millis() + budget_ms;
    JS_SetInterruptHandler(rt, interrupt, &deadline);
    JSContext *ctx = JS_NewContextRaw(rt);
    int status = ctx ? execute(ctx, source, source_len, json, json_len, deadline, out, out_len) : LIMIT;
    if (ctx) JS_FreeContext(ctx);
    JS_FreeRuntime(rt);
    if (status != OK) { free(*out); *out = NULL; *out_len = 0; }
    return status;
}

/* --batch reads [u32 module length][module] once, then frames of [u32 input length][input]
 * until EOF at a frame boundary. Each answer is [u8 status][u32 length][result], with an
 * empty result unless the status is OK. While it waits for a frame the worker runs only
 * the idle timer. Once a frame's length arrives, the kernel timer restarts with the
 * single-request bound, which covers reading that input, evaluating it and answering. */
static int batch(void) {
    uint32_t word;
    if (fread(&word, sizeof(word), 1, stdin) != 1) return BAD_INPUT;
    size_t source_len = ntohl(word);
    if (!source_len || source_len > SOURCE_LIMIT) return BAD_INPUT;
    char *source = calloc(1, source_len + 1);
    if (!source || fread(source, 1, source_len, stdin) != source_len) return BAD_INPUT;
    for (;;) {
        if (arm_timer(IDLE_SECONDS)) return LIMIT;
        size_t got = fread(&word, 1, sizeof(word), stdin);
        if (got == 0 && feof(stdin)) break;
        if (got != sizeof(word)) return BAD_INPUT;
        if (arm_timer(REQUEST_SECONDS)) return LIMIT;
        size_t json_len = ntohl(word);
        if (!json_len || json_len > INPUT_JSON_LIMIT) return BAD_INPUT;
        char *json = calloc(1, json_len + 1), *out = NULL;
        size_t out_len = 0;
        if (!json || fread(json, 1, json_len, stdin) != json_len) return BAD_INPUT;
        int status = evaluate(source, source_len, json, json_len, &out, &out_len);
        free(json);
        unsigned char code = (unsigned char)status;
        uint32_t length = htonl((uint32_t)out_len);
        int written = fwrite(&code, 1, 1, stdout) == 1 && fwrite(&length, sizeof(length), 1, stdout) == 1 &&
                      (!out_len || fwrite(out, 1, out_len, stdout) == out_len) && fflush(stdout) == 0;
        free(out);
        if (!written) return LIMIT;
    }
    free(source);
    return OK;
}

int main(int argc, char **argv) {
    /* Native built-ins and blocked stdin reads can outlast JS VM interrupts.
     * Arm the kernel wall timer up front so a disposable worker always terminates. */
    struct rlimit no_core = {0, 0};
    sigset_t alarms;
    sigemptyset(&alarms);
    sigaddset(&alarms, SIGALRM);
    if (setrlimit(RLIMIT_CORE, &no_core) || signal(SIGALRM, SIG_DFL) == SIG_ERR ||
        sigprocmask(SIG_UNBLOCK, &alarms, NULL) || arm_timer(REQUEST_SECONDS)) return LIMIT;
    if (argc == 2 && strcmp(argv[1], "--batch") == 0) return batch();
    if (argc != 1) return BAD_INPUT;

    uint32_t header[2];
    if (fread(header, sizeof(header), 1, stdin) != 1) return BAD_INPUT;
    size_t source_len = ntohl(header[0]), json_len = ntohl(header[1]);
    if (!source_len || source_len > SOURCE_LIMIT || !json_len || json_len > INPUT_JSON_LIMIT) return BAD_INPUT;
    char *source = calloc(1, source_len + 1), *json = calloc(1, json_len + 1), *out = NULL;
    size_t out_len = 0;
    if (!source || !json || fread(source, 1, source_len, stdin) != source_len ||
        fread(json, 1, json_len, stdin) != json_len || fgetc(stdin) != EOF) return BAD_INPUT;

    int status = evaluate(source, source_len, json, json_len, &out, &out_len);
    if (status == OK && fwrite(out, 1, out_len, stdout) != out_len) status = BAD_RESULT;
    free(out);
    free(source);
    free(json);
    return status;
}
