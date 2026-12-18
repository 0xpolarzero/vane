#include "CVaneTelemetry.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <libproc.h>
#include <mach/host_info.h>
#include <mach/mach.h>
#include <mach/mach_host.h>
#include <mach/mach_time.h>
#include <mach/processor_info.h>
#include <mach/vm_map.h>
#include <mach/vm_statistics.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/proc_info.h>
#include <sys/sysctl.h>
#include <sys/time.h>

// MARK: - Cached Mach Globals (Initialized Once)

static mach_timebase_info_data_t g_timebase = { 0, 0 };
static vm_size_t g_page_size = 0;
static uint64_t g_total_memory = 0;
static pthread_once_t g_mach_once = PTHREAD_ONCE_INIT;

static void vane_mach_init_once(void) {
    mach_timebase_info(&g_timebase);
    if (g_timebase.denom == 0) {
        g_timebase.numer = 1;
        g_timebase.denom = 1;
    }

    mach_port_t host = mach_host_self();
    if (host_page_size(host, &g_page_size) != KERN_SUCCESS || g_page_size == 0) {
        g_page_size = vm_kernel_page_size;
    }
    mach_port_deallocate(mach_task_self(), host);

    size_t mem_len = sizeof(g_total_memory);
    if (sysctlbyname("hw.memsize", &g_total_memory, &mem_len, NULL, 0) != 0) {
        g_total_memory = 0;
    }
}

static inline uint64_t vane_ticks_to_ns(uint64_t ticks) {
    if (g_timebase.numer == g_timebase.denom) {
        return ticks;
    }
    return (uint64_t)(((__uint128_t)ticks * (__uint128_t)g_timebase.numer) / (__uint128_t)g_timebase.denom);
}

uint64_t vane_monotonic_time_ns(void) {
    pthread_once(&g_mach_once, vane_mach_init_once);
    return vane_ticks_to_ns(mach_absolute_time());
}

double vane_read_uptime_seconds(void) {
    struct timeval boottime;
    size_t len = sizeof(boottime);
    int mib[2] = { CTL_KERN, KERN_BOOTTIME };
    if (sysctl(mib, 2, &boottime, &len, NULL, 0) != 0) {
        return 0.0;
    }
    struct timeval now;
    gettimeofday(&now, NULL);
    double sec = (double)(now.tv_sec - boottime.tv_sec) + (double)(now.tv_usec - boottime.tv_usec) / 1e6;
    return sec > 0.0 ? sec : 0.0;
}

// MARK: - CPU Cluster Map (One-Time Startup Discovery via IOPlatformDevice)

int32_t vane_read_cpu_cluster_map(uint8_t * _Nonnull out_is_performance, int32_t max_cores) {
    if (max_cores <= 0) return 0;

    CFMutableDictionaryRef matching = IOServiceMatching("IOPlatformDevice");
    if (!matching) return 0;

    io_iterator_t iter = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) != KERN_SUCCESS) {
        return 0;
    }

    int32_t max_index_seen = -1;
    uint8_t seen[256];
    memset(seen, 0, sizeof(seen));
    uint8_t is_perf[256];
    memset(is_perf, 0, sizeof(is_perf));

    io_object_t service = IO_OBJECT_NULL;
    while ((service = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
        CFTypeRef name_ref = IORegistryEntryCreateCFProperty(service, CFSTR("name"), kCFAllocatorDefault, 0);
        CFTypeRef cluster_ref = IORegistryEntryCreateCFProperty(service, CFSTR("cluster-type"), kCFAllocatorDefault, 0);

        if (name_ref && cluster_ref) {
            char name_buf[32] = {0};
            if (CFGetTypeID(name_ref) == CFDataGetTypeID()) {
                CFIndex len = CFDataGetLength((CFDataRef)name_ref);
                if (len > 0 && len < (CFIndex)sizeof(name_buf)) {
                    CFDataGetBytes((CFDataRef)name_ref, CFRangeMake(0, len), (UInt8 *)name_buf);
                    name_buf[len] = '\0';
                }
            } else if (CFGetTypeID(name_ref) == CFStringGetTypeID()) {
                CFStringGetCString((CFStringRef)name_ref, name_buf, sizeof(name_buf), kCFStringEncodingUTF8);
            }

            if (strncmp(name_buf, "cpu", 3) == 0 && name_buf[3] >= '0' && name_buf[3] <= '9') {
                char *endptr = NULL;
                long idx = strtol(name_buf + 3, &endptr, 10);
                if (endptr != name_buf + 3 && *endptr == '\0' && idx >= 0 && idx < 256 && idx < max_cores) {
                    char cluster_ch = '\0';
                    if (CFGetTypeID(cluster_ref) == CFDataGetTypeID()) {
                        if (CFDataGetLength((CFDataRef)cluster_ref) > 0) {
                            UInt8 b = 0;
                            CFDataGetBytes((CFDataRef)cluster_ref, CFRangeMake(0, 1), &b);
                            cluster_ch = (char)b;
                        }
                    } else if (CFGetTypeID(cluster_ref) == CFStringGetTypeID()) {
                        char cbuf[8] = {0};
                        if (CFStringGetCString((CFStringRef)cluster_ref, cbuf, sizeof(cbuf), kCFStringEncodingUTF8)) {
                            cluster_ch = cbuf[0];
                        }
                    }

                    if (cluster_ch == 'P' || cluster_ch == 'E') {
                        seen[idx] = 1;
                        is_perf[idx] = (cluster_ch == 'P') ? 1 : 0;
                        if ((int32_t)idx > max_index_seen) {
                            max_index_seen = (int32_t)idx;
                        }
                    }
                }
            }
        }

        if (name_ref) CFRelease(name_ref);
        if (cluster_ref) CFRelease(cluster_ref);
        IOObjectRelease(service);
    }

    IOObjectRelease(iter);

    if (max_index_seen < 0) return 0;

    int32_t count = max_index_seen + 1;
    for (int32_t i = 0; i < count; i++) {
        if (!seen[i]) return 0; // Incomplete map; let caller use sysctl fallback.
        out_is_performance[i] = is_perf[i];
    }
    return count;
}

// MARK: - CPU Ticks (Fast Summary + Per-Core)

bool vane_read_cpu_summary_ticks(VaneCPUTicks * _Nonnull out_ticks) {
    host_cpu_load_info_data_t info;
    mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    mach_port_t host = mach_host_self();
    kern_return_t kr = host_statistics64(host, HOST_CPU_LOAD_INFO, (host_info64_t)&info, &count);
    mach_port_deallocate(mach_task_self(), host);

    if (kr != KERN_SUCCESS) {
        memset(out_ticks, 0, sizeof(*out_ticks));
        return false;
    }

    out_ticks->user = (uint64_t)info.cpu_ticks[CPU_STATE_USER];
    out_ticks->system = (uint64_t)info.cpu_ticks[CPU_STATE_SYSTEM];
    out_ticks->idle = (uint64_t)info.cpu_ticks[CPU_STATE_IDLE];
    out_ticks->nice = (uint64_t)info.cpu_ticks[CPU_STATE_NICE];
    out_ticks->valid = true;
    return true;
}

int32_t vane_read_cpu_per_core_ticks(VaneCPUTicks * _Nonnull out_cores, int32_t max_cores) {
    if (max_cores <= 0) return 0;

    natural_t num_cpus = 0;
    processor_info_array_t cpu_info = NULL;
    mach_msg_type_number_t num_cpu_info = 0;

    mach_port_t host = mach_host_self();
    kern_return_t kr = host_processor_info(
        host,
        PROCESSOR_CPU_LOAD_INFO,
        &num_cpus,
        &cpu_info,
        &num_cpu_info
    );
    mach_port_deallocate(mach_task_self(), host);

    if (kr != KERN_SUCCESS || cpu_info == NULL) {
        return 0;
    }

    int32_t count = (int32_t)num_cpus;
    if (count > max_cores) count = max_cores;

    for (int32_t i = 0; i < count; i++) {
        int32_t base = i * CPU_STATE_MAX;
        out_cores[i].user = (uint64_t)(uint32_t)cpu_info[base + CPU_STATE_USER];
        out_cores[i].system = (uint64_t)(uint32_t)cpu_info[base + CPU_STATE_SYSTEM];
        out_cores[i].idle = (uint64_t)(uint32_t)cpu_info[base + CPU_STATE_IDLE];
        out_cores[i].nice = (uint64_t)(uint32_t)cpu_info[base + CPU_STATE_NICE];
        out_cores[i].valid = true;
    }

    vm_deallocate(
        mach_task_self(),
        (vm_address_t)cpu_info,
        (vm_size_t)num_cpu_info * sizeof(integer_t)
    );
    return count;
}

// MARK: - Memory (HOST_VM_INFO64 + Swap + Pressure)

bool vane_read_memory(VaneMemorySample * _Nonnull out_sample) {
    pthread_once(&g_mach_once, vane_mach_init_once);
    memset(out_sample, 0, sizeof(*out_sample));

    vm_statistics64_data_t vm;
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    mach_port_t host = mach_host_self();
    kern_return_t kr = host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &count);
    mach_port_deallocate(mach_task_self(), host);

    if (kr != KERN_SUCCESS) {
        return false;
    }

    uint64_t ps = (uint64_t)g_page_size;
    uint64_t internal_bytes = (uint64_t)vm.internal_page_count * ps;
    uint64_t purgeable_bytes = (uint64_t)vm.purgeable_count * ps;
    uint64_t external_bytes = (uint64_t)vm.external_page_count * ps;
    uint64_t wired_bytes = (uint64_t)vm.wire_count * ps;
    uint64_t compressed_bytes = (uint64_t)vm.compressor_page_count * ps;

    uint64_t app_bytes = internal_bytes > purgeable_bytes ? (internal_bytes - purgeable_bytes) : 0;
    uint64_t cached_bytes = external_bytes + purgeable_bytes;
    uint64_t used_bytes = app_bytes + wired_bytes + compressed_bytes;
    uint64_t total_bytes = g_total_memory;

    uint64_t free_bytes = 0;
    if (total_bytes > used_bytes + cached_bytes) {
        free_bytes = total_bytes - used_bytes - cached_bytes;
    } else {
        free_bytes = (uint64_t)vm.free_count * ps;
    }

    struct xsw_usage swap;
    memset(&swap, 0, sizeof(swap));
    size_t swap_len = sizeof(swap);
    if (sysctlbyname("vm.swapusage", &swap, &swap_len, NULL, 0) == 0) {
        out_sample->swap_used_bytes = swap.xsu_used;
        out_sample->swap_total_bytes = swap.xsu_total;
    }

    int32_t pressure = 1;
    size_t pressure_len = sizeof(pressure);
    if (sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &pressure_len, NULL, 0) != 0) {
        pressure = 1;
    }

    out_sample->total_bytes = total_bytes;
    out_sample->app_bytes = app_bytes;
    out_sample->wired_bytes = wired_bytes;
    out_sample->compressed_bytes = compressed_bytes;
    out_sample->cached_bytes = cached_bytes;
    out_sample->free_bytes = free_bytes;
    out_sample->pressure_level = pressure;
    out_sample->valid = true;
    return true;
}

// MARK: - Process Inspection (libproc)

bool vane_read_process_info(pid_t pid, VaneRawProcessInfo * _Nonnull out_info) {
    pthread_once(&g_mach_once, vane_mach_init_once);
    memset(out_info, 0, sizeof(*out_info));
    out_info->pid = pid;

    struct proc_bsdinfo bsd;
    int bsd_ret = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, (int)sizeof(bsd));
    if (bsd_ret <= 0) {
        return false;
    }

    out_info->uid = bsd.pbi_uid;

    // Prefer pbi_name (up to 32 chars) falling back to pbi_comm (16 chars).
    if (bsd.pbi_name[0] != '\0') {
        strlcpy(out_info->name, bsd.pbi_name, sizeof(out_info->name));
    } else if (bsd.pbi_comm[0] != '\0') {
        strlcpy(out_info->name, bsd.pbi_comm, sizeof(out_info->name));
    }

    // Read full path to recover untruncated executable names for helper apps.
    char path_buf[PROC_PIDPATHINFO_MAXSIZE];
    int path_len = proc_pidpath(pid, path_buf, (uint32_t)sizeof(path_buf));
    if (path_len > 0) {
        path_buf[sizeof(path_buf) - 1] = '\0';
        strlcpy(out_info->path, path_buf, sizeof(out_info->path));
        const char *slash = strrchr(path_buf, '/');
        const char *base = (slash && slash[1] != '\0') ? (slash + 1) : path_buf;
        if (base[0] != '\0' && (out_info->name[0] == '\0' || strlen(base) > strlen(out_info->name))) {
            strlcpy(out_info->name, base, sizeof(out_info->name));
        }
    }

    if (out_info->name[0] == '\0') {
        proc_name(pid, out_info->name, (uint32_t)sizeof(out_info->name));
    }
    if (out_info->name[0] == '\0') {
        snprintf(out_info->name, sizeof(out_info->name), "pid %d", (int)pid);
    }

    // CPU time & threads via PROC_PIDTASKINFO
    struct proc_taskinfo task;
    int task_ret = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, (int)sizeof(task));
    bool has_task = (task_ret == (int)sizeof(task));
    if (has_task) {
        uint64_t total_ticks = task.pti_total_user + task.pti_total_system;
        out_info->cpu_time_ns = vane_ticks_to_ns(total_ticks);
        out_info->thread_count = task.pti_threadnum;
    }

    // Accurate phys_footprint (Activity Monitor "Memory") via proc_pid_rusage(RUSAGE_INFO_V4)
    struct rusage_info_v4 ru;
    memset(&ru, 0, sizeof(ru));
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&ru) == 0) {
        out_info->phys_footprint_bytes = ru.ri_phys_footprint;
        if (!has_task) {
            out_info->cpu_time_ns = vane_ticks_to_ns(ru.ri_user_time + ru.ri_system_time);
        }
    } else if (has_task) {
        out_info->phys_footprint_bytes = task.pti_resident_size;
    }

    return true;
}

bool vane_get_process_uid(pid_t pid, uid_t * _Nonnull out_uid) {
    struct proc_bsdinfo bsd;
    int ret = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, (int)sizeof(bsd));
    if (ret <= 0) {
        *out_uid = 0;
        return false;
    }
    *out_uid = bsd.pbi_uid;
    return true;
}
