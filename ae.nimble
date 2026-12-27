# Package
version = "0.0.0"
author = "WyattBlue"
description = "Effort free video editing!"
license = "Unlicense"
srcDir = "src"
bin = @["main=auto-editor"]

# Dependencies
requires "nim >= 2.2.2"

# Tasks
# Each is `package.nims`'s task of the same name: that file is run by Nim
# alone, where nimble first needs its package list from a server.
template passOn(name: untyped, description: string) =
  task name, description:
    exec "nim --hints:off " & astToStr(name) & " package.nims"

passOn test, "Run unit tests"
passOn lint, "Check repo rules and the 32-bit build"
passOn make, "Export the project"
passOn brewmake, "Build auto-editor with deps dynamically linked."
passOn cleanff, "Clean build files"
passOn downloaddeps, "Download and Extract Cxx Dependencies"
passOn makeff, "Build FFmpeg from source"
passOn makeffwin, "Build FFmpeg for Windows cross-compilation"
passOn makewin, "Cross-compile to Windows (requires llvm-mingw)"
passOn makeffwinarm, "Build FFmpeg for Windows ARM64 cross-compilation"
passOn makewinarm, "Cross-compile to Windows ARM64 (requires llvm-mingw)"
passOn makeffarmv7, "Build FFmpeg for Linux ARMv7 cross-compilation"
passOn makearmv7, "Cross-compile to Linux ARMv7 (requires arm-linux-gnueabihf toolchain)"
passOn makeffwasm, "Build FFmpeg for WebAssembly (requires emscripten)"
passOn makeffwasm64, "Build FFmpeg for WebAssembly 64-bit (requires emscripten)"
passOn makewasm, "Compile to wasm32 (requires emscripten, wabt)"
passOn makewasm64, "Compile to wasm64 (requires emscripten, wabt)"
