// AI Chat Translator Apple bridge. Upstream decoder: AOSP PinyinIME, Apache-2.0.
#include "../include/aict_pinyin.h"
#include "../upstream-include/matrixsearch.h"
#include "../upstream-include/utf16char.h"
#include <cstring>
#include <mutex>
#include <memory>
#include <algorithm>
using namespace ime_pinyin;
#if defined(___BUILD_MODEL___) || defined(___DEBUG_PERF___)
#error "Model building and input-related performance logging are not supported in the keyboard runtime."
#endif
static_assert(!kPrintDebug0 && !kPrintDebug1 && !kPrintDebug2,
              "Input-related upstream debug logging must stay disabled in the keyboard runtime.");
static_assert(sizeof(uint16) == 2 && sizeof(uint32) == 4,
              "Original dictionary field widths must remain unchanged on Apple LP64.");
namespace {
std::recursive_mutex lock;
struct Engine {
  MatrixSearch decoder;
  char16 predictions[500][kMaxPredictSize + 1]{};
  size_t prediction_count = 0;
};
Engine *get(void *p) { return static_cast<Engine *>(p); }
size_t copy16(const char16 *input, uint16_t *output, size_t capacity) {
  if (!input || !output || capacity < 2) return 0;
  const size_t length = utf16_strlen(input);
  if (length >= capacity) return 0;
  std::copy(input, input + length, output); output[length] = 0; return length;
}
}
extern "C" void *aict_py_open(const char *path) {
  std::lock_guard<std::recursive_mutex> guard(lock);
  if (!path) return nullptr;
  auto engine = std::unique_ptr<Engine>(new Engine());
  // NULL user path deliberately disables the user dictionary and persistent learning.
  if (!engine->decoder.init(path, nullptr)) return nullptr;
  engine->decoder.set_max_lens(63, 32);
  return engine.release();
}
extern "C" void aict_py_close(void *p) { std::lock_guard<std::recursive_mutex> guard(lock); delete get(p); }
extern "C" void aict_py_reset(void *p) { std::lock_guard<std::recursive_mutex> guard(lock); if (p) get(p)->decoder.reset_search(); }
extern "C" size_t aict_py_search(void *p, const char *s, size_t n) {
  std::lock_guard<std::recursive_mutex> guard(lock);
  if (!p || !s || n > 63 || std::strlen(s) != n) return 0;
  for (size_t i = 0; i < n; ++i) if ((s[i] < 'a' || s[i] > 'z') && s[i] != '\'') return 0;
  get(p)->decoder.search(s, n); return get(p)->decoder.get_candidate_num();
}
extern "C" size_t aict_py_candidate_count(void *p) { std::lock_guard<std::recursive_mutex> guard(lock); return p ? get(p)->decoder.get_candidate_num() : 0; }
extern "C" size_t aict_py_candidate(void *p, size_t n, uint16_t *out, size_t cap) {
  std::lock_guard<std::recursive_mutex> guard(lock);
  if (!p || n >= get(p)->decoder.get_candidate_num()) return 0;
  char16 text[128]{}; return copy16(get(p)->decoder.get_candidate(n, text, 128), out, cap);
}
extern "C" size_t aict_py_choose(void *p, size_t n) {
  std::lock_guard<std::recursive_mutex> guard(lock);
  if (!p || n >= get(p)->decoder.get_candidate_num()) return 0;
  return get(p)->decoder.choose(n);
}
extern "C" size_t aict_py_cancel_choice(void *p) { std::lock_guard<std::recursive_mutex> guard(lock); return p ? get(p)->decoder.cancel_last_choice() : 0; }
extern "C" size_t aict_py_fixed_length(void *p) { std::lock_guard<std::recursive_mutex> guard(lock); return p ? get(p)->decoder.get_fixedlen() : 0; }
extern "C" size_t aict_py_spelling_count(void *p) {
  std::lock_guard<std::recursive_mutex> guard(lock); const uint16 *starts = nullptr;
  return p ? get(p)->decoder.get_spl_start(starts) : 0;
}
extern "C" size_t aict_py_decoded_length(void *p) {
  std::lock_guard<std::recursive_mutex> guard(lock); size_t decoded = 0;
  if (p) get(p)->decoder.get_pystr(&decoded); return decoded;
}
extern "C" size_t aict_py_input(void *p, char *out, size_t cap) {
  std::lock_guard<std::recursive_mutex> guard(lock); size_t decoded = 0;
  const char *text = p ? get(p)->decoder.get_pystr(&decoded) : nullptr;
  if (!text || !out || std::strlen(text) >= cap) return 0;
  const size_t length = std::strlen(text); std::memcpy(out, text, length + 1); return length;
}
extern "C" size_t aict_py_backspace(void *p) {
  std::lock_guard<std::recursive_mutex> guard(lock);
  if (!p) return 0;
  size_t decoded = 0; const char *py = get(p)->decoder.get_pystr(&decoded);
  if (!py || !*py) return 0;
  size_t length = std::strlen(py); const uint16 *starts = nullptr;
  size_t spellings = get(p)->decoder.get_spl_start(starts), fixed = get(p)->decoder.get_fixedlen();
  if (fixed && fixed <= spellings && starts && starts[fixed] >= length) get(p)->decoder.cancel_last_choice();
  get(p)->decoder.delsearch(length - 1, false, true);
  return get(p)->decoder.get_candidate_num();
}
extern "C" size_t aict_py_predict(void *p, const uint16_t *history, size_t length) {
  std::lock_guard<std::recursive_mutex> guard(lock);
  if (!p || !history) return 0;
  char16 text[kMaxPredictSize + 1]{};
  const size_t n = std::min(length, kMaxPredictSize);
  std::copy(history + length - n, history + length, text);
  auto e = get(p); e->prediction_count = e->decoder.get_predicts(text, e->predictions, 500);
  return e->prediction_count;
}
extern "C" size_t aict_py_prediction(void *p, size_t n, uint16_t *out, size_t cap) {
  std::lock_guard<std::recursive_mutex> guard(lock);
  return p && n < get(p)->prediction_count ? copy16(get(p)->predictions[n], out, cap) : 0;
}
