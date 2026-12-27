/* Optional, tenant-local detailed capture for non-threaded PHP workers.
 * The accepting socket owns the rule and the entire lifetime of one sample.
 * Never copy arguments, request headers, query strings or result values. */
#include "ext/json/php_json.h"
#include <sys/time.h>

#define PROFILE_CALLS 24000
#define PROFILE_SYMBOLS 6000
#define PROFILE_BYTES (3 * 1024 * 1024)
typedef struct {
    char name[192], location[192], operation[24];
} profile_symbol;
typedef struct {
    int parent, symbol;
    uint64_t start, duration, cpu;
} profile_event;
typedef struct {
    int fd, count, symbols, truncated;
    uint64_t start, cpu;
    time_t timestamp;
    profile_event events[PROFILE_CALLS];
    profile_symbol names[PROFILE_SYMBOLS];
    int slots[16384];
} profile_data;

static profile_data *profile;
static char *profile_socket;

static uint64_t thread_nanos(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts) != 0) return 0;
    return (uint64_t)ts.tv_sec * 1000000000u + ts.tv_nsec;
}

static void profile_close(void) {
    if (profile) {
        close(profile->fd);
        free(profile);
        profile = NULL;
    }
}

/* Agent sends host + LF + original request URI, then shuts down its write half.
 * A missing, slow or stale receiver must not block serving a page. */
static void profile_open(zend_string *host, const char *uri) {
    struct sockaddr_un addr = { .sun_family = AF_UNIX };
    if (!uri || strlen(profile_socket) >= sizeof(addr.sun_path)) return;
    strcpy(addr.sun_path, profile_socket);
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (fd < 0) return;
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0 ||
        fcntl(fd, F_SETFL, 0) < 0) goto skip;
    struct timeval timeout = { .tv_usec = 10000 };
    if (setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout)) ||
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout))) goto skip;
    char rule[4096];
    ssize_t len = recv(fd, rule, sizeof(rule), MSG_WAITALL);
    size_t h = ZSTR_LEN(host);
    if (len <= 0 || len == sizeof(rule) || (size_t)len != h + 1 + strlen(uri) ||
        rule[h] != '\n' || strncasecmp(rule, ZSTR_VAL(host), h) ||
        memcmp(rule + h + 1, uri, strlen(uri))) goto skip;

    profile = calloc(1, sizeof(*profile));
    if (!profile) goto skip;
    profile->fd = fd;
    profile->start = monotonic_nanos();
    profile->cpu = thread_nanos();
    profile->timestamp = time(NULL);
    return;
skip:
    close(fd);
}

static const char *operation(zend_execute_data *frame, const char *name) {
    if (!frame || !ZEND_CALL_NUM_ARGS(frame)) return "";
    unsigned arg = 1;
    if (!strcmp(name, "mysqli_query") || !strcmp(name, "mysqli_prepare") ||
        !strcmp(name, "mysqli_real_query") || !strcmp(name, "mysqli_multi_query")) arg = 2;
    else if (!strcmp(name, "pg_query") || !strcmp(name, "pg_query_params"))
        arg = Z_TYPE_P(ZEND_CALL_ARG(frame, 1)) == IS_STRING ? 1 : 2;
    else if (strcmp(name, "PDO::query") && strcmp(name, "PDO::prepare") &&
             strcmp(name, "PDO::exec") && strcmp(name, "mysqli::query") &&
             strcmp(name, "mysqli::prepare") && strcmp(name, "mysqli::real_query") &&
             strcmp(name, "SQLite3::query") && strcmp(name, "SQLite3::exec") &&
             strcmp(name, "SQLite3::prepare")) {
        if (!strcmp(name, "file_get_contents") || !strcmp(name, "fopen") ||
            !strcmp(name, "readfile") || !strcmp(name, "file")) {
            zval *path = ZEND_CALL_ARG(frame, 1);
            if (Z_TYPE_P(path) == IS_STRING && (!strncasecmp(Z_STRVAL_P(path), "https://", 8) ||
                !strncasecmp(Z_STRVAL_P(path), "http://", 7))) return "HTTP";
        }
        return "";
    }
    if (ZEND_CALL_NUM_ARGS(frame) < arg) return "";
    zval *sql = ZEND_CALL_ARG(frame, arg);
    if (Z_TYPE_P(sql) != IS_STRING) return "";
    const char *s = Z_STRVAL_P(sql);
    s += strspn(s, " \n\t\r");
    static const char *verbs[] = {"SELECT","INSERT","UPDATE","DELETE","REPLACE","CREATE",
        "ALTER","DROP","SHOW","SET","BEGIN","COMMIT","ROLLBACK","WITH","EXPLAIN","CALL"};
    for (size_t i = 0; i < sizeof(verbs)/sizeof(*verbs); i++) {
        size_t n = strlen(verbs[i]);
        if (!strncasecmp(s, verbs[i], n) && strchr(" \t\r\n(", s[n])) return verbs[i];
    }
    return "SQL";
}

static int intern_symbol(const zend_function *fn, zend_execute_data *frame) {
    profile_symbol key = {0};
    const char *scope = fn->common.scope ? ZSTR_VAL(fn->common.scope->name) : "";
    const char *name = fn->common.function_name ? ZSTR_VAL(fn->common.function_name) : "{main}";
    int size = snprintf(key.name, sizeof(key.name), "%s%s%s", scope, *scope ? "::" : "", name);
    if (size >= (int)sizeof(key.name)) profile->truncated = 1;
    const zend_function *source = fn;
    unsigned line = 0;
    if (fn->type == ZEND_INTERNAL_FUNCTION && frame) {
        strcpy(key.operation, operation(frame, key.name));
        zend_execute_data *caller = frame->prev_execute_data;
        source = caller ? caller->func : NULL;
        if (source && source->type == ZEND_USER_FUNCTION && caller->opline) line = caller->opline->lineno;
    }
    if (source && source->type == ZEND_USER_FUNCTION && source->op_array.filename) {
        const char *path = ZSTR_VAL(source->op_array.filename);
        const char *web = strstr(path, "/web/");
        if (web) path = web + 5;
        if (!line) line = source->op_array.line_start;
        snprintf(key.location, sizeof(key.location), "%.175s:%u", path, line);
    }
    uint32_t hash = 0;
    const char *parts[] = {key.name, key.location, key.operation};
    for (int i = 0; i < 3; i++)
        for (const char *p = parts[i]; *p; p++) hash = hash * 33u + (unsigned char)*p;
    for (unsigned slot = hash % 16384; ; slot = (slot + 1) % 16384) {
        int index = profile->slots[slot] - 1;
        if (index < 0) {
            if (profile->symbols == PROFILE_SYMBOLS) { profile->truncated = 1; return -1; }
            index = profile->symbols++;
            profile->names[index] = key;
            profile->slots[slot] = index + 1;
            return index;
        }
        if (!memcmp(&profile->names[index], &key, sizeof(key))) return index;
    }
}

static void inventory(HashTable *table) {
    zend_function *fn;
    ZEND_HASH_FOREACH_PTR(table, fn) {
        if (fn->type == ZEND_USER_FUNCTION && fn->common.function_name &&
            !(fn->common.fn_flags & (ZEND_ACC_ABSTRACT | ZEND_ACC_CLOSURE))) {
            if (intern_symbol(fn, NULL) < 0) break;
        }
    } ZEND_HASH_FOREACH_END();
}

static void profile_send(void) {
    uint64_t duration = monotonic_nanos() - profile->start;
    uint64_t cpu = thread_nanos() - profile->cpu;
    size_t peak = zend_memory_peak_usage(0);
    inventory(EG(function_table));
    zend_class_entry *ce;
    ZEND_HASH_FOREACH_PTR(EG(class_table), ce) {
        if (ce->type == ZEND_USER_CLASS && (ce->ce_flags & ZEND_ACC_LINKED) &&
            !(ce->ce_flags & (ZEND_ACC_INTERFACE | ZEND_ACC_TRAIT))) inventory(&ce->function_table);
    } ZEND_HASH_FOREACH_END();

    char *buf = malloc(PROFILE_BYTES);
    if (!buf) return;
    size_t used = 0;
#define APPEND(...) do { \
    int n = snprintf(buf + used, PROFILE_BYTES - used, __VA_ARGS__); \
    if (n < 0 || (size_t)n >= PROFILE_BYTES - used) goto done; \
    used += n; \
} while (0)
    APPEND("{\"at\":%ld,\"status\":%d,\"duration\":%" PRIu64 ",\"cpu\":%" PRIu64
           ",\"peak\":%zu,\"symbols\":[", (long)profile->timestamp, SG(sapi_headers).http_response_code,
           duration, cpu, peak);
    for (int i = 0; i < profile->symbols; i++) {
        profile_symbol *s = &profile->names[i];
        const char *parts[] = {s->name, s->location, s->operation};
        APPEND("%s[", i ? "," : "");
        for (int j = 0; j < 3; j++) {
            zend_string *v = php_json_encode_string(parts[j], strlen(parts[j]),
                PHP_JSON_INVALID_UTF8_SUBSTITUTE | PHP_JSON_UNESCAPED_UNICODE | PHP_JSON_UNESCAPED_SLASHES);
            if (!v) goto done;
            if (used + ZSTR_LEN(v) + 2 >= PROFILE_BYTES) { zend_string_release(v); goto done; }
            if (j) buf[used++] = ',';
            memcpy(buf + used, ZSTR_VAL(v), ZSTR_LEN(v));
            used += ZSTR_LEN(v);
            zend_string_release(v);
        }
        APPEND("]");
    }
    APPEND("],\"events\":[");
    for (int i = 0; i < profile->count; i++) {
        profile_event *e = &profile->events[i];
        if (!e->duration) { e->duration = duration - e->start; e->cpu = 0; profile->truncated = 1; }
        if (used + 256 >= PROFILE_BYTES) { profile->truncated = 1; break; }
        APPEND("%s[%d,%d,%" PRIu64 ",%" PRIu64 ",%" PRIu64 "]",
               i ? "," : "", e->parent, e->symbol, e->start, e->duration, e->cpu);
    }
    APPEND("],\"truncated\":%s}", profile->truncated ? "true" : "false");
#undef APPEND
    uint32_t size = htonl(used);
    if (send(profile->fd, &size, sizeof(size), MSG_NOSIGNAL) != sizeof(size)) goto done;
    for (size_t pos = 0; pos < used;) {
        ssize_t sent = send(profile->fd, buf + pos, used - pos, MSG_NOSIGNAL);
        if (sent <= 0) break;
        pos += sent;
    }
done:
    free(buf);
}
