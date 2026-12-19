#include "CVaneTelemetry.h"

#include <IOKit/IOKitLib.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// MARK: - AppleSMC Protocol Structures

#define KERNEL_INDEX_SMC 2
#define SMC_CMD_READ_BYTES 5
#define SMC_CMD_READ_KEYINFO 9

#define VANE_MAX_CACHED_FANS 8
#define VANE_MAX_CACHED_TEMP_KEYS 64

typedef struct {
    char major;
    char minor;
    char build;
    char reserved[1];
    uint16_t release;
} SMCKeyData_vers_t;

typedef struct {
    uint16_t version;
    uint16_t length;
    uint32_t cpuPLimit;
    uint32_t gpuPLimit;
    uint32_t memPLimit;
} SMCKeyData_pLimitData_t;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    char dataAttributes;
} SMCKeyData_keyInfo_t;

typedef struct {
    uint32_t key;
    SMCKeyData_vers_t vers;
    SMCKeyData_pLimitData_t pLimitData;
    SMCKeyData_keyInfo_t keyInfo;
    char result;
    char status;
    char data8;
    uint32_t data32;
    uint8_t bytes[32];
} SMCKeyData_t;

typedef struct {
    char key_str[5];
    uint32_t key_code;
    uint32_t data_size;
    uint32_t data_type;
    bool valid;
} VaneSMCCachedKey;

typedef struct {
    VaneSMCCachedKey actual;
    VaneSMCCachedKey target;
    double min_rpm;
    double max_rpm;
} VaneSMCFanKeySet;

typedef struct {
    VaneSMCCachedKey key;
    char label[64];
    int32_t category;
} VaneSMCTempEntry;

struct VaneSMCContext {
    io_connect_t conn;
    int32_t fan_count;
    VaneSMCFanKeySet fans[VANE_MAX_CACHED_FANS];
    int32_t temp_count;
    VaneSMCTempEntry temps[VANE_MAX_CACHED_TEMP_KEYS];
    int32_t summary_indices[8];
    int32_t summary_count;
    bool has_primary_die_temps;
    VaneSMCCachedKey power_pstr;
};

static inline uint32_t smc_str_to_key(const char *s) {
    return ((uint32_t)(uint8_t)s[0] << 24) |
           ((uint32_t)(uint8_t)s[1] << 16) |
           ((uint32_t)(uint8_t)s[2] << 8) |
           ((uint32_t)(uint8_t)s[3]);
}

static bool smc_call(io_connect_t conn, const SMCKeyData_t *in_data, SMCKeyData_t *out_data) {
    size_t out_len = sizeof(SMCKeyData_t);
    memset(out_data, 0, sizeof(SMCKeyData_t));
    kern_return_t kr = IOConnectCallStructMethod(
        conn,
        KERNEL_INDEX_SMC,
        in_data,
        sizeof(SMCKeyData_t),
        out_data,
        &out_len
    );
    return kr == KERN_SUCCESS && out_data->result == 0;
}

static bool smc_probe_key(io_connect_t conn, const char *key_str, VaneSMCCachedKey *out_cached) {
    memset(out_cached, 0, sizeof(*out_cached));
    if (!key_str || strlen(key_str) != 4) return false;

    SMCKeyData_t in_data;
    SMCKeyData_t out_data;
    memset(&in_data, 0, sizeof(in_data));
    in_data.key = smc_str_to_key(key_str);
    in_data.data8 = SMC_CMD_READ_KEYINFO;

    if (!smc_call(conn, &in_data, &out_data)) {
        return false;
    }
    if (out_data.keyInfo.dataSize == 0 || out_data.keyInfo.dataSize > 32) {
        return false;
    }

    memcpy(out_cached->key_str, key_str, 5);
    out_cached->key_code = in_data.key;
    out_cached->data_size = out_data.keyInfo.dataSize;
    out_cached->data_type = out_data.keyInfo.dataType;
    out_cached->valid = true;
    return true;
}

static bool smc_decode_value(const uint8_t *b, uint32_t data_type, uint32_t data_size, double *out_val) {
    const uint32_t type_flt  = smc_str_to_key("flt ");
    const uint32_t type_fpe2 = smc_str_to_key("fpe2");
    const uint32_t type_ui8  = smc_str_to_key("ui8 ");
    const uint32_t type_ui16 = smc_str_to_key("ui16");
    const uint32_t type_ui32 = smc_str_to_key("ui32");
    const uint32_t type_sp78 = smc_str_to_key("sp78");
    const uint32_t type_si16 = smc_str_to_key("si16");

    if (data_type == type_flt && data_size == 4) {
        float f = 0.0f;
        memcpy(&f, b, sizeof(float));
        if (!isfinite(f)) return false;
        *out_val = (double)f;
        return true;
    }
    if (data_type == type_fpe2 && data_size >= 2) {
        uint16_t raw = (uint16_t)(((uint16_t)b[0] << 8) | (uint16_t)b[1]);
        *out_val = (double)raw / 4.0;
        return true;
    }
    if (data_type == type_ui8 && data_size >= 1) {
        *out_val = (double)b[0];
        return true;
    }
    if (data_type == type_ui16 && data_size >= 2) {
        uint16_t raw = (uint16_t)(((uint16_t)b[0] << 8) | (uint16_t)b[1]);
        *out_val = (double)raw;
        return true;
    }
    if (data_type == type_ui32 && data_size >= 4) {
        uint32_t raw = ((uint32_t)b[0] << 24) | ((uint32_t)b[1] << 16) |
                       ((uint32_t)b[2] << 8) | (uint32_t)b[3];
        *out_val = (double)raw;
        return true;
    }
    if (data_type == type_sp78 && data_size >= 2) {
        int16_t raw = (int16_t)(((uint16_t)b[0] << 8) | (uint16_t)b[1]);
        *out_val = (double)raw / 256.0;
        return true;
    }
    if (data_type == type_si16 && data_size >= 2) {
        int16_t raw = (int16_t)(((uint16_t)b[0] << 8) | (uint16_t)b[1]);
        *out_val = (double)raw;
        return true;
    }
    return false;
}

static bool smc_read_cached(io_connect_t conn, const VaneSMCCachedKey *cached, double *out_val) {
    if (!cached->valid) return false;
    SMCKeyData_t in_data;
    SMCKeyData_t out_data;
    memset(&in_data, 0, sizeof(in_data));
    in_data.key = cached->key_code;
    in_data.keyInfo.dataSize = cached->data_size;
    in_data.data8 = SMC_CMD_READ_BYTES;
    if (!smc_call(conn, &in_data, &out_data)) {
        return false;
    }
    return smc_decode_value(out_data.bytes, cached->data_type, cached->data_size, out_val);
}

// Curated Apple Silicon (M1/M2/M3/M4) + Intel SMC thermal keys probed once at startup.
typedef struct {
    const char *key;
    const char *label;
    int32_t category;
    bool skip_if_exact_40; // On M4, legacy M1/M2/M3 Tp0* keys sit clamped at 40.00 C.
} VaneSMCTempSpec;

static const VaneSMCTempSpec kSMCTempSpecs[] = {
    // M4-series CPU P-Core & Package die sensors
    { "TCMb", "CPU Package Avg",     VANE_THERMAL_CAT_CPU,     false },
    { "TCMz", "CPU Hotspot Peak",    VANE_THERMAL_CAT_CPU,     false },
    { "TCDX", "CPU Die Avg",         VANE_THERMAL_CAT_CPU,     false },
    { "Tpx8", "CPU P-Cluster 0",     VANE_THERMAL_CAT_CPU,     true  },
    { "TpxA", "CPU P-Cluster 1",     VANE_THERMAL_CAT_CPU,     true  },
    { "TpxC", "CPU P-Cluster 2",     VANE_THERMAL_CAT_CPU,     true  },
    { "Tp1i", "CPU P-Core 0",        VANE_THERMAL_CAT_CPU,     true  },
    { "Tp1m", "CPU P-Core 1",        VANE_THERMAL_CAT_CPU,     true  },
    { "Tp1v", "CPU P-Core 2",        VANE_THERMAL_CAT_CPU,     true  },
    { "Tp21", "CPU P-Core 3",        VANE_THERMAL_CAT_CPU,     true  },
    { "Tp2A", "CPU P-Core 4",        VANE_THERMAL_CAT_CPU,     true  },
    { "Tp2I", "CPU P-Core 5",        VANE_THERMAL_CAT_CPU,     true  },

    // M4 / M3 / M2 / M1 CPU E-Core die sensors
    { "Tex0", "CPU E-Cluster Avg",   VANE_THERMAL_CAT_CPU,     true  },
    { "Tex1", "CPU E-Cluster Peak",  VANE_THERMAL_CAT_CPU,     true  },
    { "Te05", "CPU E-Core 0",        VANE_THERMAL_CAT_CPU,     true  },
    { "Te0S", "CPU E-Core 1",        VANE_THERMAL_CAT_CPU,     true  },
    { "Te04", "CPU E-Core 2",        VANE_THERMAL_CAT_CPU,     true  },
    { "Te0R", "CPU E-Core 3",        VANE_THERMAL_CAT_CPU,     true  },

    // M1 / M2 / M3 CPU P-Core fallback keys (skipped automatically on M4 when clamped at 40.0 C)
    { "Tp01", "CPU P-Core 1",        VANE_THERMAL_CAT_CPU,     true  },
    { "Tp05", "CPU P-Core 2",        VANE_THERMAL_CAT_CPU,     true  },
    { "Tp09", "CPU P-Core 3",        VANE_THERMAL_CAT_CPU,     true  },
    { "Tp0D", "CPU P-Core 4",        VANE_THERMAL_CAT_CPU,     true  },
    { "Tp0T", "CPU P-Core 5",        VANE_THERMAL_CAT_CPU,     true  },
    { "Tp0b", "CPU P-Core 6",        VANE_THERMAL_CAT_CPU,     true  },
    { "TC0P", "CPU Proximity",       VANE_THERMAL_CAT_CPU,     false },

    // Apple Silicon GPU die sensors (may read 0.0 C while GPU is power-gated at idle)
    { "Tg05", "GPU Cluster 0",       VANE_THERMAL_CAT_GPU,     false },
    { "Tg0S", "GPU Cluster 1",       VANE_THERMAL_CAT_GPU,     false },
    { "Tg0Y", "GPU Cluster 2",       VANE_THERMAL_CAT_GPU,     false },
    { "Tg0k", "GPU Cluster 3",       VANE_THERMAL_CAT_GPU,     false },
    { "Tg1V", "GPU Cluster 4",       VANE_THERMAL_CAT_GPU,     false },
    { "Tg2Q", "GPU Cluster 5",       VANE_THERMAL_CAT_GPU,     false },
    { "Tg34", "GPU Cluster 6",       VANE_THERMAL_CAT_GPU,     false },
    { "Tg3q", "GPU Cluster 7",       VANE_THERMAL_CAT_GPU,     false },
    { "Tg0f", "GPU Core Avg",        VANE_THERMAL_CAT_GPU,     false },
    { "Tg0D", "GPU Die",             VANE_THERMAL_CAT_GPU,     false },

    // SoC / Memory / PMU / Wireless / Chassis
    { "Tsx0", "SoC Die Avg",         VANE_THERMAL_CAT_SOC,     false },
    { "Tsx1", "SoC Die Peak",        VANE_THERMAL_CAT_SOC,     false },
    { "TPSP", "SoC Package",         VANE_THERMAL_CAT_SOC,     false },
    { "TPMP", "PMU Main",            VANE_THERMAL_CAT_SOC,     false },
    { "TMVR", "Memory VRM",          VANE_THERMAL_CAT_SOC,     false },
    { "TW0P", "Wireless Module",     VANE_THERMAL_CAT_OTHER,   false },
    { "TaLP", "Airflow Left",        VANE_THERMAL_CAT_OTHER,   false },
    { "TaRF", "Airflow Right",       VANE_THERMAL_CAT_OTHER,   false },
    { "Ts0P", "Palm Rest Left",      VANE_THERMAL_CAT_OTHER,   false },
    { "Ts1P", "Palm Rest Right",     VANE_THERMAL_CAT_OTHER,   false },

    // SSD / Storage
    { "TH0a", "SSD NAND A",          VANE_THERMAL_CAT_STORAGE, false },
    { "TH0b", "SSD NAND B",          VANE_THERMAL_CAT_STORAGE, false },
    { "TH0x", "SSD Controller Peak", VANE_THERMAL_CAT_STORAGE, false },

    // Battery
    { "TB0T", "Battery Pack",        VANE_THERMAL_CAT_BATTERY, false },
    { "TB1T", "Battery Cell 1",      VANE_THERMAL_CAT_BATTERY, false },
    { "TB2T", "Battery Cell 2",      VANE_THERMAL_CAT_BATTERY, false },
};

VaneSMCContext * _Nullable vane_smc_create(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (service == IO_OBJECT_NULL) {
        return NULL;
    }

    io_connect_t conn = IO_OBJECT_NULL;
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, &conn);
    IOObjectRelease(service);
    if (kr != KERN_SUCCESS || conn == IO_OBJECT_NULL) {
        return NULL;
    }

    VaneSMCContext *ctx = (VaneSMCContext *)calloc(1, sizeof(VaneSMCContext));
    if (!ctx) {
        IOServiceClose(conn);
        return NULL;
    }
    ctx->conn = conn;

    // Discover fan count & cache fan key metadata once.
    VaneSMCCachedKey fnum_key;
    double fnum_val = 0.0;
    if (smc_probe_key(conn, "FNum", &fnum_key) && smc_read_cached(conn, &fnum_key, &fnum_val)) {
        int32_t count = (int32_t)llround(fnum_val);
        if (count < 0) count = 0;
        if (count > VANE_MAX_CACHED_FANS) count = VANE_MAX_CACHED_FANS;
        ctx->fan_count = count;

        for (int32_t i = 0; i < count; i++) {
            char k_ac[5], k_mn[5], k_mx[5], k_tg[5];
            snprintf(k_ac, sizeof(k_ac), "F%dAc", i);
            snprintf(k_mn, sizeof(k_mn), "F%dMn", i);
            snprintf(k_mx, sizeof(k_mx), "F%dMx", i);
            snprintf(k_tg, sizeof(k_tg), "F%dTg", i);
            smc_probe_key(conn, k_ac, &ctx->fans[i].actual);
            smc_probe_key(conn, k_tg, &ctx->fans[i].target);

            // Cache hardware-constant min/max fan RPM once at init to halve per-tick SMC calls.
            VaneSMCCachedKey mn_key, mx_key;
            double mn_val = 0.0, mx_val = 0.0;
            if (smc_probe_key(conn, k_mn, &mn_key) && smc_read_cached(conn, &mn_key, &mn_val) && mn_val > 0.0) {
                ctx->fans[i].min_rpm = mn_val;
            }
            if (smc_probe_key(conn, k_mx, &mx_key) && smc_read_cached(conn, &mx_key, &mx_val) && mx_val > 0.0) {
                ctx->fans[i].max_rpm = mx_val;
            }
        }
    }

    // Probe and validate curated temperature keys once.
    const size_t spec_count = sizeof(kSMCTempSpecs) / sizeof(kSMCTempSpecs[0]);
    for (size_t i = 0; i < spec_count && ctx->temp_count < VANE_MAX_CACHED_TEMP_KEYS; i++) {
        const VaneSMCTempSpec *spec = &kSMCTempSpecs[i];
        VaneSMCCachedKey cached;
        if (!smc_probe_key(conn, spec->key, &cached)) {
            continue;
        }
        double val = 0.0;
        if (!smc_read_cached(conn, &cached, &val)) {
            continue;
        }
        // Apple Silicon GPU thermal diodes report 0.0 C while the GPU is power-gated at idle;
        // retain the key so live readings appear immediately once the GPU wakes up.
        bool is_power_gated_gpu = (spec->category == VANE_THERMAL_CAT_GPU && fabs(val) < 0.01);
        if (!is_power_gated_gpu && (val <= 5.0 || val >= 125.0)) {
            continue;
        }
        if (spec->skip_if_exact_40 && fabs(val - 40.0) < 0.0001) {
            continue;
        }
        VaneSMCTempEntry *entry = &ctx->temps[ctx->temp_count++];
        entry->key = cached;
        strlcpy(entry->label, spec->label, sizeof(entry->label));
        entry->category = spec->category;
    }

    // Build ultra-fast 5-6 key summary index list once (1 per primary category + CPU peak).
    bool picked_cat[6] = { false, false, false, false, false, false };
    bool picked_cpu_peak = false;
    for (int32_t i = 0; i < ctx->temp_count && ctx->summary_count < 8; i++) {
        const VaneSMCTempEntry *entry = &ctx->temps[i];
        int32_t cat = entry->category;
        if (cat == VANE_THERMAL_CAT_OTHER) continue;

        if (strcmp(entry->key.key_str, "TCMz") == 0) {
            if (!picked_cpu_peak) {
                ctx->summary_indices[ctx->summary_count++] = i;
                picked_cpu_peak = true;
            }
            continue;
        }
        if (cat >= 0 && cat < 5 && !picked_cat[cat]) {
            ctx->summary_indices[ctx->summary_count++] = i;
            picked_cat[cat] = true;
        }
    }
    ctx->has_primary_die_temps = picked_cat[VANE_THERMAL_CAT_CPU] &&
        (picked_cat[VANE_THERMAL_CAT_GPU] || picked_cat[VANE_THERMAL_CAT_SOC]);

    // Probe total system power key (PSTR) for desktop fallback / cross-check.
    smc_probe_key(conn, "PSTR", &ctx->power_pstr);

    return ctx;
}

void vane_smc_destroy(VaneSMCContext * _Nullable ctx) {
    if (!ctx) return;
    if (ctx->conn != IO_OBJECT_NULL) {
        IOServiceClose(ctx->conn);
        ctx->conn = IO_OBJECT_NULL;
    }
    free(ctx);
}

int32_t vane_smc_fan_count(VaneSMCContext * _Nonnull ctx) {
    return ctx->fan_count;
}

bool vane_smc_read_key_double(VaneSMCContext * _Nonnull ctx, const char * _Nonnull key, double * _Nonnull out_value) {
    VaneSMCCachedKey cached;
    if (!smc_probe_key(ctx->conn, key, &cached)) {
        *out_value = 0.0;
        return false;
    }
    return smc_read_cached(ctx->conn, &cached, out_value);
}

int32_t vane_smc_read_fans(VaneSMCContext * _Nonnull ctx, VaneSMCFanReading * _Nonnull out_fans, int32_t max_fans) {
    if (ctx->fan_count <= 0 || max_fans <= 0) return 0;

    int32_t count = ctx->fan_count < max_fans ? ctx->fan_count : max_fans;
    int32_t written = 0;

    for (int32_t i = 0; i < count; i++) {
        double cur = 0.0, tg = 0.0;
        if (!smc_read_cached(ctx->conn, &ctx->fans[i].actual, &cur)) {
            continue;
        }
        smc_read_cached(ctx->conn, &ctx->fans[i].target, &tg);

        if (cur < 0.0) cur = 0.0;
        if (tg < 0.0) tg = 0.0;

        VaneSMCFanReading *r = &out_fans[written++];
        r->index = i;
        r->current_rpm = cur;
        r->min_rpm = ctx->fans[i].min_rpm;
        r->max_rpm = ctx->fans[i].max_rpm;
        r->target_rpm = tg;
        r->valid = true;
    }

    return written;
}

int32_t vane_smc_read_thermals(
    VaneSMCContext * _Nonnull ctx,
    VaneThermalSensorSample * _Nonnull out_samples,
    int32_t max_samples
) {
    if (ctx->temp_count <= 0 || max_samples <= 0) return 0;

    int32_t written = 0;
    for (int32_t i = 0; i < ctx->temp_count && written < max_samples; i++) {
        const VaneSMCTempEntry *entry = &ctx->temps[i];
        double celsius = 0.0;
        if (!smc_read_cached(ctx->conn, &entry->key, &celsius)) {
            continue;
        }
        if (celsius <= 5.0 || celsius >= 125.0) {
            continue;
        }
        VaneThermalSensorSample *s = &out_samples[written++];
        snprintf(s->id, sizeof(s->id), "smc.%s", entry->key.key_str);
        strlcpy(s->name, entry->label, sizeof(s->name));
        s->category = entry->category;
        s->celsius = celsius;
    }
    return written;
}

int32_t vane_smc_read_summary_thermals(
    VaneSMCContext * _Nonnull ctx,
    VaneThermalSensorSample * _Nonnull out_samples,
    int32_t max_samples
) {
    if (ctx->summary_count <= 0 || max_samples <= 0) return 0;

    int32_t written = 0;
    for (int32_t s_idx = 0; s_idx < ctx->summary_count && written < max_samples; s_idx++) {
        const VaneSMCTempEntry *entry = &ctx->temps[ctx->summary_indices[s_idx]];
        double celsius = 0.0;
        if (!smc_read_cached(ctx->conn, &entry->key, &celsius)) {
            continue;
        }
        if (celsius <= 5.0 || celsius >= 125.0) {
            continue;
        }
        VaneThermalSensorSample *s = &out_samples[written++];
        snprintf(s->id, sizeof(s->id), "smc.%s", entry->key.key_str);
        strlcpy(s->name, entry->label, sizeof(s->name));
        s->category = entry->category;
        s->celsius = celsius;
    }
    return written;
}

bool vane_smc_has_primary_die_temps(VaneSMCContext * _Nonnull ctx) {
    return ctx->has_primary_die_temps;
}

bool vane_smc_read_system_power(VaneSMCContext * _Nonnull ctx, double * _Nonnull out_watts) {
    if (!ctx->power_pstr.valid) {
        *out_watts = 0.0;
        return false;
    }
    double val = 0.0;
    if (!smc_read_cached(ctx->conn, &ctx->power_pstr, &val)) {
        *out_watts = 0.0;
        return false;
    }
    if (val <= 0.1 || val > 500.0) {
        *out_watts = 0.0;
        return false;
    }
    *out_watts = val;
    return true;
}
