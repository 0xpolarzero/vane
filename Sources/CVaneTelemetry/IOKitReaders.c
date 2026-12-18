#include "CVaneTelemetry.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// MARK: - CoreFoundation Extraction Helpers

static bool cf_dict_get_int64(CFDictionaryRef dict, CFStringRef key, int64_t *out_val) {
    if (!dict) return false;
    CFTypeRef ref = CFDictionaryGetValue(dict, key);
    if (!ref || CFGetTypeID(ref) != CFNumberGetTypeID()) return false;
    return CFNumberGetValue((CFNumberRef)ref, kCFNumberSInt64Type, out_val);
}

static bool cf_dict_get_uint64(CFDictionaryRef dict, CFStringRef key, uint64_t *out_val) {
    int64_t signed_val = 0;
    if (!cf_dict_get_int64(dict, key, &signed_val)) return false;
    *out_val = signed_val >= 0 ? (uint64_t)signed_val : 0;
    return true;
}

static bool cf_dict_get_double(CFDictionaryRef dict, CFStringRef key, double *out_val) {
    if (!dict) return false;
    CFTypeRef ref = CFDictionaryGetValue(dict, key);
    if (!ref || CFGetTypeID(ref) != CFNumberGetTypeID()) return false;
    return CFNumberGetValue((CFNumberRef)ref, kCFNumberDoubleType, out_val);
}

static bool io_entry_get_int64(io_registry_entry_t entry, CFStringRef key, int64_t *out_val) {
    CFTypeRef ref = IORegistryEntryCreateCFProperty(entry, key, kCFAllocatorDefault, 0);
    if (!ref) return false;
    bool ok = false;
    if (CFGetTypeID(ref) == CFNumberGetTypeID()) {
        ok = CFNumberGetValue((CFNumberRef)ref, kCFNumberSInt64Type, out_val);
    }
    CFRelease(ref);
    return ok;
}

static bool io_entry_get_bool(io_registry_entry_t entry, CFStringRef key, bool *out_val) {
    CFTypeRef ref = IORegistryEntryCreateCFProperty(entry, key, kCFAllocatorDefault, 0);
    if (!ref) return false;
    bool ok = false;
    if (CFGetTypeID(ref) == CFBooleanGetTypeID()) {
        *out_val = CFBooleanGetValue((CFBooleanRef)ref);
        ok = true;
    } else if (CFGetTypeID(ref) == CFNumberGetTypeID()) {
        int64_t v = 0;
        if (CFNumberGetValue((CFNumberRef)ref, kCFNumberSInt64Type, &v)) {
            *out_val = (v != 0);
            ok = true;
        }
    }
    CFRelease(ref);
    return ok;
}

static bool io_entry_get_string(io_registry_entry_t entry, CFStringRef key, char *buf, size_t buf_size) {
    CFTypeRef ref = IORegistryEntryCreateCFProperty(entry, key, kCFAllocatorDefault, 0);
    if (!ref) return false;
    bool ok = false;
    if (CFGetTypeID(ref) == CFStringGetTypeID()) {
        ok = CFStringGetCString((CFStringRef)ref, buf, (CFIndex)buf_size, kCFStringEncodingUTF8);
    } else if (CFGetTypeID(ref) == CFDataGetTypeID()) {
        CFIndex len = CFDataGetLength((CFDataRef)ref);
        if (len > 0) {
            size_t copy_len = (size_t)len < (buf_size - 1) ? (size_t)len : (buf_size - 1);
            CFDataGetBytes((CFDataRef)ref, CFRangeMake(0, (CFIndex)copy_len), (UInt8 *)buf);
            buf[copy_len] = '\0';
            ok = true;
        }
    }
    CFRelease(ref);
    return ok;
}

// MARK: - GPU IOAccelerator Reader (Cached io_service_t, Targeted Property Read)

struct VaneGPUContext {
    io_service_t service;
    char model_name[128];
    int32_t core_count;
};

VaneGPUContext * _Nullable vane_gpu_create(void) {
    CFMutableDictionaryRef matching = IOServiceMatching("IOAccelerator");
    if (!matching) return NULL;

    io_iterator_t iter = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) != KERN_SUCCESS) {
        return NULL;
    }

    io_service_t chosen = IO_OBJECT_NULL;
    io_service_t candidate = IO_OBJECT_NULL;
    while ((candidate = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
        CFTypeRef stats = IORegistryEntryCreateCFProperty(candidate, CFSTR("PerformanceStatistics"), kCFAllocatorDefault, 0);
        if (stats) {
            CFRelease(stats);
            chosen = candidate;
            break;
        }
        if (chosen == IO_OBJECT_NULL) {
            chosen = candidate;
        } else {
            IOObjectRelease(candidate);
        }
    }
    IOObjectRelease(iter);

    if (chosen == IO_OBJECT_NULL) {
        return NULL;
    }

    VaneGPUContext *ctx = (VaneGPUContext *)calloc(1, sizeof(VaneGPUContext));
    if (!ctx) {
        IOObjectRelease(chosen);
        return NULL;
    }
    ctx->service = chosen;

    if (!io_entry_get_string(chosen, CFSTR("model"), ctx->model_name, sizeof(ctx->model_name))) {
        strlcpy(ctx->model_name, "Apple GPU", sizeof(ctx->model_name));
    }
    int64_t cores = 0;
    if (io_entry_get_int64(chosen, CFSTR("gpu-core-count"), &cores) && cores > 0 && cores <= 1024) {
        ctx->core_count = (int32_t)cores;
    }
    return ctx;
}

void vane_gpu_destroy(VaneGPUContext * _Nullable ctx) {
    if (!ctx) return;
    if (ctx->service != IO_OBJECT_NULL) {
        IOObjectRelease(ctx->service);
        ctx->service = IO_OBJECT_NULL;
    }
    free(ctx);
}

bool vane_gpu_read(VaneGPUContext * _Nonnull ctx, VaneGPUSample * _Nonnull out_sample) {
    memset(out_sample, 0, sizeof(*out_sample));
    if (ctx->service == IO_OBJECT_NULL) return false;

    strlcpy(out_sample->model_name, ctx->model_name, sizeof(out_sample->model_name));
    out_sample->core_count = ctx->core_count;

    // Fetch ONLY "PerformanceStatistics" — skips the 48 KB IOReportLegend dictionary!
    CFTypeRef stats_ref = IORegistryEntryCreateCFProperty(
        ctx->service,
        CFSTR("PerformanceStatistics"),
        kCFAllocatorDefault,
        0
    );
    if (!stats_ref || CFGetTypeID(stats_ref) != CFDictionaryGetTypeID()) {
        if (stats_ref) CFRelease(stats_ref);
        return false;
    }

    CFDictionaryRef stats = (CFDictionaryRef)stats_ref;
    double dev = 0.0, rend = 0.0, tiler = 0.0;
    uint64_t alloc_mem = 0, in_use_mem = 0;

    cf_dict_get_double(stats, CFSTR("Device Utilization %"), &dev);
    cf_dict_get_double(stats, CFSTR("Renderer Utilization %"), &rend);
    cf_dict_get_double(stats, CFSTR("Tiler Utilization %"), &tiler);
    cf_dict_get_uint64(stats, CFSTR("Alloc system memory"), &alloc_mem);
    cf_dict_get_uint64(stats, CFSTR("In use system memory"), &in_use_mem);

    CFRelease(stats_ref);

    if (dev < 0.0) dev = 0.0;
    if (dev > 100.0) dev = 100.0;
    if (rend < 0.0) rend = 0.0;
    if (rend > 100.0) rend = 100.0;
    if (tiler < 0.0) tiler = 0.0;
    if (tiler > 100.0) tiler = 100.0;

    out_sample->available = true;
    out_sample->device_utilization = dev;
    out_sample->renderer_utilization = rend;
    out_sample->tiler_utilization = tiler;
    out_sample->allocated_memory_bytes = alloc_mem;
    out_sample->in_use_memory_bytes = in_use_mem;
    return true;
}

// MARK: - Disk IOBlockStorageDriver Reader (Cached io_service_t Array)

#define VANE_MAX_BLOCK_DRIVERS 32

struct VaneDiskIOContext {
    io_service_t drivers[VANE_MAX_BLOCK_DRIVERS];
    int32_t count;
};

VaneDiskIOContext * _Nullable vane_disk_io_create(void) {
    CFMutableDictionaryRef matching = IOServiceMatching("IOBlockStorageDriver");
    if (!matching) return NULL;

    io_iterator_t iter = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) != KERN_SUCCESS) {
        return NULL;
    }

    VaneDiskIOContext *ctx = (VaneDiskIOContext *)calloc(1, sizeof(VaneDiskIOContext));
    if (!ctx) {
        IOObjectRelease(iter);
        return NULL;
    }

    io_service_t svc = IO_OBJECT_NULL;
    while ((svc = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
        if (ctx->count < VANE_MAX_BLOCK_DRIVERS) {
            ctx->drivers[ctx->count++] = svc;
        } else {
            IOObjectRelease(svc);
        }
    }
    IOObjectRelease(iter);
    return ctx;
}

void vane_disk_io_destroy(VaneDiskIOContext * _Nullable ctx) {
    if (!ctx) return;
    for (int32_t i = 0; i < ctx->count; i++) {
        if (ctx->drivers[i] != IO_OBJECT_NULL) {
            IOObjectRelease(ctx->drivers[i]);
            ctx->drivers[i] = IO_OBJECT_NULL;
        }
    }
    free(ctx);
}

bool vane_disk_io_read(VaneDiskIOContext * _Nonnull ctx, VaneDiskIOCounters * _Nonnull out_counters) {
    memset(out_counters, 0, sizeof(*out_counters));
    if (ctx->count <= 0) return false;

    uint64_t total_rb = 0, total_wb = 0, total_ro = 0, total_wo = 0;
    bool any_ok = false;

    for (int32_t i = 0; i < ctx->count; i++) {
        CFTypeRef stats_ref = IORegistryEntryCreateCFProperty(
            ctx->drivers[i],
            CFSTR("Statistics"),
            kCFAllocatorDefault,
            0
        );
        if (!stats_ref || CFGetTypeID(stats_ref) != CFDictionaryGetTypeID()) {
            if (stats_ref) CFRelease(stats_ref);
            continue;
        }

        CFDictionaryRef stats = (CFDictionaryRef)stats_ref;
        uint64_t rb = 0, wb = 0, ro = 0, wo = 0;
        cf_dict_get_uint64(stats, CFSTR("Bytes (Read)"), &rb);
        cf_dict_get_uint64(stats, CFSTR("Bytes (Write)"), &wb);
        cf_dict_get_uint64(stats, CFSTR("Operations (Read)"), &ro);
        cf_dict_get_uint64(stats, CFSTR("Operations (Write)"), &wo);
        CFRelease(stats_ref);

        total_rb += rb;
        total_wb += wb;
        total_ro += ro;
        total_wo += wo;
        any_ok = true;
    }

    if (!any_ok) return false;
    out_counters->bytes_read = total_rb;
    out_counters->bytes_written = total_wb;
    out_counters->operations_read = total_ro;
    out_counters->operations_written = total_wo;
    out_counters->valid = true;
    return true;
}

// MARK: - Battery AppleSmartBattery Reader (Cached io_service_t, Targeted Properties)

struct VaneBatteryContext {
    io_service_t service;
};

VaneBatteryContext * _Nullable vane_battery_create(void) {
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"));
    if (svc == IO_OBJECT_NULL) {
        return NULL;
    }
    VaneBatteryContext *ctx = (VaneBatteryContext *)calloc(1, sizeof(VaneBatteryContext));
    if (!ctx) {
        IOObjectRelease(svc);
        return NULL;
    }
    ctx->service = svc;
    return ctx;
}

void vane_battery_destroy(VaneBatteryContext * _Nullable ctx) {
    if (!ctx) return;
    if (ctx->service != IO_OBJECT_NULL) {
        IOObjectRelease(ctx->service);
        ctx->service = IO_OBJECT_NULL;
    }
    free(ctx);
}

bool vane_battery_read(VaneBatteryContext * _Nonnull ctx, VaneBatterySample * _Nonnull out_sample) {
    memset(out_sample, 0, sizeof(*out_sample));
    out_sample->time_remaining_minutes = -1;
    if (ctx->service == IO_OBJECT_NULL) return false;

    bool installed = true;
    if (io_entry_get_bool(ctx->service, CFSTR("BatteryInstalled"), &installed) && !installed) {
        return false;
    }
    out_sample->present = true;

    int64_t cur_cap = 0, max_cap = 100;
    io_entry_get_int64(ctx->service, CFSTR("CurrentCapacity"), &cur_cap);
    io_entry_get_int64(ctx->service, CFSTR("MaxCapacity"), &max_cap);
    if (max_cap > 0) {
        double pct = (double)cur_cap / (double)max_cap * 100.0;
        if (pct < 0.0) pct = 0.0;
        if (pct > 100.0) pct = 100.0;
        out_sample->charge_percent = pct;
    }

    io_entry_get_bool(ctx->service, CFSTR("ExternalConnected"), &out_sample->external_connected);
    io_entry_get_bool(ctx->service, CFSTR("IsCharging"), &out_sample->is_charging);
    io_entry_get_bool(ctx->service, CFSTR("FullyCharged"), &out_sample->fully_charged);

    int64_t cycle = 0;
    if (io_entry_get_int64(ctx->service, CFSTR("CycleCount"), &cycle) && cycle >= 0) {
        out_sample->cycle_count = (int32_t)cycle;
    }

    int64_t voltage_mv = 0, instant_amp_ma = 0;
    if (io_entry_get_int64(ctx->service, CFSTR("Voltage"), &voltage_mv) && voltage_mv > 0) {
        out_sample->voltage_volts = (double)voltage_mv / 1000.0;
    }
    if (!io_entry_get_int64(ctx->service, CFSTR("InstantAmperage"), &instant_amp_ma)) {
        io_entry_get_int64(ctx->service, CFSTR("Amperage"), &instant_amp_ma);
    }
    out_sample->amperage_amps = (double)instant_amp_ma / 1000.0;

    // Time remaining (ignore 65535 sentinel / invalid negative values).
    int64_t time_rem = -1;
    if (out_sample->is_charging) {
        io_entry_get_int64(ctx->service, CFSTR("AvgTimeToFull"), &time_rem);
    } else if (!out_sample->external_connected) {
        if (!io_entry_get_int64(ctx->service, CFSTR("TimeRemaining"), &time_rem) || time_rem <= 0 || time_rem >= 65535) {
            io_entry_get_int64(ctx->service, CFSTR("AvgTimeToEmpty"), &time_rem);
        }
    }
    if (time_rem > 0 && time_rem < 65535) {
        out_sample->time_remaining_minutes = (int32_t)time_rem;
    }

    // Optional top-level Temperature (centi-Celsius, e.g. 3040 -> 30.40 C)
    int64_t temp_raw = 0;
    if (io_entry_get_int64(ctx->service, CFSTR("Temperature"), &temp_raw) ||
        io_entry_get_int64(ctx->service, CFSTR("VirtualTemperature"), &temp_raw)) {
        double c = (double)temp_raw / 100.0;
        if (c > 200.0) c -= 273.15; // Fallback if deci-Kelvin on some models
        if (c > 5.0 && c < 100.0) {
            out_sample->has_temperature = true;
            out_sample->temperature_celsius = c;
        }
    }

    // ChargerData -> NotChargingReason (detects macOS 80% Optimized Charging Hold!)
    int64_t not_charging_reason = 0;
    if (io_entry_get_int64(ctx->service, CFSTR("NotChargingReason"), &not_charging_reason)) {
        out_sample->not_charging_reason = (int32_t)not_charging_reason;
    }
    CFTypeRef charger_ref = IORegistryEntryCreateCFProperty(ctx->service, CFSTR("ChargerData"), kCFAllocatorDefault, 0);
    if (charger_ref && CFGetTypeID(charger_ref) == CFDictionaryGetTypeID()) {
        int64_t ncr = 0;
        if (cf_dict_get_int64((CFDictionaryRef)charger_ref, CFSTR("NotChargingReason"), &ncr) && ncr != 0) {
            out_sample->not_charging_reason = (int32_t)ncr;
        }
    }
    if (charger_ref) CFRelease(charger_ref);

    // BatteryData -> DesignCapacity, NominalChargeCapacity, AppleRawMaxCapacity, AppleRawCurrentCapacity
    int64_t raw_cur = 0, raw_max = 0, nom_cap = 0, design_cap = 0;
    io_entry_get_int64(ctx->service, CFSTR("AppleRawCurrentCapacity"), &raw_cur);
    io_entry_get_int64(ctx->service, CFSTR("AppleRawMaxCapacity"), &raw_max);
    io_entry_get_int64(ctx->service, CFSTR("NominalChargeCapacity"), &nom_cap);
    io_entry_get_int64(ctx->service, CFSTR("DesignCapacity"), &design_cap);

    CFTypeRef bdata_ref = IORegistryEntryCreateCFProperty(ctx->service, CFSTR("BatteryData"), kCFAllocatorDefault, 0);
    if (bdata_ref && CFGetTypeID(bdata_ref) == CFDictionaryGetTypeID()) {
        CFDictionaryRef bd = (CFDictionaryRef)bdata_ref;
        if (raw_cur <= 0) cf_dict_get_int64(bd, CFSTR("AppleRawCurrentCapacity"), &raw_cur);
        if (raw_max <= 0) cf_dict_get_int64(bd, CFSTR("AppleRawMaxCapacity"), &raw_max);
        if (nom_cap <= 0) cf_dict_get_int64(bd, CFSTR("NominalChargeCapacity"), &nom_cap);
        if (design_cap <= 0) cf_dict_get_int64(bd, CFSTR("DesignCapacity"), &design_cap);
    }
    if (bdata_ref) CFRelease(bdata_ref);

    out_sample->current_capacity_mah = raw_cur > 0 ? (int32_t)raw_cur : 0;
    // NominalChargeCapacity matches macOS System Settings battery health; fall back to AppleRawMaxCapacity.
    int64_t effective_max = nom_cap > 0 ? nom_cap : raw_max;
    out_sample->max_capacity_mah = effective_max > 0 ? (int32_t)effective_max : 0;
    out_sample->design_capacity_mah = design_cap > 0 ? (int32_t)design_cap : 0;

    // AdapterDetails -> Watts
    CFTypeRef adapter_ref = IORegistryEntryCreateCFProperty(ctx->service, CFSTR("AdapterDetails"), kCFAllocatorDefault, 0);
    if (adapter_ref && CFGetTypeID(adapter_ref) == CFDictionaryGetTypeID()) {
        int64_t watts = 0;
        if (cf_dict_get_int64((CFDictionaryRef)adapter_ref, CFSTR("Watts"), &watts) && watts > 0) {
            out_sample->has_adapter_watts = true;
            out_sample->adapter_watts = (int32_t)watts;
        }
    }
    if (adapter_ref) CFRelease(adapter_ref);

    // PowerTelemetryData -> live SystemLoad / SystemPowerIn / BatteryPower (milliwatts!)
    CFTypeRef ptd_ref = IORegistryEntryCreateCFProperty(ctx->service, CFSTR("PowerTelemetryData"), kCFAllocatorDefault, 0);
    if (ptd_ref && CFGetTypeID(ptd_ref) == CFDictionaryGetTypeID()) {
        CFDictionaryRef ptd = (CFDictionaryRef)ptd_ref;
        int64_t sys_load_mw = 0, sys_in_mw = 0, batt_pwr_mw = 0;
        bool has_sys_load = cf_dict_get_int64(ptd, CFSTR("SystemLoad"), &sys_load_mw);
        bool has_sys_in = cf_dict_get_int64(ptd, CFSTR("SystemPowerIn"), &sys_in_mw);
        bool has_batt_pwr = cf_dict_get_int64(ptd, CFSTR("BatteryPower"), &batt_pwr_mw);

        if (has_sys_load && sys_load_mw > 0 && sys_load_mw < 500000) {
            out_sample->has_system_power = true;
            out_sample->system_power_watts = (double)sys_load_mw / 1000.0;
        } else if (has_sys_in && sys_in_mw > 0 && sys_in_mw < 500000) {
            out_sample->has_system_power = true;
            out_sample->system_power_watts = (double)sys_in_mw / 1000.0;
        }

        if (has_batt_pwr && llabs(batt_pwr_mw) < 500000) {
            out_sample->has_battery_power = true;
            out_sample->battery_power_watts = (double)batt_pwr_mw / 1000.0;
        }
    }
    if (ptd_ref) CFRelease(ptd_ref);

    // Compute V * I battery power fallback if PowerTelemetryData omitted it.
    if (!out_sample->has_battery_power && out_sample->voltage_volts > 0.0) {
        out_sample->has_battery_power = true;
        out_sample->battery_power_watts = out_sample->voltage_volts * out_sample->amperage_amps;
    }
    if (!out_sample->has_system_power && !out_sample->external_connected && out_sample->has_battery_power) {
        double draw = fabs(out_sample->battery_power_watts);
        if (draw > 0.1) {
            out_sample->has_system_power = true;
            out_sample->system_power_watts = draw;
        }
    }

    return true;
}

// MARK: - Bluetooth Peripheral Battery Scanner (Lazy, Panel-Only)

static void scan_bluetooth_class(
    const char *class_name,
    VaneBluetoothDeviceSample *out_devices,
    int32_t max_devices,
    int32_t *io_count
) {
    if (*io_count >= max_devices) return;
    CFMutableDictionaryRef matching = IOServiceMatching(class_name);
    if (!matching) return;

    io_iterator_t iter = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) != KERN_SUCCESS) {
        return;
    }

    io_service_t svc = IO_OBJECT_NULL;
    while ((svc = IOIteratorNext(iter)) != IO_OBJECT_NULL && *io_count < max_devices) {
        int64_t b_main = -1, b_left = -1, b_right = -1, b_case = -1;
        bool has_any_batt = false;

        if (io_entry_get_int64(svc, CFSTR("BatteryPercent"), &b_main) && b_main >= 0 && b_main <= 100) {
            has_any_batt = true;
        } else if (io_entry_get_int64(svc, CFSTR("BatteryPercentSingle"), &b_main) && b_main >= 0 && b_main <= 100) {
            has_any_batt = true;
        } else {
            b_main = -1;
        }

        if (io_entry_get_int64(svc, CFSTR("BatteryPercentLeft"), &b_left) && b_left >= 0 && b_left <= 100) {
            has_any_batt = true;
        } else {
            b_left = -1;
        }
        if (io_entry_get_int64(svc, CFSTR("BatteryPercentRight"), &b_right) && b_right >= 0 && b_right <= 100) {
            has_any_batt = true;
        } else {
            b_right = -1;
        }
        if (io_entry_get_int64(svc, CFSTR("BatteryPercentCase"), &b_case) && b_case >= 0 && b_case <= 100) {
            has_any_batt = true;
        } else {
            b_case = -1;
        }

        if (!has_any_batt) {
            IOObjectRelease(svc);
            continue;
        }

        char name[128] = {0};
        if (!io_entry_get_string(svc, CFSTR("Product"), name, sizeof(name)) || name[0] == '\0') {
            if (!io_entry_get_string(svc, CFSTR("DeviceName"), name, sizeof(name)) || name[0] == '\0') {
                io_entry_get_string(svc, CFSTR("BluetoothDeviceName"), name, sizeof(name));
            }
        }
        if (name[0] == '\0') {
            IOObjectRelease(svc);
            continue;
        }

        // Skip internal laptop keyboard/trackpad (Transport == "SPI" or "FIFO" or "USB" unless Bluetooth).
        char transport[64] = {0};
        if (io_entry_get_string(svc, CFSTR("Transport"), transport, sizeof(transport))) {
            if (strstr(transport, "Bluetooth") == NULL &&
                strstr(transport, "bluetooth") == NULL &&
                strcmp(class_name, "AppleHSBluetoothDevice") != 0) {
                // Allow AppleDeviceManagementHIDEventService if it explicitly reports BatteryPercent (wireless).
                if (strcmp(transport, "SPI") == 0 || strcmp(transport, "FIFO") == 0) {
                    IOObjectRelease(svc);
                    continue;
                }
            }
        }

        char ident[96] = {0};
        if (!io_entry_get_string(svc, CFSTR("DeviceAddress"), ident, sizeof(ident)) || ident[0] == '\0') {
            if (!io_entry_get_string(svc, CFSTR("SerialNumber"), ident, sizeof(ident)) || ident[0] == '\0') {
                strlcpy(ident, name, sizeof(ident));
            }
        }

        // Deduplicate by identifier or name.
        bool dup = false;
        for (int32_t i = 0; i < *io_count; i++) {
            if (strcmp(out_devices[i].identifier, ident) == 0 || strcmp(out_devices[i].name, name) == 0) {
                // Merge any extra battery fields if present
                if (out_devices[i].battery_percent < 0 && b_main >= 0) out_devices[i].battery_percent = (int32_t)b_main;
                if (out_devices[i].left_battery_percent < 0 && b_left >= 0) out_devices[i].left_battery_percent = (int32_t)b_left;
                if (out_devices[i].right_battery_percent < 0 && b_right >= 0) out_devices[i].right_battery_percent = (int32_t)b_right;
                if (out_devices[i].case_battery_percent < 0 && b_case >= 0) out_devices[i].case_battery_percent = (int32_t)b_case;
                dup = true;
                break;
            }
        }

        if (!dup) {
            VaneBluetoothDeviceSample *dst = &out_devices[(*io_count)++];
            memset(dst, 0, sizeof(*dst));
            strlcpy(dst->identifier, ident, sizeof(dst->identifier));
            strlcpy(dst->name, name, sizeof(dst->name));
            if (!io_entry_get_string(svc, CFSTR("DeviceType"), dst->product_hint, sizeof(dst->product_hint))) {
                strlcpy(dst->product_hint, name, sizeof(dst->product_hint));
            }
            dst->battery_percent = (int32_t)b_main;
            dst->left_battery_percent = (int32_t)b_left;
            dst->right_battery_percent = (int32_t)b_right;
            dst->case_battery_percent = (int32_t)b_case;
            dst->connected = true;
        }

        IOObjectRelease(svc);
    }

    IOObjectRelease(iter);
}

int32_t vane_bluetooth_read_devices(
    VaneBluetoothDeviceSample * _Nonnull out_devices,
    int32_t max_devices
) {
    if (max_devices <= 0) return 0;
    int32_t count = 0;
    scan_bluetooth_class("AppleDeviceManagementHIDEventService", out_devices, max_devices, &count);
    scan_bluetooth_class("AppleHSBluetoothDevice", out_devices, max_devices, &count);
    scan_bluetooth_class("IOBluetoothHIDDriver", out_devices, max_devices, &count);
    return count;
}
