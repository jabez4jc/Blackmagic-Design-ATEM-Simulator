# ATEM Simulator

A macOS app that pretends to be a Blackmagic Design ATEM switcher, so you can use ATEM Software Control without the hardware. Pick from 15 real switcher models, upload stills to the media pool, and change multiview settings; the simulator answers the way the switcher would and shows you what it received.

![The simulator window, acting as an ATEM Mini Extreme ISO G2](screenshot.png)

## Features

- **15 switcher models**, from the ATEM Mini to the Constellation 8K. Each replays the state a real switcher sent when ATEM Software Control connected, so ATEM Software Control shows that model's M/E blocks, inputs, keyers, media pool and multiviews.
- **Media pool**: accepts still uploads, marks the slot as used, and shows the decoded image in the simulator window.
- **Multiview**: follows layout, program/preview swap, window sources, audio meters, safe area, labels, borders and border colour, and shows each multiview's layout and window sources in the simulator window.
- **Switching**: follows program, preview, transition position and aux output changes.
- **No Xcode needed**: builds with the Command Line Tools and runs natively on Apple Silicon and Intel Macs.

## Requirements

- macOS 13 or later
- Swift 5.9 or later. The Xcode Command Line Tools are enough (`xcode-select --install`).
- ATEM Software Control. The bundled models were checked with version 11.0.2.

## Getting started

```sh
swift run -c release
```

The simulator window opens and the simulator starts listening on UDP port 9910. In ATEM Software Control, connect to `127.0.0.1`.

## Switcher models

Choose the model from the **Model** menu in the simulator window; the choice is remembered. Changing the model restarts the simulator. ATEM Software Control doesn't reconnect by itself, so restart it afterwards.

| Family | Models |
| --- | --- |
| ATEM Mini | Mini · Mini Pro ISO · Mini Extreme · Mini Extreme ISO · Mini Extreme ISO G2 |
| ATEM SDI | SDI Extreme ISO |
| Television Studio | Television Studio HD · Television Studio HD8 · Television Studio 4K8 |
| Production / Broadcast Studio | 1 M/E Production Studio 4K · 2 M/E Production Studio 4K · 4 M/E Broadcast Studio 4K |
| Constellation | 2 M/E Constellation HD · 4 M/E Constellation 4K · Constellation 8K |

All 15 connect in ATEM Software Control 11.0.2.

**Not included:** 1 M/E Production Switcher (8.1), 2 M/E Production Switcher (8.1) and Mini Pro (8.2). ATEM Software Control 11 rejects their recordings with "Your switcher requires a software update". Production Studio 4K (7.2) is also left out because its recording crashed ATEM Software Control.

**Constellation 8K:** its recording (firmware 8.2.3) is reported as protocol 2.32 instead of 2.30, because ATEM Software Control 11 only accepts it from 2.32.

## Media pool

Upload a still from ATEM Software Control's Media page. When the transfer finishes, the simulator tells ATEM Software Control which slot is filled, under the still's name. The decoded image then appears under **Media pool stills** in the simulator window, so you can see exactly what arrived.

Stills are decoded as 10-bit BT.709 studio-range YUV, the format ATEM uses. Clips, clearing slots and downloading stills aren't supported.

## Multiview

Change multiview settings in ATEM Software Control. The simulator applies each change and sends the new state to every connected controller, as a real switcher does. The **Multiview** section of the simulator window shows each multiview's layout, whether program and preview are swapped, and the source in each window.

Each model starts from the multiview settings in its recording, and replies use that model's message layout. ATEM Mini has no multiview.

## Limitations

- The simulator sends no video, so it can't show program output or render the multiview picture.
- Media pool and multiview changes last until the simulator restarts. A reconnecting ATEM Software Control gets the model's recorded state again.
- When a multiview window's source changes, its audio-meter and safe-area capability flags stay as recorded; a real switcher updates them.
- Media pool uploads and multiview changes are checked with `SimulatorCheck` (below), not yet from ATEM Software Control's own Media page and multiview settings.

## Checking the simulator

```sh
swift run SimulatorCheck
```

Drives the simulator over UDP with Swift-Atem's controller and checks three things:

- every bundled recording loads;
- a 1080p still upload is reassembled, decoded and announced back, using the same exchange ATEM Software Control uses;
- multiview source, layout and overlay changes are applied and broadcast, and the parts a change doesn't cover are left alone.

Quit the app first, because both use UDP port 9910.

## Credits

- [Swift-Atem](https://github.com/Dev1an/Swift-Atem) by Damiaan Dufaux (MIT). [Vendor/Swift-Atem](Vendor/Swift-Atem) is a copy of 2.0.0-alpha.2 with fixes; its README lists them.
- Switcher recordings from [Sofie atem-connection](https://github.com/Sofie-Automation/sofie-atem-connection)'s test fixtures (MIT, commit `de1156f`); the licence is in [Sources/Simulation/Recordings](Sources/Simulation/Recordings).
- ATEM and ATEM Software Control are products of Blackmagic Design. This project isn't affiliated with Blackmagic Design.
