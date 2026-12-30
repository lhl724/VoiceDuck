#pragma once
#include <stdbool.h>
typedef struct {
    double level, down, up;
} Envelope;
static inline Envelope makeCurve(double hz, bool muted) {
    return (Envelope){muted ? 0.0 : 1.0, 1.0 / (hz * 0.050), 1.0 / (hz * 0.090)};
}
static inline float advance(Envelope *e, bool muted) {
    double x = e->level + (muted ? -e->down : e->up);
    e->level = x = (x < 1e-10 ? 0 : (x > 1 - 1e-10 ? 1 : x));
    return (float)(x * x * (3.0 - 2.0 * x));
}
