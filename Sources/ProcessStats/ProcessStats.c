#include "ProcessStats.h"
#include <libproc.h>
#include <sys/proc_info.h>
#include <sys/resource.h>
#include <limits.h>
#include <string.h>

int ramshear_list_pids(int32_t *pids, int capacity) {
    if (capacity < 0 || capacity > INT_MAX / (int)sizeof(int32_t)) return -1;
    return proc_listallpids(pids, capacity * (int)sizeof(int32_t));
}

int ramshear_read_process(int32_t pid, uint32_t user_id, ramshear_process_memory *output) {
    if (pid <= 0 || !output) return -1;
    struct proc_bsdinfo before = {0}, after = {0};
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &before, sizeof(before)) != sizeof(before)) return -1;
    if (before.pbi_uid != user_id) return 0;
    struct rusage_info_v2 usage = {0};
    if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&usage) != 0) return -1;
    memset(output, 0, sizeof(*output));
    proc_pidpath(pid, output->path, sizeof(output->path));
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &after, sizeof(after)) != sizeof(after)) return -1;
    if (before.pbi_pid != after.pbi_pid || before.pbi_start_tvsec != after.pbi_start_tvsec ||
        before.pbi_start_tvusec != after.pbi_start_tvusec || after.pbi_uid != user_id) return -1;
    output->pid = pid;
    output->parent_pid = after.pbi_ppid;
    output->footprint = usage.ri_phys_footprint;
    if (after.pbi_name[0]) memcpy(output->name, after.pbi_name, sizeof(after.pbi_name));
    else memcpy(output->name, after.pbi_comm, sizeof(after.pbi_comm));
    return 1;
}
