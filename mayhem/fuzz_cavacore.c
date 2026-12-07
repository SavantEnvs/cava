/*
 * libFuzzer harness for cavacore (cavacore.h): cava_init() + cava_execute() + cava_destroy().
 *
 * Input layout (little-endian):
 *   int16  number_of_bars
 *   uint32 rate                (taken modulo 1,000,000 to keep FFT sizes bounded)
 *   uint8  channels
 *   uint8  autosens
 *   uint8  noise_reduction     (/255.0)
 *   int32  low_cut_off
 *   int32  high_cut_off
 *   uint8  scaling_mode
 *   uint16 chunk               (samples per cava_execute call)
 *   rest   int16 PCM samples, interleaved, fed to cava_execute in chunks
 *
 * A short input is read as if padded with zero bytes.
 *
 * All parameter validation is left to cava_init itself (it returns status -1 on bad
 * parameters). The harness only honours cava_execute's documented contract:
 * new_samples <= plan->input_buffer_size and cava_out sized number_of_bars * channels.
 */
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "cavacore.h"

static uint32_t rd(const uint8_t **p, size_t *n, size_t w) {
    uint32_t v = 0;
    for (size_t i = 0; i < w; i++) {
        uint8_t b = 0;
        if (*n) {
            b = **p;
            (*p)++;
            (*n)--;
        }
        v |= (uint32_t)b << (8 * i);
    }
    return v;
}

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
    const uint8_t *p = data;
    size_t n = size;
    /* no minimum size: rd() reads missing header bytes as zero, so every input decodes */

    int bars = (int16_t)rd(&p, &n, 2);
    unsigned int rate = rd(&p, &n, 4) % 1000000u;
    int channels = (int)rd(&p, &n, 1);
    int autosens = (int)(rd(&p, &n, 1) & 1);
    double noise_reduction = rd(&p, &n, 1) / 255.0;
    int low = (int32_t)rd(&p, &n, 4);
    int high = (int32_t)rd(&p, &n, 4);
    int scaling = (int)rd(&p, &n, 1);
    int chunk = (int)rd(&p, &n, 2);

    struct cava_plan *plan =
        cava_init(bars, rate, channels, autosens, noise_reduction, low, high, scaling);
    if (plan->status != 0) {
        /* cava_init returns before allocating anything when it rejects parameters */
        free(plan);
        return 0;
    }

    size_t nsamples = n / 2;
    double *in = calloc(nsamples ? nsamples : 1, sizeof(double));
    for (size_t i = 0; i < nsamples; i++)
        in[i] = (double)(int16_t)(p[2 * i] | (p[2 * i + 1] << 8));
    double *out = calloc((size_t)plan->number_of_bars * plan->audio_channels, sizeof(double));

    if (chunk < 1)
        chunk = 1;
    if (chunk > plan->input_buffer_size)
        chunk = plan->input_buffer_size;

    size_t off = 0;
    int iters = 0;
    do {
        int ns = (int)((nsamples - off) < (size_t)chunk ? (nsamples - off) : (size_t)chunk);
        cava_execute(in + off, ns, out, plan);
        off += ns;
        iters++;
    } while (off < nsamples && iters < 256);
    /* a few silent frames drive the gravity/fall-off and autosens paths */
    cava_execute(in, 0, out, plan);
    cava_execute(in, 0, out, plan);

    cava_destroy(plan);
    free(plan);
    free(in);
    free(out);
    return 0;
}
