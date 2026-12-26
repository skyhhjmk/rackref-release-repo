#ifndef SEERAY_CONTROL_H
#define SEERAY_CONTROL_H

#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>

#define SEERAY_SHM_MAGIC 0x53455259u
#define SEERAY_SHM_VERSION 2u
#define SEERAY_MAX_RULES 64u
#define SEERAY_HOST_MAX 128u
#define SEERAY_PATH_MAX 256u
#define SEERAY_ID_MAX 40u

typedef struct {
    char id[SEERAY_ID_MAX];
    char host[SEERAY_HOST_MAX];
    char path[SEERAY_PATH_MAX];
    uint32_t flags;
    uint32_t reserved;
    uint64_t quota_remaining;
} seeray_rule;

typedef struct {
    uint32_t count;
    uint32_t reserved;
    seeray_rule rules[SEERAY_MAX_RULES];
} seeray_rule_slot;

typedef struct {
    _Atomic uint32_t sequence;
    _Atomic unsigned char bytes[sizeof(seeray_rule_slot)];
} seeray_atomic_rule_slot;

typedef struct {
    uint32_t magic;
    uint32_t version;
    uint32_t struct_size;
    uint32_t reserved;
    _Atomic uint32_t current_idx;
    _Atomic uint32_t active_task_count;
    uint32_t padding;
    seeray_atomic_rule_slot slots[2];
} seeray_control;

typedef struct {
    int fd;
    seeray_control *control;
    size_t size;
} seeray_mapping;

int seeray_open_readonly(const char *name, seeray_mapping *mapping);
int seeray_open_writer(const char *name, seeray_mapping *mapping, int create);
void seeray_close(seeray_mapping *mapping);
int seeray_snapshot(seeray_control *control, seeray_rule_slot *out);
int seeray_publish(seeray_control *control, const seeray_rule_slot *next);
int seeray_name_valid(const char *name);

#endif
