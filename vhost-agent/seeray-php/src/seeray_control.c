#define _POSIX_C_SOURCE 200809L
#include "seeray_control.h"

#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

int seeray_name_valid(const char *name) {
    if (!name || name[0] != '/' || name[1] == '\0') return 0;
    for (const char *p = name + 1; *p; ++p) {
        if (*p == '/') return 0;
    }
    return 1;
}

static int map_fd(int fd, int readonly, seeray_mapping *mapping) {
    int prot = PROT_READ | (readonly ? 0 : PROT_WRITE);
    void *ptr = mmap(NULL, sizeof(seeray_control), prot, MAP_SHARED, fd, 0);
    if (ptr == MAP_FAILED) return -1;
    mapping->fd = fd;
    mapping->control = (seeray_control *)ptr;
    mapping->size = sizeof(seeray_control);
    return 0;
}

static int atomics_are_lock_free(seeray_control *control) {
    return atomic_is_lock_free(&control->current_idx) &&
           atomic_is_lock_free(&control->active_task_count) &&
           atomic_is_lock_free(&control->slots[0].sequence) &&
           atomic_is_lock_free(&control->slots[0].bytes[0]);
}

int seeray_open_readonly(const char *name, seeray_mapping *mapping) {
    if (!seeray_name_valid(name) || !mapping) { errno = EINVAL; return -1; }
    int fd = shm_open(name, O_RDONLY, 0);
    if (fd < 0) return -1;
    struct stat st;
    if (fstat(fd, &st) < 0 || st.st_size != (off_t)sizeof(seeray_control)) {
        int saved = errno ? errno : EPROTO;
        close(fd); errno = saved; return -1;
    }
    if (map_fd(fd, 1, mapping) < 0) { int saved = errno; close(fd); errno = saved; return -1; }
    if (mapping->control->magic != SEERAY_SHM_MAGIC ||
        mapping->control->version != SEERAY_SHM_VERSION ||
        mapping->control->struct_size != sizeof(seeray_control) ||
        !atomics_are_lock_free(mapping->control)) {
        seeray_close(mapping); errno = EPROTO; return -1;
    }
    return 0;
}

int seeray_open_writer(const char *name, seeray_mapping *mapping, int create) {
    if (!seeray_name_valid(name) || !mapping) { errno = EINVAL; return -1; }
    int flags = O_RDWR | (create ? O_CREAT : 0);
    int fd = shm_open(name, flags, 0640);
    if (fd < 0) return -1;
    struct stat st;
    if (fstat(fd, &st) < 0) { int saved = errno; close(fd); errno = saved; return -1; }
    if (st.st_size == 0 && create) {
        if (ftruncate(fd, (off_t)sizeof(seeray_control)) < 0) { int saved = errno; close(fd); errno = saved; return -1; }
        if (map_fd(fd, 0, mapping) < 0) { int saved = errno; close(fd); errno = saved; return -1; }
        memset(mapping->control, 0, sizeof(seeray_control));
        mapping->control->version = SEERAY_SHM_VERSION;
        mapping->control->struct_size = sizeof(seeray_control);
        atomic_init(&mapping->control->current_idx, 0);
        atomic_init(&mapping->control->active_task_count, 0);
        atomic_init(&mapping->control->slots[0].sequence, 0);
        atomic_init(&mapping->control->slots[1].sequence, 0);
        for (size_t i = 0; i < sizeof(seeray_rule_slot); ++i) {
            atomic_init(&mapping->control->slots[0].bytes[i], 0);
            atomic_init(&mapping->control->slots[1].bytes[i], 0);
        }
        atomic_thread_fence(memory_order_release);
        mapping->control->magic = SEERAY_SHM_MAGIC;
        return 0;
    }
    if (st.st_size != (off_t)sizeof(seeray_control)) { close(fd); errno = EPROTO; return -1; }
    if (map_fd(fd, 0, mapping) < 0) { int saved = errno; close(fd); errno = saved; return -1; }
    if (mapping->control->magic != SEERAY_SHM_MAGIC ||
        mapping->control->version != SEERAY_SHM_VERSION ||
        mapping->control->struct_size != sizeof(seeray_control) ||
        !atomics_are_lock_free(mapping->control)) {
        seeray_close(mapping); errno = EPROTO; return -1;
    }
    return 0;
}

void seeray_close(seeray_mapping *mapping) {
    if (!mapping) return;
    if (mapping->control) munmap(mapping->control, mapping->size);
    if (mapping->fd >= 0) close(mapping->fd);
    mapping->control = NULL; mapping->fd = -1; mapping->size = 0;
}

int seeray_snapshot(seeray_control *control, seeray_rule_slot *out) {
    if (!control || !out) { errno = EINVAL; return -1; }
    for (;;) {
        uint32_t idx = atomic_load_explicit(&control->current_idx, memory_order_acquire);
        if (idx > 1) { errno = EPROTO; return -1; }
        seeray_atomic_rule_slot *slot = &control->slots[idx];
        uint32_t before = atomic_load_explicit(&slot->sequence, memory_order_acquire);
        if (before & 1u) continue;
        unsigned char *dst = (unsigned char *)out;
        for (size_t i = 0; i < sizeof(*out); ++i) {
            dst[i] = atomic_load_explicit(&slot->bytes[i], memory_order_relaxed);
        }
        atomic_thread_fence(memory_order_acquire);
        uint32_t after = atomic_load_explicit(&slot->sequence, memory_order_acquire);
        uint32_t current = atomic_load_explicit(&control->current_idx, memory_order_acquire);
        if (before == after && !(after & 1u) && idx == current) return 0;
    }
}

int seeray_publish(seeray_control *control, const seeray_rule_slot *next) {
    if (!control || !next || next->count > SEERAY_MAX_RULES) { errno = EINVAL; return -1; }
    uint32_t current = atomic_load_explicit(&control->current_idx, memory_order_acquire);
    if (current > 1) { errno = EPROTO; return -1; }
    uint32_t target = 1u - current;
    seeray_atomic_rule_slot *slot = &control->slots[target];
    uint32_t sequence = atomic_load_explicit(&slot->sequence, memory_order_relaxed);
    if (sequence & 1u) { errno = EBUSY; return -1; }
    atomic_store_explicit(&slot->sequence, sequence + 1u, memory_order_release);
    const unsigned char *src = (const unsigned char *)next;
    for (size_t i = 0; i < sizeof(*next); ++i) {
        atomic_store_explicit(&slot->bytes[i], src[i], memory_order_relaxed);
    }
    atomic_store_explicit(&slot->sequence, sequence + 2u, memory_order_release);
    atomic_store_explicit(&control->active_task_count, next->count, memory_order_release);
    atomic_store_explicit(&control->current_idx, target, memory_order_release);
    return 0;
}
