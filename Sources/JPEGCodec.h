#include <stddef.h>
#include <stdint.h>

size_t SlimmerEncodeJPEG(const uint8_t *rgba, int width, int height, int quality,
                         int orientation, uint8_t **output);
size_t SlimmerOptimizeJPEG(const uint8_t *data, size_t length, uint8_t **output);
