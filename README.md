# EVERDUSK

A small planet renderer written in Odin. It flies a camera around Earth (the UK/London area) using SDL3_GPU. Version 0.1.0 by SOBMAN.

<img width="1138" height="678" alt="everdusk" src="https://github.com/user-attachments/assets/7fc03078-c620-499c-a1ac-be35fff77168" />

## What it is

EVERDUSK is an early-stage planet rendering tech demo. The goal is to render a whole planet surface — starting with Earth, focused on the UK and London — and let you fly around it in real time. It's not a finished game; it's groundwork for planet-scale rendering and free-flight exploration.

## What it does

- Renders Earth with satellite textures of the UK, Greater London, Islington, and St George's surface
- Free-flight camera controlled with WASD and mouse-look
- Wireframe toggle (press M) and an ImGui debug UI
- Plays background music (`astroneer-main-menu.mp3`) through SDL3_mixer
- Runs on Vulkan, Direct3D12, or Metal via SDL3_GPU, depending on your platform
- Compiles Slang shaders into SPIR-V, DXIL, and MSL for the active GPU driver

## How it works

The app is written in Odin and uses SDL3 for the window, input, and audio. SDL3_GPU handles the actual rendering across Vulkan, Direct3D12, and Metal. A `Camera` struct tracks position and orientation, and each frame the camera moves based on your input while CBT (clustered planet data) builds the visible mesh. Shaders are authored in Slang and cross-compiled with slangc and shadercross. The build is driven by CMake + Ninja through `build.ps1`, which compiles the Odin code, bakes the app icon from SVG, generates shaders, and stages assets next to the executable.

## Build

Requires Odin, CMake 3.29+, Ninja, and PowerShell. Vendored tools (slangc, shadercross, resvg, ffmpeg, SDL DLLs) live in `tools/`.

```pwsh
./build.ps1
```

Build modes: `Default`, `Release`, `Smol`, `Production`.

```pwsh
./build.ps1 -Mode Release
./build.ps1 -Mode Default -Run
./build.ps1 -Clean -Mode Release -Stage
```

Flags: `-Mode`, `-Vet`, `-Debug`, `-Clean`, `-Stage`, `-Run`.

## Controls

- WASD + mouse: fly around
- M: toggle wireframe
- ESC: quit

## License

See `EULA.txt` and `LICENSE.txt`. EVERDUSK is commercial software by SOBMAN — you can't sell, share, or modify it without permission.
