// AI Chat Translator Apple bridge. Upstream decoder: AOSP PinyinIME, Apache-2.0.
#include "../include/aict_pinyin.h"
#include "../upstream-include/dicttrie.h"
#include "../upstream-include/matrixsearch.h"
#include "../upstream-include/ngram.h"
#include "../upstream-include/spellingtrie.h"
#include "../upstream-include/utf16char.h"
#include <algorithm>
#include <array>
#include <cstring>
#include <limits>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>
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

char letter_to_t9(char c) {
  if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
  switch (c) {
    case 'a': case 'b': case 'c': return '2';
    case 'd': case 'e': case 'f': return '3';
    case 'g': case 'h': case 'i': return '4';
    case 'j': case 'k': case 'l': return '5';
    case 'm': case 'n': case 'o': return '6';
    case 'p': case 'q': case 'r': case 's': return '7';
    case 't': case 'u': case 'v': return '8';
    case 'w': case 'x': case 'y': case 'z': return '9';
    default: return '\0';
  }
}

std::string to_lower_ascii(const char *s) {
  std::string out;
  if (!s) return out;
  for (size_t i = 0; s[i] != '\0'; ++i) {
    char c = s[i];
    if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
    out.push_back(c);
  }
  return out;
}

std::string pinyin_to_t9(const std::string &py) {
  std::string out;
  out.reserve(py.size());
  for (char c : py) {
    char d = letter_to_t9(c);
    if (!d) return {};
    out.push_back(d);
  }
  return out;
}

struct T9SplEntry {
  uint16 spl_id = 0;
  std::string spl;
  std::string t9;
  float best_psb = static_cast<float>(NGram::kMaxScore);
  LemmaIdType best_lemma = 0;
  bool is_half = false;
};

struct T9CandidateItem {
  std::vector<uint16_t> text;
  size_t consumed_digits = 0;
  std::string pinyin;
  float score = 0.0f;
};

struct T9SyllableItem {
  std::string text;
  size_t digit_len = 0;
  bool is_selected = false;
};

struct T9Table {
  bool built = false;
  std::unordered_map<std::string, std::vector<T9SplEntry>> full_by_t9;
  std::unordered_map<std::string, std::vector<T9SplEntry>> half_by_t9;
  std::unordered_map<std::string, std::vector<T9SplEntry>> prefix_by_t9;
  std::unordered_map<std::string, T9SplEntry> by_spelling;
  std::unordered_map<uint16, T9SplEntry> by_id;

  void ensure_built(DictTrie *dict_trie) {
    if (built || !dict_trie) return;
    SpellingTrie &spl_trie = SpellingTrie::get_instance();
    const size_t full_num = spl_trie.get_spelling_num();
    LmaPsbItem lpi_buf[64]{};

    for (size_t i = 0; i < full_num; ++i) {
      const uint16 id = static_cast<uint16>(kFullSplIdStart + i);
      std::string spl = to_lower_ascii(spl_trie.get_spelling_str(id));
      if (spl.empty()) continue;
      std::string t9 = pinyin_to_t9(spl);
      if (t9.empty()) continue;

      const size_t n = dict_trie->get_lpis(&id, 1, lpi_buf, 64);
      float best_psb = static_cast<float>(NGram::kMaxScore);
      LemmaIdType best_lemma = 0;
      for (size_t k = 0; k < n; ++k) {
        const float psb = static_cast<float>(lpi_buf[k].psb);
        if (psb < best_psb) {
          best_psb = psb;
          best_lemma = lpi_buf[k].id;
        }
      }
      if (best_lemma == 0) continue;

      T9SplEntry entry{id, spl, t9, best_psb, best_lemma, false};
      full_by_t9[t9].push_back(entry);
      by_spelling[spl] = entry;
      by_id[id] = entry;

      for (size_t plen = 1; plen < t9.size(); ++plen) {
        prefix_by_t9[t9.substr(0, plen)].push_back(entry);
      }
    }

    for (uint16 id = 1; id < kFullSplIdStart; ++id) {
      std::string spl = to_lower_ascii(spl_trie.get_spelling_str(id));
      if (spl.empty() || spl == "i" || spl == "u" || spl == "v") continue;
      if (by_spelling.find(spl) != by_spelling.end()) continue;
      std::string t9 = pinyin_to_t9(spl);
      if (t9.empty()) continue;

      const size_t n = dict_trie->get_lpis(&id, 1, lpi_buf, 32);
      float best_psb = static_cast<float>(NGram::kMaxScore);
      LemmaIdType best_lemma = 0;
      for (size_t k = 0; k < n; ++k) {
        const float psb = static_cast<float>(lpi_buf[k].psb);
        if (psb < best_psb) {
          best_psb = psb;
          best_lemma = lpi_buf[k].id;
        }
      }
      if (best_lemma == 0) continue;

      T9SplEntry entry{id, spl, t9, best_psb, best_lemma, true};
      half_by_t9[t9].push_back(entry);
      by_spelling[spl] = entry;
      by_id[id] = entry;
    }

    auto cmp = [](const T9SplEntry &a, const T9SplEntry &b) {
      if (a.best_psb != b.best_psb) return a.best_psb < b.best_psb;
      return a.spl < b.spl;
    };
    for (auto &kv : full_by_t9) std::sort(kv.second.begin(), kv.second.end(), cmp);
    for (auto &kv : half_by_t9) std::sort(kv.second.begin(), kv.second.end(), cmp);
    for (auto &kv : prefix_by_t9) {
      std::sort(kv.second.begin(), kv.second.end(), cmp);
      if (kv.second.size() > 8) kv.second.resize(8);
    }
    built = true;
  }
};

struct T9BeamNode {
  float score = 0.0f;
  float cum_edge_pen = 0.0f;
  int prev_idx = -1;
  uint16 spl_id = 0;
  uint8_t start_pos = 0;
  uint8_t end_pos = 0;
  bool is_half = false;
  bool is_completion = false;
  std::string spl_str;
  int word_prev_idx = -1;
  LemmaIdType word_lemma_id = 0;
  uint8_t word_spl_len = 0;
};

struct T9State {
  std::vector<T9CandidateItem> candidates;
  std::vector<T9SyllableItem> syllables;
  std::string best_pinyin;

  void reset() {
    candidates.clear();
    syllables.clear();
    best_pinyin.clear();
  }
};

T9Table &shared_t9_table() {
  static T9Table table;
  return table;
}

std::string utf16_key(const std::vector<uint16_t> &v) {
  std::string out(v.size() * 2, '\0');
  for (size_t i = 0; i < v.size(); ++i) {
    out[i * 2] = static_cast<char>(v[i] & 0xFF);
    out[i * 2 + 1] = static_cast<char>((v[i] >> 8) & 0xFF);
  }
  return out;
}

bool append_lemma_utf16(DictTrie *dict_trie, LemmaIdType id, std::vector<uint16_t> &out) {
  char16 buf[kMaxLemmaSize + 2]{};
  const uint16 len = dict_trie->get_lemma_str(id, buf, kMaxLemmaSize + 1);
  if (len == 0) return false;
  for (uint16 i = 0; i < len; ++i) out.push_back(static_cast<uint16_t>(buf[i]));
  return true;
}

std::string build_path_pinyin(const std::vector<T9BeamNode> &pool, int node_idx) {
  std::vector<std::string> parts;
  int cur = node_idx;
  while (cur > 0) {
    parts.push_back(pool[static_cast<size_t>(cur)].spl_str);
    cur = pool[static_cast<size_t>(cur)].prev_idx;
  }
  std::reverse(parts.begin(), parts.end());
  std::string joined;
  for (size_t i = 0; i < parts.size(); ++i) {
    if (i > 0) joined.push_back('\'');
    joined += parts[i];
  }
  return joined;
}

bool build_path_sentence(DictTrie *dict_trie, const std::vector<T9BeamNode> &pool,
                         int node_idx, std::vector<uint16_t> &out) {
  std::vector<LemmaIdType> lemmas;
  int cur = node_idx;
  while (cur > 0) {
    const T9BeamNode &node = pool[static_cast<size_t>(cur)];
    if (node.word_lemma_id == 0) return false;
    lemmas.push_back(node.word_lemma_id);
    cur = node.word_prev_idx;
  }
  if (lemmas.empty()) return false;
  std::reverse(lemmas.begin(), lemmas.end());
  out.clear();
  for (LemmaIdType id : lemmas) {
    if (!append_lemma_utf16(dict_trie, id, out)) return false;
  }
  return !out.empty();
}

void collect_path_spl_ids(const std::vector<T9BeamNode> &pool, int node_idx,
                          std::vector<uint16> &spl_ids) {
  spl_ids.clear();
  int cur = node_idx;
  while (cur > 0) {
    spl_ids.push_back(pool[static_cast<size_t>(cur)].spl_id);
    cur = pool[static_cast<size_t>(cur)].prev_idx;
  }
  std::reverse(spl_ids.begin(), spl_ids.end());
}

void run_t9_search(DictTrie *dict_trie, T9State &state,
                   const char *digits_in, size_t digits_len,
                   const char *locked_in, size_t locked_len) {
  state.reset();
  if (!dict_trie || !digits_in || digits_len == 0) return;

  T9Table &table = shared_t9_table();
  table.ensure_built(dict_trie);
  if (!table.built) return;

  static constexpr size_t kMaxT9Digits = 32;
  static constexpr size_t kBeamWidth = 28;
  static constexpr float kWordBoundaryPenalty = 450.0f;
  static constexpr float kHalfIdPenalty = 2600.0f;
  static constexpr float kCompletionPenalty = 1400.0f;

  // Step 1: Parse clean T9 digits and forced boundaries (' or 1).
  std::string digits;
  digits.reserve(std::min(digits_len, kMaxT9Digits));
  std::array<bool, kMaxT9Digits + 1> forced_boundary{};
  forced_boundary[0] = true;
  for (size_t i = 0; i < digits_len; ++i) {
    const char ch = digits_in[i];
    if (ch == '\'' || ch == '1') {
      if (!digits.empty() && digits.size() <= kMaxT9Digits) {
        forced_boundary[digits.size()] = true;
      }
    } else if (ch >= '2' && ch <= '9') {
      if (digits.size() < kMaxT9Digits) digits.push_back(ch);
    } else {
      return;
    }
  }
  const size_t N = digits.size();
  if (N == 0) return;
  forced_boundary[N] = true;

  auto crosses_boundary = [&](size_t start, size_t end) -> bool {
    for (size_t k = start + 1; k < end; ++k) {
      if (forced_boundary[k]) return true;
    }
    return false;
  };

  // Step 2: Parse optional locked prefix syllables.
  struct LockedSpl {
    T9SplEntry entry;
    size_t start = 0;
    size_t end = 0;
  };
  std::vector<LockedSpl> locked_spls;
  size_t locked_digits = 0;
  if (locked_in && locked_len > 0) {
    size_t i = 0;
    while (i < locked_len) {
      while (i < locked_len && (locked_in[i] == '\'' || locked_in[i] == ' ')) ++i;
      if (i >= locked_len) break;
      size_t j = i;
      while (j < locked_len && locked_in[j] != '\'' && locked_in[j] != ' ') ++j;
      std::string token = to_lower_ascii(std::string(locked_in + i, j - i).c_str());
      i = j;
      if (token.empty()) continue;
      auto it = table.by_spelling.find(token);
      if (it == table.by_spelling.end()) break;
      const T9SplEntry &entry = it->second;
      const size_t len = entry.t9.size();
      if (locked_digits + len > N) break;
      if (digits.compare(locked_digits, len, entry.t9) != 0) break;
      if (crosses_boundary(locked_digits, locked_digits + len)) break;
      locked_spls.push_back(LockedSpl{entry, locked_digits, locked_digits + len});
      locked_digits += len;
      forced_boundary[locked_digits] = true;
    }
  }

  // Step 3: Beam-Viterbi DP across digit positions [0..N].
  std::vector<T9BeamNode> pool;
  pool.reserve(512);
  T9BeamNode root{};
  pool.push_back(root);

  std::vector<std::vector<int>> beams(N + 1);
  beams[0].push_back(0);

  LmaPsbItem lpi_buf[32]{};

  auto extend_with_edge = [&](int parent_idx, const T9SplEntry &entry,
                              size_t start_pos, size_t end_pos,
                              bool is_completion,
                              std::vector<T9BeamNode> &next_candidates) {
    const T9BeamNode &parent = pool[static_cast<size_t>(parent_idx)];
    const float edge_pen = is_completion ? kCompletionPenalty
                                         : (entry.is_half ? kHalfIdPenalty : 0.0f);
    const float new_cum_edge_pen = parent.cum_edge_pen + edge_pen;

    // 1-syllable word option (cached O(1) lookup).
    float best_score = parent.score + entry.best_psb + kWordBoundaryPenalty + edge_pen;
    int best_word_prev = parent_idx;
    LemmaIdType best_lemma = entry.best_lemma;
    uint8_t best_word_len = 1;

    // 2..4-syllable word options via DictTrie::get_lpis.
    uint16 rev_spls[4]{};
    int ancestors[4]{};
    rev_spls[0] = entry.spl_id;
    ancestors[0] = parent_idx;

    int cur = parent_idx;
    size_t max_k = 1;
    for (size_t k = 2; k <= 4 && cur > 0; ++k) {
      const T9BeamNode &anc_node = pool[static_cast<size_t>(cur)];
      if (anc_node.is_completion) break;
      rev_spls[k - 1] = anc_node.spl_id;
      cur = anc_node.prev_idx;
      ancestors[k - 1] = cur;
      max_k = k;
    }

    for (size_t k = 2; k <= max_k; ++k) {
      uint16 spl_seq[4]{};
      for (size_t idx = 0; idx < k; ++idx) spl_seq[idx] = rev_spls[k - 1 - idx];
      const size_t lpi_num = dict_trie->get_lpis(spl_seq, static_cast<uint16>(k), lpi_buf, 16);
      if (lpi_num == 0) continue;
      float min_psb = static_cast<float>(NGram::kMaxScore) + 1.0f;
      LemmaIdType min_id = 0;
      for (size_t m = 0; m < lpi_num; ++m) {
        const float psb = static_cast<float>(lpi_buf[m].psb);
        if (psb < min_psb) {
          min_psb = psb;
          min_id = lpi_buf[m].id;
        }
      }
      if (min_id == 0) continue;
      const T9BeamNode &anc = pool[static_cast<size_t>(ancestors[k - 1])];
      const float span_edge_pen = new_cum_edge_pen - anc.cum_edge_pen;
      const float cand_score = anc.score + min_psb + kWordBoundaryPenalty + span_edge_pen;
      if (cand_score < best_score) {
        best_score = cand_score;
        best_word_prev = ancestors[k - 1];
        best_lemma = min_id;
        best_word_len = static_cast<uint8_t>(k);
      }
    }

    T9BeamNode node{};
    node.score = best_score;
    node.cum_edge_pen = new_cum_edge_pen;
    node.prev_idx = parent_idx;
    node.spl_id = entry.spl_id;
    node.start_pos = static_cast<uint8_t>(start_pos);
    node.end_pos = static_cast<uint8_t>(end_pos);
    node.is_half = entry.is_half;
    node.is_completion = is_completion;
    node.spl_str = entry.spl;
    node.word_prev_idx = best_word_prev;
    node.word_lemma_id = best_lemma;
    node.word_spl_len = best_word_len;
    next_candidates.push_back(std::move(node));
  };

  // Pre-build locked prefix path deterministically.
  size_t locked_idx = 0;
  std::vector<std::vector<T9BeamNode>> staged(N + 1);
  for (size_t pos = 0; pos < N; ++pos) {
    if (pos > 0 && !staged[pos].empty()) {
      auto &bucket = staged[pos];
      std::sort(bucket.begin(), bucket.end(), [](const T9BeamNode &a, const T9BeamNode &b) {
        return a.score < b.score;
      });
      // Recombine by trailing 3 spelling IDs.
      std::unordered_set<uint64_t> seen_tails;
      for (auto &cand : bucket) {
        uint64_t key = static_cast<uint64_t>(cand.spl_id);
        int p1 = cand.prev_idx;
        if (p1 > 0) {
          key |= static_cast<uint64_t>(pool[static_cast<size_t>(p1)].spl_id) << 16;
          int p2 = pool[static_cast<size_t>(p1)].prev_idx;
          if (p2 > 0) {
            key |= static_cast<uint64_t>(pool[static_cast<size_t>(p2)].spl_id) << 32;
          }
        }
        if (!seen_tails.insert(key).second) continue;
        const int idx = static_cast<int>(pool.size());
        pool.push_back(std::move(cand));
        beams[pos].push_back(idx);
        if (beams[pos].size() >= kBeamWidth) break;
      }
      bucket.clear();
    }

    if (beams[pos].empty()) continue;

    if (pos < locked_digits) {
      if (locked_idx < locked_spls.size() && locked_spls[locked_idx].start == pos) {
        const LockedSpl &ls = locked_spls[locked_idx];
        for (int parent_idx : beams[pos]) {
          extend_with_edge(parent_idx, ls.entry, ls.start, ls.end, false, staged[ls.end]);
        }
        ++locked_idx;
      }
      continue;
    }

    const size_t max_len = std::min<size_t>(6, N - pos);
    for (size_t len = 1; len <= max_len; ++len) {
      const size_t next_pos = pos + len;
      if (crosses_boundary(pos, next_pos)) break;
      const std::string sub = digits.substr(pos, len);

      bool has_exact_full = false;
      auto fit = table.full_by_t9.find(sub);
      if (fit != table.full_by_t9.end()) {
        has_exact_full = true;
        const size_t limit = std::min<size_t>(fit->second.size(), 10);
        for (int parent_idx : beams[pos]) {
          for (size_t e = 0; e < limit; ++e) {
            extend_with_edge(parent_idx, fit->second[e], pos, next_pos, false, staged[next_pos]);
          }
        }
      }

      if (len <= 2) {
        auto hit = table.half_by_t9.find(sub);
        if (hit != table.half_by_t9.end()) {
          for (int parent_idx : beams[pos]) {
            for (const auto &entry : hit->second) {
              extend_with_edge(parent_idx, entry, pos, next_pos, false, staged[next_pos]);
            }
          }
        }
      }

      if (next_pos == N && (!has_exact_full || len >= 2)) {
        auto pit = table.prefix_by_t9.find(sub);
        if (pit != table.prefix_by_t9.end()) {
          const size_t limit = std::min<size_t>(pit->second.size(), has_exact_full ? 2 : 4);
          for (int parent_idx : beams[pos]) {
            for (size_t e = 0; e < limit; ++e) {
              extend_with_edge(parent_idx, pit->second[e], pos, next_pos, true, staged[next_pos]);
            }
          }
        }
      }
    }
  }

  // Finalize beam at N.
  if (!staged[N].empty()) {
    auto &bucket = staged[N];
    std::sort(bucket.begin(), bucket.end(), [](const T9BeamNode &a, const T9BeamNode &b) {
      return a.score < b.score;
    });
    std::unordered_set<std::string> seen_full_pinyin;
    for (auto &cand : bucket) {
      const int idx = static_cast<int>(pool.size());
      pool.push_back(std::move(cand));
      const std::string py = build_path_pinyin(pool, idx);
      if (!seen_full_pinyin.insert(py).second) {
        pool.pop_back();
        continue;
      }
      beams[N].push_back(idx);
      if (beams[N].size() >= kBeamWidth) break;
    }
    bucket.clear();
  }

  // Step 4: Determine best decoded pinyin string.
  size_t furthest = N;
  while (furthest > 0 && beams[furthest].empty()) --furthest;
  if (furthest > 0) {
    state.best_pinyin = build_path_pinyin(pool, beams[furthest][0]);
    if (furthest < N) {
      if (!state.best_pinyin.empty()) state.best_pinyin.push_back('\'');
      state.best_pinyin += digits.substr(furthest);
    }
  } else {
    state.best_pinyin = digits;
  }

  // Step 5: Emit ranked candidates (full-length sentences & exact lemmas, then prefix words, then single chars).
  std::unordered_set<std::string> emitted_text;
  auto push_candidate = [&](const std::vector<uint16_t> &text, size_t consumed,
                            const std::string &py, float score) {
    if (text.empty() || state.candidates.size() >= 160) return;
    if (!emitted_text.insert(utf16_key(text)).second) return;
    state.candidates.push_back(T9CandidateItem{text, consumed, py, score});
  };

  LmaPsbItem homo_buf[96]{};
  std::vector<uint16> path_spls;

  // 5a. Full-length candidates from beams[N].
  if (!beams[N].empty()) {
    // Emit top full sentence candidates first.
    const size_t top_sentences = std::min<size_t>(beams[N].size(), 8);
    for (size_t bi = 0; bi < top_sentences; ++bi) {
      const int idx = beams[N][bi];
      const T9BeamNode &node = pool[static_cast<size_t>(idx)];
      const std::string py = build_path_pinyin(pool, idx);
      std::vector<uint16_t> text;
      if (build_path_sentence(dict_trie, pool, idx, text)) {
        push_candidate(text, N, py, node.score);
      }
    }

    // Expand homophones for single-lemma full matches (1..4 syllables covering all N digits).
    const size_t expand_beams = std::min<size_t>(beams[N].size(), 12);
    for (size_t bi = 0; bi < expand_beams; ++bi) {
      const int idx = beams[N][bi];
      const T9BeamNode &node = pool[static_cast<size_t>(idx)];
      collect_path_spl_ids(pool, idx, path_spls);
      if (path_spls.empty() || path_spls.size() > 4) continue;
      const size_t n_homo = dict_trie->get_lpis(path_spls.data(),
                                                static_cast<uint16>(path_spls.size()),
                                                homo_buf, 64);
      if (n_homo == 0) continue;
      std::sort(homo_buf, homo_buf + n_homo, [](const LmaPsbItem &a, const LmaPsbItem &b) {
        return a.psb < b.psb;
      });
      const std::string py = build_path_pinyin(pool, idx);
      const size_t limit = bi == 0 ? std::min<size_t>(n_homo, 36) : std::min<size_t>(n_homo, 12);
      for (size_t h = 0; h < limit; ++h) {
        std::vector<uint16_t> text;
        if (append_lemma_utf16(dict_trie, homo_buf[h].id, text)) {
          push_candidate(text, N, py, node.score + static_cast<float>(homo_buf[h].psb) * 0.01f);
        }
      }
    }
  }

  // 5b. Prefix multi-char & single-char candidates consuming pos < N digits.
  if (N > 1) {
    for (size_t pos = N - 1; pos >= 1; --pos) {
      if (beams[pos].empty()) continue;
      const size_t take = std::min<size_t>(beams[pos].size(), pos <= 6 ? 4 : 2);
      for (size_t bi = 0; bi < take; ++bi) {
        const int idx = beams[pos][bi];
        const T9BeamNode &node = pool[static_cast<size_t>(idx)];
        if (node.word_prev_idx != 0) continue;  // Single-word prefix match only.
        collect_path_spl_ids(pool, idx, path_spls);
        if (path_spls.empty() || path_spls.size() > 4) continue;
        const size_t n_homo = dict_trie->get_lpis(path_spls.data(),
                                                  static_cast<uint16>(path_spls.size()),
                                                  homo_buf, 48);
        if (n_homo == 0) continue;
        std::sort(homo_buf, homo_buf + n_homo, [](const LmaPsbItem &a, const LmaPsbItem &b) {
          return a.psb < b.psb;
        });
        const std::string py = build_path_pinyin(pool, idx);
        const size_t limit = (path_spls.size() == 1 && bi == 0)
            ? std::min<size_t>(n_homo, 24)
            : std::min<size_t>(n_homo, 6);
        for (size_t h = 0; h < limit; ++h) {
          std::vector<uint16_t> text;
          if (append_lemma_utf16(dict_trie, homo_buf[h].id, text)) {
            push_candidate(text, pos, py, node.score + static_cast<float>(homo_buf[h].psb) * 0.01f);
          }
        }
      }
    }
  }

  // Step 6: Build left-column vertical syllable list for the active syllable slot.
  size_t active_start = locked_digits;
  std::string selected_locked_spl;
  if (locked_digits == N && !locked_spls.empty()) {
    active_start = locked_spls.back().start;
    selected_locked_spl = locked_spls.back().entry.spl;
  }

  // Record best full-beam score for each syllable starting at active_start.
  std::unordered_map<std::string, float> beam_rank;
  auto record_leading = [&](int node_idx, float score) {
    int cur = node_idx;
    while (cur > 0) {
      const T9BeamNode &n = pool[static_cast<size_t>(cur)];
      if (n.start_pos == active_start && !n.is_completion) {
        auto it = beam_rank.find(n.spl_str);
        if (it == beam_rank.end() || score < it->second) beam_rank[n.spl_str] = score;
        break;
      }
      cur = n.prev_idx;
    }
  };
  for (int idx : beams[N]) record_leading(idx, pool[static_cast<size_t>(idx)].score);
  if (beam_rank.empty() && furthest > active_start) {
    for (int idx : beams[furthest]) record_leading(idx, pool[static_cast<size_t>(idx)].score);
  }

  struct RankedSyllable {
    std::string text;
    size_t digit_len = 0;
    bool is_selected = false;
    bool is_full = true;
    bool in_beam = false;
    float beam_score = std::numeric_limits<float>::max();
    float prior_psb = static_cast<float>(NGram::kMaxScore);
  };
  std::vector<RankedSyllable> syl_candidates;
  std::unordered_set<std::string> seen_syl;

  const size_t max_syl_len = std::min<size_t>(6, N - active_start);
  for (size_t len = max_syl_len; len >= 1; --len) {
    if (crosses_boundary(active_start, active_start + len)) continue;
    const std::string sub = digits.substr(active_start, len);
    auto fit = table.full_by_t9.find(sub);
    if (fit != table.full_by_t9.end()) {
      for (const auto &entry : fit->second) {
        if (!seen_syl.insert(entry.spl).second) continue;
        auto bit = beam_rank.find(entry.spl);
        syl_candidates.push_back(RankedSyllable{
            entry.spl, len, entry.spl == selected_locked_spl, true,
            bit != beam_rank.end(),
            bit != beam_rank.end() ? bit->second : std::numeric_limits<float>::max(),
            entry.best_psb});
      }
    }
    if (len <= 2) {
      auto hit = table.half_by_t9.find(sub);
      if (hit != table.half_by_t9.end()) {
        for (const auto &entry : hit->second) {
          if (!seen_syl.insert(entry.spl).second) continue;
          auto bit = beam_rank.find(entry.spl);
          syl_candidates.push_back(RankedSyllable{
              entry.spl, len, entry.spl == selected_locked_spl, false,
              bit != beam_rank.end(),
              bit != beam_rank.end() ? bit->second : std::numeric_limits<float>::max(),
              entry.best_psb});
        }
      }
    }
  }

  std::sort(syl_candidates.begin(), syl_candidates.end(),
            [](const RankedSyllable &a, const RankedSyllable &b) {
              if (a.is_selected != b.is_selected) return a.is_selected;
              if (a.is_full != b.is_full) return a.is_full;
              if (a.in_beam != b.in_beam) return a.in_beam;
              if (a.in_beam && a.beam_score != b.beam_score) return a.beam_score < b.beam_score;
              if (a.digit_len != b.digit_len) return a.digit_len > b.digit_len;
              if (a.prior_psb != b.prior_psb) return a.prior_psb < b.prior_psb;
              return a.text < b.text;
            });

  for (const auto &item : syl_candidates) {
    state.syllables.push_back(T9SyllableItem{item.text, item.digit_len, item.is_selected});
  }
}

struct Engine {
  MatrixSearch decoder;
  char16 predictions[500][kMaxPredictSize + 1]{};
  size_t prediction_count = 0;
  T9State t9;
};
Engine *get(void *p) { return static_cast<Engine *>(p); }
size_t copy16(const char16 *input, uint16_t *output, size_t capacity) {
  if (!input || !output || capacity < 2) return 0;
  const size_t length = utf16_strlen(input);
  if (length >= capacity) return 0;
  std::copy(input, input + length, output); output[length] = 0; return length;
}
size_t copy_ascii(const std::string &input, char *output, size_t capacity) {
  if (!output || capacity < 2 || input.size() >= capacity) return 0;
  std::memcpy(output, input.data(), input.size());
  output[input.size()] = '\0';
  return input.size();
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
extern "C" void aict_py_reset(void *p) {
  std::lock_guard<std::recursive_mutex> guard(lock);
  if (p) {
    get(p)->decoder.reset_search();
    get(p)->t9.reset();
  }
}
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
extern "C" size_t aict_py_t9_search(void *p, const char *digits, size_t digits_len,
                                    const char *locked_pinyin, size_t locked_len) {
  std::lock_guard<std::recursive_mutex> guard(lock);
  if (!p || !digits || digits_len == 0 || digits_len > 63) return 0;
  auto e = get(p);
  run_t9_search(e->decoder.get_dict_trie(), e->t9, digits, digits_len, locked_pinyin, locked_len);
  return e->t9.candidates.size();
}
extern "C" size_t aict_py_t9_candidate_count(void *p) {
  std::lock_guard<std::recursive_mutex> guard(lock);
  return p ? get(p)->t9.candidates.size() : 0;
}
extern "C" size_t aict_py_t9_candidate(void *p, size_t index, uint16_t *output, size_t capacity,
                                       size_t *consumed_digits, char *pinyin_out, size_t pinyin_cap) {
  std::lock_guard<std::recursive_mutex> guard(lock);
  if (!p || !output || capacity < 2) return 0;
  const auto &cands = get(p)->t9.candidates;
  if (index >= cands.size()) return 0;
  const auto &item = cands[index];
  if (item.text.size() >= capacity) return 0;
  std::copy(item.text.begin(), item.text.end(), output);
  output[item.text.size()] = 0;
  if (consumed_digits) *consumed_digits = item.consumed_digits;
  if (pinyin_out && pinyin_cap > 0) {
    pinyin_out[0] = '\0';
    copy_ascii(item.pinyin, pinyin_out, pinyin_cap);
  }
  return item.text.size();
}
extern "C" size_t aict_py_t9_syllable_count(void *p) {
  std::lock_guard<std::recursive_mutex> guard(lock);
  return p ? get(p)->t9.syllables.size() : 0;
}
extern "C" size_t aict_py_t9_syllable(void *p, size_t index, char *output, size_t capacity,
                                      size_t *digit_len, int *is_selected) {
  std::lock_guard<std::recursive_mutex> guard(lock);
  if (!p || !output || capacity < 2) return 0;
  const auto &syls = get(p)->t9.syllables;
  if (index >= syls.size()) return 0;
  const auto &item = syls[index];
  if (digit_len) *digit_len = item.digit_len;
  if (is_selected) *is_selected = item.is_selected ? 1 : 0;
  return copy_ascii(item.text, output, capacity);
}
extern "C" size_t aict_py_t9_best_pinyin(void *p, char *output, size_t capacity) {
  std::lock_guard<std::recursive_mutex> guard(lock);
  if (!p || !output || capacity < 2) return 0;
  return copy_ascii(get(p)->t9.best_pinyin, output, capacity);
}
extern "C" void aict_py_t9_reset(void *p) {
  std::lock_guard<std::recursive_mutex> guard(lock);
  if (p) get(p)->t9.reset();
}
