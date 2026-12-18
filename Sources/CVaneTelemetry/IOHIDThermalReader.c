#include "CVaneTelemetry.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/hidsystem/IOHIDEventSystemClient.h>
#include <ctype.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// MARK: - Private IOHID Temperature Event APIs (Standard Apple Silicon Path)

typedef struct __IOHIDEvent *VaneIOHIDEventRef;
typedef struct __IOHIDServiceClient *VaneIOHIDServiceClientRef;

extern IOHIDEventSystemClientRef _Nullable IOHIDEventSystemClientCreate(CFAllocatorRef _Nullable allocator);
extern int IOHIDEventSystemClientSetMatching(IOHIDEventSystemClientRef _Nonnull client, CFDictionaryRef _Nullable match);
extern CFArrayRef _Nullable IOHIDEventSystemClientCopyServices(IOHIDEventSystemClientRef _Nonnull client);
extern CFTypeRef _Nullable IOHIDServiceClientCopyProperty(VaneIOHIDServiceClientRef _Nonnull service, CFStringRef _Nonnull key);
extern VaneIOHIDEventRef _Nullable IOHIDServiceClientCopyEvent(
    VaneIOHIDServiceClientRef _Nonnull service,
    int64_t type,
    int32_t options,
    int64_t timeout
);
extern double IOHIDEventGetFloatValue(VaneIOHIDEventRef _Nonnull event, int32_t field);

#define VANE_IOHID_EVENT_TYPE_TEMPERATURE 15
#define VANE_IOHID_TEMPERATURE_FIELD (VANE_IOHID_EVENT_TYPE_TEMPERATURE << 16)
#define VANE_HID_PAGE_APPLE_VENDOR 0xff00
#define VANE_HID_USAGE_TEMPERATURE 5
#define VANE_MAX_HID_SENSORS 96

typedef struct {
    VaneIOHIDServiceClientRef service;
    char id[48];
    char name[96];
    int32_t category;
} VaneHIDCachedSensor;

struct VaneHIDThermalContext {
    IOHIDEventSystemClientRef client;
    int32_t sensor_count;
    VaneHIDCachedSensor sensors[VANE_MAX_HID_SENSORS];
};

static bool str_contains_ci(const char *haystack, const char *needle) {
    if (!haystack || !needle || !*needle) return false;
    size_t nlen = strlen(needle);
    for (const char *p = haystack; *p; p++) {
        size_t i = 0;
        while (i < nlen && p[i] && tolower((unsigned char)p[i]) == tolower((unsigned char)needle[i])) {
            i++;
        }
        if (i == nlen) return true;
    }
    return false;
}

static int32_t classify_hid_sensor(const char *raw_name, char *pretty_name, size_t pretty_size) {
    // M1/M2/M3 MTR sensors + M4 PMU / NAND / Battery sensors
    if (str_contains_ci(raw_name, "pACC") || str_contains_ci(raw_name, "eACC") || str_contains_ci(raw_name, "CPU")) {
        strlcpy(pretty_name, raw_name, pretty_size);
        return VANE_THERMAL_CAT_CPU;
    }
    if (str_contains_ci(raw_name, "GPU")) {
        strlcpy(pretty_name, raw_name, pretty_size);
        return VANE_THERMAL_CAT_GPU;
    }
    if (str_contains_ci(raw_name, "NAND") || str_contains_ci(raw_name, "SSD") || str_contains_ci(raw_name, "NVMe")) {
        snprintf(pretty_name, pretty_size, "SSD %s", raw_name);
        return VANE_THERMAL_CAT_STORAGE;
    }
    if (str_contains_ci(raw_name, "battery") || str_contains_ci(raw_name, "gas gauge")) {
        strlcpy(pretty_name, "Battery Gas Gauge", pretty_size);
        return VANE_THERMAL_CAT_BATTERY;
    }
    if (str_contains_ci(raw_name, "SOC") || str_contains_ci(raw_name, "ANE") || str_contains_ci(raw_name, "tdie")) {
        if (strncmp(raw_name, "PMU tdie", 8) == 0) {
            snprintf(pretty_name, pretty_size, "PMU Die %s", raw_name + 8);
        } else {
            strlcpy(pretty_name, raw_name, pretty_size);
        }
        return VANE_THERMAL_CAT_SOC;
    }
    if (str_contains_ci(raw_name, "PMU tdev")) {
        snprintf(pretty_name, pretty_size, "PMU Rail %s", raw_name + 8);
        return VANE_THERMAL_CAT_SOC;
    }
    if (str_contains_ci(raw_name, "PMU")) {
        strlcpy(pretty_name, raw_name, pretty_size);
        return VANE_THERMAL_CAT_SOC;
    }

    strlcpy(pretty_name, raw_name, pretty_size);
    return VANE_THERMAL_CAT_OTHER;
}

VaneHIDThermalContext * _Nullable vane_hid_thermal_create(void) {
    IOHIDEventSystemClientRef client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
    if (!client) {
        return NULL;
    }

    int page = VANE_HID_PAGE_APPLE_VENDOR;
    int usage = VANE_HID_USAGE_TEMPERATURE;
    CFNumberRef cf_page = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &page);
    CFNumberRef cf_usage = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &usage);
    if (!cf_page || !cf_usage) {
        if (cf_page) CFRelease(cf_page);
        if (cf_usage) CFRelease(cf_usage);
        CFRelease(client);
        return NULL;
    }

    CFStringRef keys[2] = { CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage") };
    CFTypeRef vals[2] = { cf_page, cf_usage };
    CFDictionaryRef match = CFDictionaryCreate(
        kCFAllocatorDefault,
        (const void **)keys,
        vals,
        2,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks
    );
    CFRelease(cf_page);
    CFRelease(cf_usage);

    if (!match) {
        CFRelease(client);
        return NULL;
    }

    IOHIDEventSystemClientSetMatching(client, match);
    CFRelease(match);

    CFArrayRef services = IOHIDEventSystemClientCopyServices(client);
    if (!services) {
        CFRelease(client);
        return NULL;
    }

    VaneHIDThermalContext *ctx = (VaneHIDThermalContext *)calloc(1, sizeof(VaneHIDThermalContext));
    if (!ctx) {
        CFRelease(services);
        CFRelease(client);
        return NULL;
    }
    ctx->client = client;

    CFIndex total = CFArrayGetCount(services);
    for (CFIndex i = 0; i < total && ctx->sensor_count < VANE_MAX_HID_SENSORS; i++) {
        VaneIOHIDServiceClientRef svc = (VaneIOHIDServiceClientRef)CFArrayGetValueAtIndex(services, i);
        if (!svc) continue;

        CFTypeRef prod_ref = IOHIDServiceClientCopyProperty(svc, CFSTR("Product"));
        if (!prod_ref) continue;

        char raw_name[96] = {0};
        bool got_name = false;
        if (CFGetTypeID(prod_ref) == CFStringGetTypeID()) {
            got_name = CFStringGetCString((CFStringRef)prod_ref, raw_name, sizeof(raw_name), kCFStringEncodingUTF8);
        }
        CFRelease(prod_ref);

        if (!got_name || raw_name[0] == '\0') continue;

        // Skip PMU calibration reference sensor (fixed ~51.85 C on M4).
        if (str_contains_ci(raw_name, "tcal")) continue;

        // Deduplicate duplicate HID service entries that share identical Product name.
        bool duplicate = false;
        char pretty[96] = {0};
        int32_t cat = classify_hid_sensor(raw_name, pretty, sizeof(pretty));
        for (int32_t j = 0; j < ctx->sensor_count; j++) {
            if (strcmp(ctx->sensors[j].name, pretty) == 0) {
                duplicate = true;
                break;
            }
        }
        if (duplicate) continue;

        // Validate that this service actually produces a plausible live Celsius reading.
        VaneIOHIDEventRef ev = IOHIDServiceClientCopyEvent(svc, VANE_IOHID_EVENT_TYPE_TEMPERATURE, 0, 0);
        if (!ev) continue;
        double temp = IOHIDEventGetFloatValue(ev, VANE_IOHID_TEMPERATURE_FIELD);
        CFRelease(ev);
        if (!isfinite(temp) || temp <= 5.0 || temp >= 125.0) continue;

        VaneHIDCachedSensor *slot = &ctx->sensors[ctx->sensor_count++];
        slot->service = (VaneIOHIDServiceClientRef)CFRetain(svc);
        snprintf(slot->id, sizeof(slot->id), "hid.%s", raw_name);
        strlcpy(slot->name, pretty, sizeof(slot->name));
        slot->category = cat;
    }

    CFRelease(services);
    return ctx;
}

void vane_hid_thermal_destroy(VaneHIDThermalContext * _Nullable ctx) {
    if (!ctx) return;
    for (int32_t i = 0; i < ctx->sensor_count; i++) {
        if (ctx->sensors[i].service) {
            CFRelease(ctx->sensors[i].service);
            ctx->sensors[i].service = NULL;
        }
    }
    if (ctx->client) {
        CFRelease(ctx->client);
        ctx->client = NULL;
    }
    free(ctx);
}

int32_t vane_hid_thermal_read(
    VaneHIDThermalContext * _Nonnull ctx,
    VaneThermalSensorSample * _Nonnull out_samples,
    int32_t max_samples
) {
    if (ctx->sensor_count <= 0 || max_samples <= 0) return 0;

    int32_t written = 0;
    for (int32_t i = 0; i < ctx->sensor_count && written < max_samples; i++) {
        const VaneHIDCachedSensor *slot = &ctx->sensors[i];
        VaneIOHIDEventRef ev = IOHIDServiceClientCopyEvent(
            slot->service,
            VANE_IOHID_EVENT_TYPE_TEMPERATURE,
            0,
            0
        );
        if (!ev) continue;
        double temp = IOHIDEventGetFloatValue(ev, VANE_IOHID_TEMPERATURE_FIELD);
        CFRelease(ev);

        if (!isfinite(temp) || temp <= 5.0 || temp >= 125.0) continue;

        VaneThermalSensorSample *dst = &out_samples[written++];
        strlcpy(dst->id, slot->id, sizeof(dst->id));
        strlcpy(dst->name, slot->name, sizeof(dst->name));
        dst->category = slot->category;
        dst->celsius = temp;
    }
    return written;
}
