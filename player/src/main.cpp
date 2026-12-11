/**
 * @file player/src/main.cpp
 * @brief Entry point for the zero-Qt native SideLantern player subprocess (`sidelantern-player`).
 */
#include "ipc.h"
#include "player_app.h"

#include <iostream>
#include <string>

/**
 * @brief Print CLI usage information to stderr.
 *
 * @param program Executable name (`argv[0]`).
 */
static void print_usage(const char *program) {
  std::cerr << "Usage: " << program << " --ipc-stdio\n"
            << "Reads NDJSON control commands from stdin and writes NDJSON events to stdout.\n";
}

/**
 * @brief Process entry point enforcing `--ipc-stdio` mode so secrets are never passed via argv.
 *
 * @param argc Argument count.
 * @param argv Argument vector.
 * @return Exit status (`0` on clean exit, non-zero on error).
 */
int main(int argc, char **argv) {
  bool ipc_stdio = false;
  for (int i = 1; i < argc; ++i) {
    const std::string arg = argv[i];
    if (arg == "--ipc-stdio") {
      ipc_stdio = true;
    } else if (arg == "-h" || arg == "--help") {
      print_usage(argv[0]);
      return 0;
    } else {
      sidelantern::player::IpcEmitter emitter(std::cout);
      emitter.emit_error("INVALID_ARGS", "Unsupported CLI argument: " + arg);
      return 2;
    }
  }

  if (!ipc_stdio) {
    print_usage(argv[0]);
    return 2;
  }

  sidelantern::player::PlayerApp app(std::cin, std::cout);
  return app.run();
}
