#ifndef ORYN_RECORDING_CORE_H
#define ORYN_RECORDING_CORE_H

#include <stdbool.h>
#include <stdint.h>

typedef struct OrynCaptureClock OrynCaptureClock;

typedef uint8_t OrynCaptureTrack;
enum {
    ORYN_CAPTURE_VIDEO = 0,
    ORYN_CAPTURE_SYSTEM_AUDIO = 1,
    ORYN_CAPTURE_MICROPHONE = 2,
};

// One clock per recording. Serialize access to the handle and destroy it once.
OrynCaptureClock *oryn_capture_clock_create(void);
void oryn_capture_clock_destroy(OrynCaptureClock *clock);

// Control and sample timestamps use the same monotonic clock in nanoseconds.
bool oryn_capture_clock_pause(OrynCaptureClock *clock, int64_t time_ns);
bool oryn_capture_clock_resume(OrynCaptureClock *clock, int64_t time_ns);
// Returns the time on the recording timeline, or -1 for a rejected sample.
int64_t oryn_capture_clock_map(OrynCaptureClock *clock, OrynCaptureTrack track, int64_t time_ns);

#endif
