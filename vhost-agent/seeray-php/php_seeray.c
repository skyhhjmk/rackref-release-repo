#ifdef HAVE_CONFIG_H
# include "config.h"
#endif

#include "php.h"
#include "ext/standard/info.h"
#include "Zend/zend_observer.h"
#include "main/SAPI.h"
#include "seeray_control.h"
#include <errno.h>
#include <arpa/inet.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/random.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

static seeray_mapping control_mapping = { .fd = -1, .control = NULL, .size = 0 };
static char *control_name = NULL;
static char *agent_socket = NULL;
static char *service_name = NULL;
static const seeray_rule *request_rule = NULL;
static uint64_t request_start;
static uint8_t request_trace_id[16];
static uint8_t request_span_id[8];

typedef struct { zend_execute_data *frame; uint64_t start; int event; } call_frame;
static call_frame call_stack[4096];
static uint32_t call_depth;
static uint64_t function_calls;
static uint64_t function_time;

static uint64_t monotonic_nanos(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
    return (uint64_t)ts.tv_sec * 1000000000u + (uint64_t)ts.tv_nsec;
}

static int exact_path_match(const char *rule_path, const char *request_uri) {
    if (!rule_path || !request_uri) return 0;
    size_t length = strcspn(request_uri, "?");
    return strlen(rule_path) == length && memcmp(rule_path, request_uri, length) == 0;
}

static zend_string *server_string(HashTable *server, const char *key, size_t length) {
    zval *value = zend_hash_str_find(server, key, length);
    return value && Z_TYPE_P(value) == IS_STRING ? Z_STR_P(value) : NULL;
}

#include "src/profile.h"

static void call_begin(zend_execute_data *execute_data) {
    if (!request_rule && !profile) return;
    if (call_depth == sizeof(call_stack) / sizeof(call_stack[0])) {
        if (profile) profile->truncated = 1;
        return;
    }
    if (profile) {
        if (profile->count == PROFILE_CALLS) { profile->truncated = 1; return; }
        int symbol = intern_symbol(execute_data->func, execute_data);
        if (symbol < 0) return;
        int index = profile->count++;
        profile->events[index] = (profile_event){
            .parent = call_depth ? call_stack[call_depth-1].event : -1,
            .symbol = symbol, .start = monotonic_nanos() - profile->start, .cpu = thread_nanos()
        };
        call_stack[call_depth++] = (call_frame){ execute_data, 0, index };
        return;
    }
    call_stack[call_depth++] = (call_frame){ execute_data, monotonic_nanos(), 0 };
}

static void call_end(zend_execute_data *execute_data, zval *return_value) {
    (void)return_value;
    if ((!request_rule && !profile) || call_depth == 0) return;
    uint32_t index = call_depth;
    while (index > 0 && call_stack[index - 1].frame != execute_data) index--;
    if (index == 0) return;
    if (profile) {
        profile_event *e = &profile->events[call_stack[index - 1].event];
        e->duration = monotonic_nanos() - profile->start - e->start;
        e->cpu = thread_nanos() - e->cpu;
        call_depth = index - 1;
        return;
    }
    uint64_t elapsed = monotonic_nanos() - call_stack[index - 1].start;
    call_depth = index - 1;
    function_calls++;
    function_time += elapsed;
}

#if PHP_VERSION_ID < 80200
/* PHP 8.1 only invokes fcall observers for user code. Preserve other hooks. */
static void (*previous_internal)(zend_execute_data *, zval *);
static void profile_internal(zend_execute_data *frame, zval *result) {
    call_begin(frame);
    (previous_internal ? previous_internal : execute_internal)(frame, result);
    call_end(frame, result);
}
#endif

static zend_observer_fcall_handlers observe_call(zend_execute_data *execute_data) {
    (void)execute_data;
    return (zend_observer_fcall_handlers){ call_begin, call_end };
}

typedef struct { unsigned char data[512]; size_t length; } proto_buffer;

static int put_bytes(proto_buffer *buffer, const void *data, size_t length) {
    if (length > sizeof(buffer->data) - buffer->length) return -1;
    memcpy(buffer->data + buffer->length, data, length);
    buffer->length += length;
    return 0;
}

static int put_varint(proto_buffer *buffer, uint64_t value) {
    unsigned char encoded[10]; size_t length = 0;
    do { encoded[length] = (unsigned char)(value & 0x7f); value >>= 7; if (value) encoded[length] |= 0x80; length++; } while (value);
    return put_bytes(buffer, encoded, length);
}

static int put_field_varint(proto_buffer *buffer, uint32_t field, uint64_t value) {
    return put_varint(buffer, (uint64_t)field << 3) || put_varint(buffer, value) ? -1 : 0;
}

static int put_field_bytes(proto_buffer *buffer, uint32_t field, const void *data, size_t length) {
    return put_varint(buffer, ((uint64_t)field << 3) | 2) || put_varint(buffer, length) || put_bytes(buffer, data, length) ? -1 : 0;
}

static int put_int_attribute(proto_buffer *span, uint32_t key_index, uint64_t value) {
    proto_buffer attribute = {0};
    uint64_t zigzag = (value << 1) ^ (uint64_t)-(int64_t)(value >> 63);
    if (put_field_varint(&attribute, 1, key_index) || put_field_varint(&attribute, 3, zigzag)) return -1;
    return put_field_bytes(span, 9, attribute.data, attribute.length);
}

static void send_request_batch(void) {
    if (!request_rule || !agent_socket || !agent_socket[0]) return;
    proto_buffer span = {0}, batch = {0};
    uint64_t duration = monotonic_nanos() - request_start;
    if (put_field_bytes(&span, 1, request_trace_id, sizeof(request_trace_id)) ||
        put_field_bytes(&span, 2, request_span_id, sizeof(request_span_id)) ||
        put_field_varint(&span, 4, (uint64_t)time(NULL) * 1000000000u) ||
        put_field_varint(&span, 5, duration) || put_field_varint(&span, 6, 0) ||
        put_int_attribute(&span, 1, function_calls) || put_int_attribute(&span, 2, function_time) ||
        put_field_varint(&batch, 1, 1) ||
        put_field_bytes(&batch, 2, service_name ? service_name : "php", strlen(service_name ? service_name : "php")) ||
        put_field_bytes(&batch, 3, "php", 3) ||
        put_field_bytes(&batch, 4, "http.request", 12) ||
        put_field_bytes(&batch, 4, "php.function.calls", 18) ||
        put_field_bytes(&batch, 4, "php.function.time_ns", 20) ||
        put_field_bytes(&batch, 5, span.data, span.length) ||
        put_field_bytes(&batch, 6, request_rule->id, strnlen(request_rule->id, sizeof(request_rule->id)))) return;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return;
    struct sockaddr_un address = { .sun_family = AF_UNIX };
    if (strlen(agent_socket) >= sizeof(address.sun_path)) { close(fd); return; }
    strcpy(address.sun_path, agent_socket);
    if (connect(fd, (struct sockaddr *)&address, sizeof(address)) == 0) {
        uint32_t length = htonl((uint32_t)batch.length);
        const unsigned char *parts[] = { (const unsigned char *)&length, batch.data };
        size_t sizes[] = { sizeof(length), batch.length };
        for (size_t part = 0; part < 2; ++part) {
            size_t sent = 0;
            while (sent < sizes[part]) {
                ssize_t count = write(fd, parts[part] + sent, sizes[part] - sent);
                if (count <= 0) break;
                sent += (size_t)count;
            }
            if (sent != sizes[part]) break;
        }
    }
    close(fd);
}

PHP_INI_BEGIN()
    PHP_INI_ENTRY("seeray.profile_socket", "", PHP_INI_SYSTEM, NULL)
    PHP_INI_ENTRY("seeray.shm_name", "/seeray_default", PHP_INI_SYSTEM, NULL)
    PHP_INI_ENTRY("seeray.agent_socket", "/run/seeray/agent.sock", PHP_INI_SYSTEM, NULL)
    PHP_INI_ENTRY("seeray.service_name", "php", PHP_INI_SYSTEM, NULL)
PHP_INI_END()

PHP_MINIT_FUNCTION(seeray) {
    REGISTER_INI_ENTRIES();
    profile_socket = INI_STR("seeray.profile_socket");
    control_name = INI_STR("seeray.shm_name");
    agent_socket = INI_STR("seeray.agent_socket");
    service_name = INI_STR("seeray.service_name");
    zend_observer_fcall_register(observe_call);
#if PHP_VERSION_ID < 80200
    if (profile_socket && *profile_socket) {
        previous_internal = zend_execute_internal;
        zend_execute_internal = profile_internal;
    }
#endif
    if ((!profile_socket || !*profile_socket) && control_name && seeray_open_readonly(control_name, &control_mapping) < 0) {
        control_mapping.fd = -1;
        control_mapping.control = NULL;
    }
    return SUCCESS;
}

PHP_MSHUTDOWN_FUNCTION(seeray) {
#if PHP_VERSION_ID < 80200
    if (zend_execute_internal == profile_internal) zend_execute_internal = previous_internal;
#endif
    seeray_close(&control_mapping);
    UNREGISTER_INI_ENTRIES();
    return SUCCESS;
}

PHP_RINIT_FUNCTION(seeray) {
#if defined(ZTS) && defined(COMPILE_DL_SEERAY)
    ZEND_TSRMLS_CACHE_UPDATE();
#endif
    request_rule = NULL;
    call_depth = 0; function_calls = 0; function_time = 0;
    profile_close();
    int detailed = profile_socket && *profile_socket;
    seeray_rule_slot rules;
    if (detailed) {
        if (access(profile_socket, F_OK) != 0) return SUCCESS;
    } else {
        if (!control_mapping.control) return SUCCESS;
        if (atomic_load_explicit(&control_mapping.control->active_task_count, memory_order_relaxed) == 0 ||
            seeray_snapshot(control_mapping.control, &rules) < 0) return SUCCESS;
    }
    zend_is_auto_global_str(ZEND_STRL("_SERVER"));
    zval *server = zend_hash_str_find(&EG(symbol_table), ZEND_STRL("_SERVER"));
    if (!server || Z_TYPE_P(server) != IS_ARRAY) return SUCCESS;
    zend_string *host = server_string(Z_ARRVAL_P(server), ZEND_STRL("HTTP_HOST"));
    if (!host) return SUCCESS;
    /* LSAPI can expose the rewritten script name in SG(request_info).request_uri. */
    zend_string *original_uri = server_string(Z_ARRVAL_P(server), ZEND_STRL("REQUEST_URI"));
    const char *uri = original_uri && ZSTR_LEN(original_uri)
        ? ZSTR_VAL(original_uri) : SG(request_info).request_uri;
    if (detailed) {
        profile_open(host, uri);
        return SUCCESS;
    }
    for (uint32_t i = 0; i < rules.count; ++i) {
        if (ZSTR_LEN(host) == strlen(rules.rules[i].host) &&
            memcmp(rules.rules[i].host, ZSTR_VAL(host), ZSTR_LEN(host)) == 0 &&
            exact_path_match(rules.rules[i].path, uri)) {
            static seeray_rule matched_rule;
            matched_rule = rules.rules[i];
            request_rule = &matched_rule;
            break;
        }
    }
    if (!request_rule) return SUCCESS;
    request_start = monotonic_nanos();
    if (getrandom(request_trace_id, sizeof(request_trace_id), 0) < 0 || getrandom(request_span_id, sizeof(request_span_id), 0) < 0) {
        memset(request_trace_id, 0, sizeof(request_trace_id)); memset(request_span_id, 0, sizeof(request_span_id));
    }
    return SUCCESS;
}

PHP_RSHUTDOWN_FUNCTION(seeray) {
    if (profile) {
        profile_send();
        profile_close();
    } else send_request_batch();
    request_rule = NULL;
    return SUCCESS;
}

PHP_MINFO_FUNCTION(seeray) {
    php_info_print_table_start();
    php_info_print_table_row(2, "seeray support", "enabled (profile v1)");
    php_info_print_table_row(2, "shared memory", control_mapping.control ? "mapped read-only" : "unavailable");
    php_info_print_table_end();
    DISPLAY_INI_ENTRIES();
}

zend_module_entry seeray_module_entry = {
    STANDARD_MODULE_HEADER,
    "seeray",
    NULL,
    PHP_MINIT(seeray),
    PHP_MSHUTDOWN(seeray),
    PHP_RINIT(seeray),
    PHP_RSHUTDOWN(seeray),
    PHP_MINFO(seeray),
    "0.2.0",
    STANDARD_MODULE_PROPERTIES
};

#ifdef COMPILE_DL_SEERAY
# ifdef ZTS
ZEND_TSRMLS_CACHE_DEFINE()
# endif
ZEND_GET_MODULE(seeray)
#endif
