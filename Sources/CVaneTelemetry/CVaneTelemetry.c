#include "CVaneTelemetry.h"
#include <string.h>

// Phase 1 minimal stub implementation; Phase 2 replaces all functions with live
// Mach, IOKit, AppleSMC, IOHID, and Darwin syscall implementations.

struct VaneSMCContext { int unused; };
struct VaneHIDThermalContext { int unused; };
struct VaneGPUContext { int unused; };
struct VaneDiskIOContext { int unused; };
struct VaneBatteryContext { int unused; };

VaneSMCContext * _Nullable vane_smc_create(void) { return NULL; }
void vane_smc_destroy(VaneSMCContext * _Nullable ctx) { (void)ctx; }
int32_t vane_smc_fan_count(VaneSMCContext * _Nonnull ctx) { (void)ctx; return 0; }
bool vane_smc_read_key_double(VaneSMCContext * _Nonnull ctx, const char * _Nonnull key, double * _Nonnull out_value) {
    (void)ctx; (void)key; *out_value = 0.0; return false;
}
int32_t vane_smc_read_fans(VaneSMCContext * _Nonnull ctx, VaneSMCFanReading * _Nonnull out_fans, int32_t max_fans) {
    (void)ctx; (void)out_fans; (void)max_fans; return 0;
}

VaneHIDThermalContext * _Nullable vane_hid_thermal_create(void) { return NULL; }
void vane_hid_thermal_destroy(VaneHIDThermalContext * _Nullable ctx) { (void)ctx; }
int32_t vane_hid_thermal_read(VaneHIDThermalContext * _Nonnull ctx, VaneThermalSensorSample * _Nonnull out_samples, int32_t max_samples) {
    (void)ctx; (void)out_samples; (void)max_samples; return 0;
}

VaneGPUContext * _Nullable vane_gpu_create(void) { return NULL; }
void vane_gpu_destroy(VaneGPUContext * _Nullable ctx) { (void)ctx; }
bool vane_gpu_read(VaneGPUContext * _Nonnull ctx, VaneGPUSample * _Nonnull out_sample) {
    (void)ctx; memset(out_sample, 0, sizeof(*out_sample)); return false;
}

VaneDiskIOContext * _Nullable vane_disk_io_create(void) { return NULL; }
void vane_disk_io_destroy(VaneDiskIOContext * _Nullable ctx) { (void)ctx; }
bool vane_disk_io_read(VaneDiskIOContext * _Nonnull ctx, VaneDiskIOCounters * _Nonnull out_counters) {
    (void)ctx; memset(out_counters, 0, sizeof(*out_counters)); return false;
}

VaneBatteryContext * _Nullable vane_battery_create(void) { return NULL; }
void vane_battery_destroy(VaneBatteryContext * _Nullable ctx) { (void)ctx; }
bool vane_battery_read(VaneBatteryContext * _Nonnull ctx, VaneBatterySample * _Nonnull out_sample) {
    (void)ctx; memset(out_sample, 0, sizeof(*out_sample)); return false;
}

int32_t vane_bluetooth_read_devices(VaneBluetoothDeviceSample * _Nonnull out_devices, int32_t max_devices) {
    (void)out_devices; (void)max_devices; return 0;
}

bool vane_read_cpu_summary_ticks(VaneCPUTicks * _Nonnull out_ticks) {
    memset(out_ticks, 0, sizeof(*out_ticks)); return false;
}
int32_t vane_read_cpu_per_core_ticks(VaneCPUTicks * _Nonnull out_cores, int32_t max_cores) {
    (void)out_cores; (void)max_cores; return 0;
}

bool vane_read_memory(VaneMemorySample * _Nonnull out_sample) {
    memset(out_sample, 0, sizeof(*out_sample)); return false;
}

bool vane_read_process_info(pid_t pid, VaneRawProcessInfo * _Nonnull out_info) {
    (void)pid; memset(out_info, 0, sizeof(*out_info)); return false;
}
bool vane_get_process_uid(pid_t pid, uid_t * _Nonnull out_uid) {
    (void)pid; *out_uid = 0; return false;
}
