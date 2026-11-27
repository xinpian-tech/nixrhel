#include <dlfcn.h>
#include <gnu/libc-version.h>
#include <iostream>
#include <stdexcept>
#include <string>

int main() {
  if (std::string(gnu_get_libc_version()) != "2.28")
    return 1;

  void *library = dlopen("libz.so.1", RTLD_NOW);
  if (!library)
    return 2;
  auto version = reinterpret_cast<const char *(*)()>(dlsym(library, "zlibVersion"));
  if (!version || std::string(version()) != "1.2.11")
    return 3;
  dlclose(library);

  try {
    throw std::runtime_error("exception ABI");
  } catch (const std::exception &error) {
    if (std::string(error.what()) != "exception ABI")
      return 4;
  }

  void *nsl = dlopen("libnsl.so.2", RTLD_NOW);
  if (!nsl)
    return 5;
  dlclose(nsl);

#if defined(__x86_64__)
  void *zstd = dlopen("libzstd.so.1", RTLD_NOW);
  if (!zstd)
    return 6;
  auto zstdVersion = reinterpret_cast<unsigned (*)()>(dlsym(zstd, "ZSTD_versionNumber"));
  if (!zstdVersion || zstdVersion() != 10404)
    return 7;
  dlclose(zstd);
#endif

  std::cout << sizeof(void *) * 8 << "-bit runtime passed\n";
}
