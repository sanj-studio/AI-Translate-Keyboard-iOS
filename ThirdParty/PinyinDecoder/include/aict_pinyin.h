#ifndef AICT_PINYIN_H
#define AICT_PINYIN_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
void *aict_py_open(const char *dictionary_path);
void aict_py_close(void *engine);
void aict_py_reset(void *engine);
size_t aict_py_search(void *engine, const char *pinyin, size_t length);
size_t aict_py_candidate_count(void *engine);
size_t aict_py_candidate(void *engine, size_t index, uint16_t *output, size_t capacity);
size_t aict_py_choose(void *engine, size_t index);
size_t aict_py_cancel_choice(void *engine);
size_t aict_py_fixed_length(void *engine);
size_t aict_py_spelling_count(void *engine);
size_t aict_py_decoded_length(void *engine);
size_t aict_py_input(void *engine, char *output, size_t capacity);
size_t aict_py_backspace(void *engine);
size_t aict_py_predict(void *engine, const uint16_t *history, size_t length);
size_t aict_py_prediction(void *engine, size_t index, uint16_t *output, size_t capacity);
size_t aict_py_t9_search(void *engine, const char *digits, size_t digits_len,
                         const char *locked_pinyin, size_t locked_len);
size_t aict_py_t9_candidate_count(void *engine);
size_t aict_py_t9_candidate(void *engine, size_t index, uint16_t *output, size_t capacity,
                            size_t *consumed_digits, char *pinyin_out, size_t pinyin_cap);
size_t aict_py_t9_syllable_count(void *engine);
size_t aict_py_t9_syllable(void *engine, size_t index, char *output, size_t capacity,
                           size_t *digit_len, int *is_selected);
size_t aict_py_t9_best_pinyin(void *engine, char *output, size_t capacity);
void aict_py_t9_reset(void *engine);
#ifdef __cplusplus
}
#endif
#endif
