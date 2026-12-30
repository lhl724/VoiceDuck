#include "curve.h"
#include <assert.h>
#include <stdio.h>
#include <math.h>
int main(void) {
    int rates[] = {44100, 48000, 96000};
    for (int i = 0; i < 3; i++) {
        int hz = rates[i];
        Envelope e = makeCurve(hz, false);
        float p = 1;
        for (int n = 0; n < hz / 20; n++) {
            float v = advance(&e, true);
            assert(v <= p && v >= 0 && p - v < 0.001);
            p = v;
        }
        assert(p == 0);
        for (int n = 0; n < hz / 10; n++)
            assert(advance(&e, true) == 0);
        for (int n = 0; n < hz * 9 / 100; n++) {
            float v = advance(&e, false);
            assert(v >= p && v <= 1 && v - p < 0.001);
            p = v;
        }
        assert(p == 1);
        for (int n = 0; n < 100000; n++) {
            float v = advance(&e, n % 3431 < 1341);
            assert(v >= 0 && v <= 1 && fabs(v - p) < 0.001);
            p = v;
        }
        printf("%d Hz down=50ms up=90ms reversed without steps OK\n", hz);
    }
}
