// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// Opens archives with our reader (sw/zephyr/drivers/archive.c) and prints what is in them, for check_archives.py. The
// sanitizers watch it.
//
//   archive <most bytes in a file> <file> ...

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iterator>
#include <memory>
#include <vector>

extern "C" {
#include "archive.h"
}

int main(int argc, char** argv) {
  const size_t most = argc > 1 ? static_cast<size_t>(std::atoll(argv[1])) : 0;
  for (int i = 2; i < argc; ++i) {
    std::ifstream in(argv[i], std::ios::binary);
    std::vector<uint8_t> bytes((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    // Exactly as long as the file, so that the sanitizer finds any access behind it
    std::unique_ptr<uint8_t[]> data(new uint8_t[bytes.size()]);
    std::copy(bytes.begin(), bytes.end(), data.get());
    std::unique_ptr<uint8_t[]> space(new uint8_t[most]);
    archive opened;
    archive_file file;
    std::printf("open %d\n", archive_open(&opened, data.get(), bytes.size(), space.get(), most));
    std::fflush(stdout);
    if (opened.data == data.get() && opened.left == 0 && opened.at == 0) continue;
    int more = 0;
    while ((more = archive_next(&opened, &file)) == 1) {
      const size_t size = file.size < most ? file.size : most;
      std::unique_ptr<uint8_t[]> to(new uint8_t[size]);
      const int ret = archive_extract(&file, to.get(), size);
      std::printf("file %d ", ret);
      for (const char* c = file.name; *c; ++c) std::printf("%02x", static_cast<unsigned char>(*c));
      uint32_t sum = 1, high = 0;  // Adler-32
      for (size_t n = 0; ret == 0 && n < size; ++n) {
        sum = (sum + to[n]) % 65521;
        high = (high + sum) % 65521;
      }
      std::printf(". %zu %08x\n", ret == 0 ? size : 0, high << 16 | sum);
    }
    std::printf("end %d\n", more);
  }
  return 0;
}
