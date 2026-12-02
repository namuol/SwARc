#pragma once
// The Win32 process on the x86 core's (x86/runtime.h): the game's PE
// image and its lifted DLLs, the PEB, each thread's TEB and static TLS,
// and what kernel32 keeps for the whole process.

#include <cstdint>
#include <functional>
#include <string>
#include <vector>

#include "win32/pe_image.h"
#include "x86/runtime.h"

namespace recomp {

namespace win32 {

// What the Win32 HLE needs to know about the game it runs. Filled in by
// the game's main() and passed to RunProcess.
struct GameConfig : recomp::GameConfig {
  // Where the game believes it is installed, e.g. "C:\Games\Game";
  // guest paths below it map onto the host game directory.
  std::string guest_dir;
  // The EXE's path relative to guest_dir (GetModuleFileName, command
  // line): its file name, or "Bin\\Game.exe" for games whose EXE is in a
  // subfolder of the install. Lifted DLLs are named the same way.
  std::string exe_name;

  // Registry values the retail installer would have written, seeded on
  // the first run (the registry file does not exist yet). Keys are full
  // paths with the root abbreviated: "HKLM\Software\...".
  struct RegistryString {
    std::string key, name, value;
  };
  std::vector<RegistryString> registry;

  // Optional: where the game keeps its own cursor and how it scales
  // pointer movement, for games that re-centre the pointer every frame
  // and move their cursor by the delta (user32 GetCursorPos keeps that
  // cursor under the host pointer). `userdata` is GWL_USERDATA of the
  // game's main window. Returns false if not available yet.
  bool (*game_cursor)(uint32_t userdata, int32_t* x, int32_t* y, float* kx,
                      float* ky) = nullptr;

  // How a game window that covers the whole screen the game sees (a
  // fullscreen window after a display mode change, DirectDraw exclusive
  // mode) is shown on the host. The frame keeps its aspect either way
  // (black bars where it differs from the screen's). <ID>_FULLSCREEN=
  // window|desktop|exclusive overrides it; automated runs (<ID>_BACKGROUND)
  // default to window.
  enum class Fullscreen {
    Window,     // a host window of the mode's size
    Desktop,    // borderless fullscreen at the desktop's resolution
    Exclusive,  // fullscreen in the host display mode closest to the game's
  };
  Fullscreen fullscreen = Fullscreen::Desktop;

  // Whether the player may resize a game's windowed host window and take
  // it fullscreen (the title bar's button on macOS). The game is not told:
  // its client area keeps its size and the frame is shown fitted into the
  // host window, as in fullscreen. For games that offer no fullscreen mode
  // of their own, or one that changes the display mode.
  bool player_resizable = false;

  // Whether presenting a GDI-drawn window waits for the display's refresh.
  // For games that pace their frames by time and present as soon as a frame
  // is ready (with a minimum frame time patched out): vsync then sets the
  // frame rate to the display's. <ID>_VSYNC=0|1 overrides it.
  bool vsync = false;

  // How GDI blits that enlarge onto a window are scaled (the GPU does it;
  // <ID>_GDI_SCALE=nearest|integer|sharp overrides it):
  // - Nearest: nearest-neighbour onto the rectangle the game asked for
  //   (pixels unevenly sized when the scale isn't a whole number).
  // - Integer: square pixels at the largest whole-number scale that fits
  //   that rectangle, centred in it, the rest black; the pointer is mapped
  //   back to the game's rectangle (SetPointerRemap).
  // - SharpBilinear: nearest-neighbour up to that whole-number scale, then
  //   bilinear filtering for the rest of the way: fills the rectangle with
  //   even, crisp pixels, only their edges blended.
  enum class GdiScale { Nearest, Integer, SharpBilinear };
  GdiScale gdi_scale = GdiScale::Nearest;

  // For games that create a level's shaders up front while it loads: when
  // a frame is presented with at least this many shader compiles still
  // pending (gfx::Device::PendingShaderCompiles), the present waits for
  // them. The loading screen then stays up while they compile, instead of
  // the level stalling on them one scene at a time; with the backend's
  // caches warm (later runs) the wait is short. 0: never wait. Games that
  // create many shaders they do not draw with soon are better off without.
  // <ID>_SHADER_BACKLOG_WAIT=n overrides it (0 turns it off).
  uint32_t shader_backlog_wait = 0;

  // Video memory DirectDraw reports, in MB. Games pick detail settings
  // from it; a game's best profile may need more than the default.
  uint32_t video_memory_mb = 64;

  // The display adapter DirectDraw identifies (GetDeviceIdentifier).
  // Games that pick a detail profile by the adapter's identity may need
  // a particular one; the default names no real hardware.
  struct Adapter {
    std::string driver = "recomp_ddraw.dll";
    std::string description = "SwARc DirectDraw";
    uint32_t vendor_id = 0, device_id = 0;
    // a.b.c.d as a << 48 | b << 32 | c << 16 | d.
    uint64_t driver_version = 0x0006000E000A0000;  // 6.14.10.0
  };
  Adapter adapter;

  // Dialogs are created but not drawn (games draw their own windows). A
  // dialog with no owner, such as a launcher's settings dialog shown
  // before the game's window exists, cannot be seen or reached by the
  // keyboard: with this set, each one presses its default button (the
  // DM_GETDEFID one, else IDOK) once it is initialised.
  bool ownerless_dialogs_take_default = false;

  // DLLs the game loads itself (LoadLibrary) whose code is lifted with
  // the EXE (recomp_lift --module), e.g. a game logic DLL. They
  // are read from guest_dir (the host game directory) by file name.
  struct LiftedDll {
    std::string name;   // file name, e.g. "game.dll"
    gaddr base = 0;     // the lifter's --base for it; 0 = preferred base
    // The host file to map, when it is not the game folder's `name`: a
    // runtime DLL taken from the redistributable the game ships (see
    // tools/vcredist.py), which the guest finds as if it were installed.
    std::string host_path;
  };
  std::vector<LiftedDll> lifted_dlls;
};

}  // namespace win32

// Fixed guest layout (see ARCHITECTURE.md). TEBs grow down from kTebTop
// to the thunk region's end (room for 3806 threads at a time).
inline constexpr uint32_t kPebVa = 0x7FFDF000;
inline constexpr uint32_t kTebTop = 0x7FFDE000;
inline constexpr uint32_t kTebStride = 0x1000;
inline constexpr uint32_t kTebLo = kThunkBase + kThunkRegionSize;

// x64 guests (ARCHITECTURE.md, "64-bit guests"): a 64 GiB arena with
// nothing below 4 GiB. From the top: the thunks (x86/layout.h), the
// pseudo module handles (win32/hle.h), the PEB, then TEBs growing down
// (two pages each: the x64 TEB is 0x1838 bytes); the allocator hands out
// the rest above 4 GiB.
inline constexpr gaddr kPebVa64 = 0xFFD000000;
inline constexpr gaddr kTebTop64 = kPebVa64;
inline constexpr uint32_t kTebStride64 = 0x2000;
inline constexpr gaddr kTebLo64 = kTebTop64 - 0x1000000;  // room for 2048

// A lifted DLL (win32::GameConfig::lifted_dlls). All of them are mapped at
// startup, so their address ranges stay free; LoadLibrary makes one
// visible and runs its DllMain.
struct Module {
  std::string name;  // lower case, e.g. "game.dll"
  std::string host_path;
  gaddr base = 0;    // where the lifter put it; 0 = preferred base
  PeImage img;
  int refs = 0;        // LoadLibrary count (under kernel32's loader lock)
  bool stale = false;  // has run since it was mapped: map afresh on load
  int tls_index = -1;  // its static TLS slot, -1: none
  bool static_import = false;  // the EXE imports from it: loaded before the EXE runs
  // Lifted DLLs it imports from (bound to their exports, MapModule):
  // loaded and initialised before it, released after it.
  std::vector<Module*> deps;
};

// The Win32 side of g_proc.
struct Win32Process {
  win32::GameConfig game;
  PeImage img;
  std::vector<Module> modules;  // fixed after startup
  std::string game_args; // appended to the guest command line
  gaddr process_heap = 0;
  gaddr cmdline_a = 0, cmdline_w = 0;
  gaddr environ_a = 0, environ_w = 0;
};

extern Win32Process* g_win32;

// The running game's configuration (valid once RunProcess has started).
const win32::GameConfig& Game();

// Thread t's TEB, which fs (32-bit) or gs (x64) finds.
inline gaddr Teb(const Thread* t) {
  return g_proc->x64 ? t->ctx.gs_base : t->ctx.fs_base;
}

// Runs f on the TEB of every guest thread that has one and has not
// finished, holding the lock that hands TEBs out and takes them back.
void ForEachTeb(const std::function<void(gaddr teb)>& f);

// The EXE's or a lifted DLL's image containing va, or null.
const PeImage* ImageAt(gaddr va);

// (Re)maps lifted DLL m from its file: fresh data, imports bound (to
// other lifted DLLs' exports where it imports from them, else the HLE).
void MapModule(Module& m);

// One reference on lifted DLL m (LoadLibrary, or a static import): the
// first maps it afresh if it has run before, attaches the lifted DLLs it
// imports from, then runs its DllMain(PROCESS_ATTACH). False (nothing
// held) if a DllMain failed. The caller holds the loader lock.
bool AttachModule(Ctx& c, Module& m);
// Drops one: the last runs DllMain(PROCESS_DETACH), then releases its
// dependencies.
void DetachModule(Ctx& c, Module& m);

// Sets up the process (arena, image, PEB, heaps, command line) and runs
// the guest entry point on a new guest thread. exe_path is the host file
// to load (it need not be in game_dir, e.g. an unpacked copy). Returns the
// exit code.
int RunProcess(const win32::GameConfig& game, const std::string& exe_path,
               const std::string& game_dir, const std::string& game_args = {});

}  // namespace recomp
