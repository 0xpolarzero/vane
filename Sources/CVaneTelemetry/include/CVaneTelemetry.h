#ifndef CVANE_TELEMETRY_H
#define CVANE_TELEMETRY_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

// MARK: - AppleSMC Reader (Read-Only, Cached io_connect_t)

typedef struct VaneSMCContext VaneSMCContext;

typedef struct {
    int32_t index;
    double current_rpm;
    double min_rpm;
    double max_rpm;
    double target_rpm;
    bool valid;
} VaneSMCFanReading;

VaneSMCContext * _Nullable vane_smc_create(void);
void vane_smc_destroy(VaneSMCContext * _Nullable ctx);
int32_t vane_smc_fan_count(VaneSMCContext * _Nonnull ctx);
bool vane_smc_read_key_double(VaneSMCContext * _Nonnull ctx, const char * _Nonnull key, double * _Nonnull out_value);
int32_t vane_smc_read_fans(VaneSMCContext * _Nonnull ctx, VaneSMCFanReading * _Nonnull out_fans, int32_t max_fans);

// MARK: - IOHID Apple Silicon Thermal Reader (Cached Client + Services)

typedef struct VaneHIDThermalContext VaneHIDThermalContext;

typedef struct {
    char name[96];
    double celsius;
} VaneThermalSensorSample;

VaneHIDThermalContext * _Nullable vane_hid_thermal_create(void);
void vane_hid_thermal_destroy(VaneHIDThermalContext * _Nullable ctx);
int32_t vane_hid_thermal_read(
    VaneHIDThermalContext * _Nonnull ctx,
    VaneThermalSensorSample * _Nonnull out_samples,
    int32_t max_samples
);

// MARK: - GPU IOAccelerator Reader (Cached io_service_t)

typedef struct VaneGPUContext VaneGPUContext;

typedef struct {
    bool available;
    char model_name[128];
    int32_t core_count;
    double device_utilization;
    double renderer_utilization;
    double tiler_utilization;
    uint64_t allocated_memory_bytes;
    uint64_t in_use_memory_bytes;
} VaneGPUSample;

VaneGPUContext * _Nullable vane_gpu_create(void);
void vane_gpu_destroy(VaneGPUContext * _Nullable ctx);
bool vane_gpu_read(VaneGPUContext * _Nonnull ctx, VaneGPUSample * _Nonnull out_sample);

// MARK: - Disk IOBlockStorageDriver Reader (Cached io_service_t array)

typedef struct VaneDiskIOContext VaneDiskIOContext;

typedef struct {
    uint64_t bytes_read;
    uint64_t bytes_written;
    uint64_t operations_read;
    uint64_t operations_written;
    bool valid;
} VaneDiskIOCounters;

VaneDiskIOContext * _Nullable vane_disk_io_create(void);
void vane_disk_io_destroy(VaneDiskIOContext * _Nullable ctx);
bool vane_disk_io_read(VaneDiskIOContext * _Nonnull ctx, VaneDiskIOCounters * _Nonnull out_counters);

// MARK: - Battery AppleSmartBattery Reader (Cached io_service_t)

typedef struct VaneBatteryContext VaneBatteryContext;

typedef struct {
    bool present;
    double charge_percent;
    bool external_connected;
    bool is_charging;
    bool fully_charged;
    int32_t not_charging_reason;
    bool has_system_power;
    double system_power_watts;
    bool has_battery_power;
    double battery_power_watts;
    bool has_adapter_watts;
    int32_t adapter_watts;
    int32_t current_capacity_mah;
    int32_t max_capacity_mah;
    int32_t design_capacity_mah;
    int32_t cycle_count;
    bool has_temperature;
    double temperature_celsius;
    int32_t time_remaining_minutes;
    double voltage_volts;
    double amperage_amps;
} VaneBatterySample;

VaneBatteryContext * _Nullable vane_battery_create(void);
void vane_battery_destroy(VaneBatteryContext * _Nullable ctx);
bool vane_battery_read(VaneBatteryContext * _Nonnull ctx, VaneBatterySample * _Nonnull out_sample);

// MARK: - Bluetooth Peripheral Battery Reader (Lazy, Panel-Only)

typedef struct {
    char identifier[96];
    char name[128];
    char product_hint[64];
    int32_t battery_percent;       // -1 if unavailable
    int32_t left_battery_percent;  // -1 if unavailable
    int32_t right_battery_percent; // -1 if unavailable
    int32_t case_battery_percent;  // -1 if unavailable
    bool connected;
} VaneBluetoothDeviceSample;

int32_t vane_bluetooth_read_devices(
    VaneBluetoothDeviceSample * _Nonnull out_devices,
    int32_t max_devices
);

// MARK: - Low-Level Mach / Process Helpers

typedef struct {
    uint64_t user;
    uint64_t system;
    uint64_t idle;
    uint64_t nice;
    bool valid;
} VaneCPUTicks;

bool vane_read_cpu_summary_ticks(VaneCPUTicks * _Nonnull out_ticks);
int32_t vane_read_cpu_per_core_ticks(VaneCPUTicks * _Nonnull out_cores, int32_t max_cores);

typedef struct {
    uint64_t total_bytes;
    uint64_t app_bytes;
    uint64_t wired_bytes;
    uint64_t compressed_bytes;
    uint64_t cached_bytes;
    uint64_t free_bytes;
    uint64_t swap_used_bytes;
    uint64_t swap_total_bytes;
    int32_t pressure_level; // 1 = normal, 2 = warn, 4 = critical
    bool valid;
} VaneMemorySample;

bool vane_read_memory(VaneMemorySample * _Nonnull out_sample);

typedef struct {
    pid_t pid;
    uid_t uid;
    uint64_t cpu_time_ns;
    uint64_t phys_footprint_bytes;
    int32_t thread_count;
    char name[128];
    char path[512];
} VaneRawProcessInfo;

bool vane_read_process_info(pid_t pid, VaneRawProcessInfo * _Nonnull out_info);
bool vane_get_process_uid(pid_t pid, uid_t * _Nonnull out_uid);

#ifdef __cplusplus
}
#endif

#endif /* CVANE_TELEMETRY_H */
