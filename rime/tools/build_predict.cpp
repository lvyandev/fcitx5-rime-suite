#include <cstdint>
#include <cstdlib>
#include <dlfcn.h>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <map>
#include <memory>
#include <string>
#include <vector>
#include "darts.h"

namespace rime {
class path : public std::filesystem::path {
  using fs_path = std::filesystem::path;
 public:
  path() : fs_path() {}
  explicit path(const std::string& s) : fs_path(s) {}
};
namespace predict {
struct RawEntry {
  std::string text;
  double weight;
};
using RawData = std::map<std::string, std::vector<RawEntry>>;
}  // namespace predict
}  // namespace rime

// Exact memory layout of rime::PredictDb : public rime::MappedFile
struct PredictDbBuf {
  void* vtable;                         // MappedFile vtable
  rime::path file_path;                 // std::filesystem::path
  size_t size;                          // size_t
  void* file_impl;                      // unique_ptr<MappedFileImpl>
  void* metadata;                       // predict::Metadata*
  std::unique_ptr<Darts::DoubleArray> key_trie;
  void* value_trie;                     // unique_ptr<StringTable>
};

int main(int argc, char* argv[]) {
  if (argc < 3) {
    std::cerr << "Usage: build_predict <input.tsv> <output.db>\n";
    return 1;
  }
  dlopen("/tmp/f5m_stub.dylib", RTLD_NOW | RTLD_GLOBAL);
  dlopen("/Library/Input Methods/Fcitx5.app/Contents/lib/libFcitx5Utils.2.dylib", RTLD_NOW | RTLD_GLOBAL);
  dlopen("/Library/Input Methods/Fcitx5.app/Contents/lib/libFcitx5Config.6.dylib", RTLD_NOW | RTLD_GLOBAL);
  dlopen("/Library/Input Methods/Fcitx5.app/Contents/lib/libFcitx5Core.7.dylib", RTLD_NOW | RTLD_GLOBAL);
  const char* home = std::getenv("HOME");
  std::string librime = std::getenv("LIBRIME_SO") ? std::getenv("LIBRIME_SO")
      : (std::string(home ? home : "") + "/Library/fcitx5/lib/fcitx5/librime.so");
  void* h = dlopen(librime.c_str(), RTLD_NOW | RTLD_GLOBAL);
  if (!h) {
    std::cerr << "dlopen librime.so failed: " << dlerror() << "\n";
    return 1;
  }

  using MappedCtorFn = void (*)(void*, const rime::path&);
  using BuildFn = bool (*)(void*, const rime::predict::RawData&);
  using SaveFn = bool (*)(void*);
  using CloseFn = void (*)(void*);

  auto mapped_ctor = reinterpret_cast<MappedCtorFn>(dlsym(h, "_ZN4rime10MappedFileC2ERKNS_4pathE"));
  auto build_fn = reinterpret_cast<BuildFn>(dlsym(h, "_ZN4rime9PredictDb5BuildERKNSt3__13mapINS1_12basic_stringIcNS1_11char_traitsIcEENS1_9allocatorIcEEEENS1_6vectorINS_7predict8RawEntryENS6_ISB_EEEENS1_4lessIS8_EENS6_INS1_4pairIKS8_SD_EEEEEE"));
  auto save_fn = reinterpret_cast<SaveFn>(dlsym(h, "_ZN4rime9PredictDb4SaveEv"));
  auto close_fn = reinterpret_cast<CloseFn>(dlsym(h, "_ZN4rime10MappedFile5CloseEv"));
  if (!mapped_ctor || !build_fn || !save_fn || !close_fn) {
    std::cerr << "dlsym failed!\n";
    return 1;
  }

  std::ifstream in(argv[1]);
  if (!in) {
    std::cerr << "Failed to open " << argv[1] << "\n";
    return 1;
  }
  rime::predict::RawData data;
  std::string line;
  size_t total = 0;
  while (std::getline(in, line)) {
    if (line.empty() || line[0] == '#') continue;
    size_t t1 = line.find('\t');
    if (t1 == std::string::npos) continue;
    size_t t2 = line.find('\t', t1 + 1);
    std::string key = line.substr(0, t1);
    std::string val = (t2 == std::string::npos) ? line.substr(t1 + 1) : line.substr(t1 + 1, t2 - t1 - 1);
    double w = 1.0;
    if (t2 != std::string::npos) {
      try { w = std::stod(line.substr(t2 + 1)); } catch (...) { w = 1.0; }
    }
    if (!key.empty() && !val.empty()) {
      data[key].push_back({val, w});
      ++total;
    }
  }
  std::cout << "Loaded keys=" << data.size() << " entries=" << total << "\n";

  // Allocate aligned zeroed buffer and construct MappedFile + key_trie in place
  alignas(PredictDbBuf) unsigned char raw_buf[sizeof(PredictDbBuf) + 64] = {0};
  auto* db = reinterpret_cast<PredictDbBuf*>(raw_buf);
  rime::path out_path(argv[2]);
  mapped_ctor(db, out_path);
  db->metadata = nullptr;
  new (&db->key_trie) std::unique_ptr<Darts::DoubleArray>(new Darts::DoubleArray());
  db->value_trie = nullptr;

  if (!build_fn(db, data)) {
    std::cerr << "PredictDb::Build failed!\n";
    return 1;
  }
  if (!save_fn(db)) {
    std::cerr << "PredictDb::Save failed!\n";
    return 1;
  }
  close_fn(db);
  std::cout << "SUCCESS: built native predict.db -> " << argv[2] << "\n";
  return 0;
}
