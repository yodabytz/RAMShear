#ifndef RAMSHEAR_PROCESS_STATS_H
#define RAMSHEAR_PROCESS_STATS_H
#include <stdint.h>

typedef struct {
    int32_t pid;
    int32_t parent_pid;
    uint64_t footprint;
    char name[64];
    char path[4096];
} ramshear_process_memory;

int ramshear_list_pids(int32_t *pids, int capacity);
/* 1 = readable, 0 = different user, -1 = unavailable/exited. No escalation. */
int ramshear_read_process(int32_t pid, uint32_t user_id, ramshear_process_memory *output);
#endif
