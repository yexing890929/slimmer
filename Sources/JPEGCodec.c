#include "JPEGCodec.h"
#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include <jpeglib.h>

struct Error {
    struct jpeg_error_mgr base;
    jmp_buf jump;
};

struct Codec {
    struct jpeg_compress_struct encoder;
    struct jpeg_decompress_struct decoder;
    struct Error error;
    struct Error inputError;
    unsigned char *bytes;
    unsigned long count;
};

static void fail(j_common_ptr codec) {
    struct Error *error = (struct Error *)codec->err;
    longjmp(error->jump, 1);
}

static size_t finish(struct Codec *codec, uint8_t **output, int success) {
    jpeg_destroy_compress(&codec->encoder);
    jpeg_destroy_decompress(&codec->decoder);
    size_t count = success ? codec->count : 0;
    if (count) *output = codec->bytes;
    else free(codec->bytes);
    free(codec);
    return count;
}

static void configureOutput(struct Codec *codec) {
    jpeg_create_compress(&codec->encoder);
    jpeg_mem_dest(&codec->encoder, &codec->bytes, &codec->count);
}

size_t SlimmerOptimizeJPEG(const uint8_t *data, size_t length, uint8_t **output) {
    struct Codec *codec = calloc(1, sizeof(*codec));
    if (!codec) return 0;
    codec->encoder.err = jpeg_std_error(&codec->error.base);
    codec->decoder.err = jpeg_std_error(&codec->inputError.base);
    codec->error.base.error_exit = fail;
    codec->inputError.base.error_exit = fail;
    if (setjmp(codec->error.jump) || setjmp(codec->inputError.jump)) return finish(codec, output, 0);

    jpeg_create_decompress(&codec->decoder);
    jpeg_mem_src(&codec->decoder, data, length);
    for (int index = 0; index < 16; index++) jpeg_save_markers(&codec->decoder, JPEG_APP0 + index, 0xffff);
    jpeg_save_markers(&codec->decoder, JPEG_COM, 0xffff);
    jpeg_read_header(&codec->decoder, TRUE);
    jvirt_barray_ptr *coefficients = jpeg_read_coefficients(&codec->decoder);

    configureOutput(codec);
    jpeg_copy_critical_parameters(&codec->decoder, &codec->encoder);
    codec->encoder.write_JFIF_header = FALSE;
    codec->encoder.write_Adobe_marker = FALSE;
    codec->encoder.optimize_coding = TRUE;
    jpeg_simple_progression(&codec->encoder);
    jpeg_write_coefficients(&codec->encoder, coefficients);
    for (jpeg_saved_marker_ptr marker = codec->decoder.marker_list; marker; marker = marker->next)
        jpeg_write_marker(&codec->encoder, marker->marker, marker->data, marker->data_length);
    jpeg_finish_compress(&codec->encoder);
    jpeg_finish_decompress(&codec->decoder);
    return finish(codec, output, 1);
}

size_t SlimmerEncodeJPEG(const uint8_t *rgba, int width, int height, int quality,
                         int orientation, uint8_t **output) {
    struct Codec *codec = calloc(1, sizeof(*codec));
    if (!codec) return 0;
    codec->encoder.err = jpeg_std_error(&codec->error.base);
    codec->error.base.error_exit = fail;
    if (setjmp(codec->error.jump)) return finish(codec, output, 0);

    configureOutput(codec);
    codec->encoder.image_width = width;
    codec->encoder.image_height = height;
    codec->encoder.input_components = 3;
    codec->encoder.in_color_space = JCS_RGB;
    jpeg_set_defaults(&codec->encoder);
    jpeg_set_quality(&codec->encoder, quality, TRUE);
    codec->encoder.optimize_coding = TRUE;
    jpeg_simple_progression(&codec->encoder);
    jpeg_start_compress(&codec->encoder, TRUE);
    if (orientation > 1 && orientation <= 8) {
        // Exif with one little-endian TIFF IFD containing the orientation tag.
        const JOCTET exif[] = {'E','x','i','f',0,0,'I','I',42,0,8,0,0,0,1,0,
                               0x12,1,3,0,1,0,0,0,(JOCTET)orientation,0,0,0,0,0,0,0};
        jpeg_write_marker(&codec->encoder, JPEG_APP0 + 1, exif, sizeof(exif));
    }
    JSAMPARRAY row = (*codec->encoder.mem->alloc_sarray)((j_common_ptr)&codec->encoder,
                                                        JPOOL_IMAGE, width * 3, 1);
    while (codec->encoder.next_scanline < codec->encoder.image_height) {
        const uint8_t *pixel = rgba + (size_t)codec->encoder.next_scanline * width * 4;
        for (int x = 0; x < width; x++, pixel += 4) {
            row[0][3*x] = pixel[0];
            row[0][3*x+1] = pixel[1];
            row[0][3*x+2] = pixel[2];
        }
        jpeg_write_scanlines(&codec->encoder, row, 1);
    }
    jpeg_finish_compress(&codec->encoder);
    return finish(codec, output, 1);
}
