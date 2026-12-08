#pragma once

#include <stddef.h>
#include <stdint.h>

typedef struct PadRecognizer PadRecognizer;

typedef struct {
    uint32_t id;
    uint32_t down;
    double x;
    double y;
} PadContact;

typedef enum : uint32_t {
    PadGestureNone = 0,
    PadGestureTipLeft = 1,
    PadGestureTipRight = 2,
    PadGestureFourDoubleTap = 3,
    PadGestureFirstFourTap = 4,
} PadGesture;

PadRecognizer * _Nonnull pad_recognizer_create(void);
void pad_recognizer_destroy(PadRecognizer * _Nonnull recognizer);
void pad_recognizer_reset(PadRecognizer * _Nonnull recognizer);
PadGesture pad_recognizer_observe(PadRecognizer * _Nonnull recognizer,
                                  const PadContact * _Nullable contacts,
                                  size_t count, double timestamp);

uint32_t pad_four_progress(const PadRecognizer * _Nonnull recognizer);
void pad_set_double_tap_interval(PadRecognizer * _Nonnull recognizer, double interval);
