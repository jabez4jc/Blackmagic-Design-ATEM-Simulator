# Atem simulation tool

Simulates an ATEM switcher so ATEM Software Control can connect and you can browse the app instead of being stuck on `No Device Connected`. Built on [Swift-Atem](https://github.com/Dev1an/Swift-Atem).

![Application preview](preview.gif)

It doesn't simulate every feature of a switcher. It keeps the connection alive, follows program/preview/transition/aux changes, accepts media pool still uploads, and follows multiview settings.

## Requirements

- macOS 13 or later (Apple Silicon or Intel)
- Swift 5.9 or later. The Xcode Command Line Tools are enough (`xcode-select --install`); you don't need Xcode itself.
- ATEM Software Control

## Build and run

```sh
swift run -c release
```

A small window opens with a model picker and an on/off switch. In ATEM Software Control, enter `127.0.0.1` as the switcher IP.

## Switcher models

The simulator replays the state a real switcher sends when ATEM Software Control connects, so ATEM Software Control shows that model's M/E blocks, inputs, keyers, media pool and so on. Pick the model in the app. ATEM Software Control doesn't reconnect after the simulator restarts, so restart ATEM Software Control after changing the model.

All 15 bundled models connect in ATEM Software Control 11.0.2:

ATEM 1 M/E Production Studio 4K · 2 M/E Production Studio 4K · 4 M/E Broadcast Studio 4K · 2 M/E Constellation HD · 4 M/E Constellation 4K · Constellation 8K · Mini · Mini Pro ISO · Mini Extreme · Mini Extreme ISO · Mini Extreme ISO G2 · SDI Extreme ISO · Television Studio HD · Television Studio HD8 · Television Studio 4K8

The recordings come from [Sofie atem-connection](https://github.com/Sofie-Automation/sofie-atem-connection)'s test fixtures (MIT licence, commit `de1156f`). Recordings it has for other models were left out because ATEM Software Control 11.0.2 rejects them with "Your switcher requires a software update": 1 M/E Production Switcher 8.1, 2 M/E Production Switcher 8.1 and Mini Pro 8.2. Production Studio 4K 7.2 was left out because it crashed ATEM Software Control. The Constellation 8K recording (firmware 8.2.3) is sent as protocol 2.32 instead of 2.30, because ATEM Software Control 11 only accepts it from 2.32.

## Media pool

Upload a still from ATEM Software Control's Media tab. When the upload finishes, the simulator marks the slot as used in ATEM Software Control and shows the decoded image in its own window, so you can check what actually arrived. Only stills are supported; clips are ignored.

## Multiview

Change multiview settings in ATEM Software Control (layout, program/preview swap, the source in each window, audio meters, safe area, labels and borders, border colour). The simulator applies each change to its multiview state and sends the result back, the way a switcher does, so ATEM Software Control shows the new setting. The simulator window shows each multiview's layout and the source in each window.

Each model starts from the multiview state in its recording, and replies keep that model's message layout. A window's audio-meter and safe-area capability flags stay as recorded when its source changes. Changes last until the simulator restarts, so a reconnecting ATEM Software Control gets the recording again. ATEM Mini has no multiview.

## Checking the simulator

```sh
swift run SimulatorCheck
```

Drives the simulator over UDP with Swift-Atem's controller and checks three things:

- every bundled recording loads;
- a 1080p still upload is reassembled, decoded and announced back, using the same exchange ATEM Software Control uses;
- multiview source, layout and overlay changes are applied and broadcast, with masked-out fields left alone.

Quit the app first, because both use UDP port 9910.

## Dependencies

[Vendor/Swift-Atem](Vendor/Swift-Atem) holds a patched copy of Swift-Atem 2.0.0-alpha.2; its README lists the fixes.
