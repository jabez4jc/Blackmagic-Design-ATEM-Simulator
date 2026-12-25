# ATEM Simulator

<p align="center">
  <a href="https://github.com/jabez4jc/Blackmagic-Design-ATEM-Simulator/releases/latest"><img src="https://img.shields.io/github/v/release/jabez4jc/Blackmagic-Design-ATEM-Simulator?label=release" alt="Latest release"></a>
  <a href="https://github.com/jabez4jc/Blackmagic-Design-ATEM-Simulator/actions/workflows/build.yml"><img src="https://img.shields.io/github/actions/workflow/status/jabez4jc/Blackmagic-Design-ATEM-Simulator/build.yml?branch=master&amp;label=tests" alt="Tests"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/jabez4jc/Blackmagic-Design-ATEM-Simulator" alt="MIT license"></a>
</p>
<p align="center">
  <a href="https://github.com/jabez4jc/Blackmagic-Design-ATEM-Simulator/releases/download/v1.4.2/ATEM-Simulator-Windows-1.4.2.zip"><img src="https://img.shields.io/badge/Download-Windows-0078D4?style=for-the-badge" alt="Download for Windows"></a>
  <a href="https://github.com/jabez4jc/Blackmagic-Design-ATEM-Simulator/releases/download/v1.4.2/ATEM-Simulator-1.4.2.zip"><img src="https://img.shields.io/badge/Download-macOS_(Apple_Silicon_%26_Intel)-000000?style=for-the-badge&amp;logo=apple" alt="Download for macOS, Apple Silicon and Intel"></a>
  <a href="#on-windows-and-linux"><img src="https://img.shields.io/badge/Build_from_source-Linux-E95420?style=for-the-badge&amp;logo=linux&amp;logoColor=white" alt="Build from source on Linux"></a>
</p>

A Mac app, and a version for Windows and Linux controlled from a web browser, that pretends to be a Blackmagic Design ATEM switcher, so you can use ATEM Software Control without the hardware. Pick from 15 real switcher models, upload stills to the media pool, and change multiview settings; the simulator answers the way the switcher would and shows you what it received.

> [!IMPORTANT]
> **Install ATEM Software Control first.** The simulator plays the part of the switcher; you operate it from ATEM Software Control, Blackmagic Design's own free app, which isn't included. [Get it from Blackmagic Design](https://www.blackmagicdesign.com/support/family/atem-live-production-switchers). It runs on macOS and Windows only: if the simulator is on Linux, connect to it from a Mac or Windows computer on the same network.

![ATEM Software Control connected to the simulator, acting as an ATEM Mini Extreme ISO G2](Screenshots/software-control-switcher.png)

![The simulator window, acting as an ATEM Mini Extreme ISO G2](Screenshots/simulator-window.png)

## A tour

Everything below is ATEM Software Control 11.0.2 (or the simulator) running against the simulator as an ATEM Mini Extreme ISO G2, unless a caption says otherwise. Nothing here is mocked up: the simulator answers each control the way the switcher would.

### Pick a switcher

Choose any of the 15 models from the **Model** menu. Each replays what the real switcher sent, so ATEM Software Control shows that model's M/E blocks, inputs, keyers and settings. Here is the Constellation 8K, with its four mix effects:

![ATEM Software Control connected to the simulator as an ATEM Constellation 8K](Screenshots/software-control-constellation-8k.png)

### Switch, key and transition

Cut, Auto, the T-bar, fade to black, upstream and downstream keys, transition styles and rates all work, and tally follows program and preview. Here Key 1 (a pattern key with Camera 1 as its fill) is on air over Camera 3, so program and Key 1 show red:

![Key 1 on air over Camera 3 in ATEM Software Control](Screenshots/software-control-keys.png)

The simulator's multiview window draws the same picture: Camera 1 through the pattern key, over Camera 3, in the Program window.

![The Program window of the multiview, showing a pattern key of Camera 1 over Camera 3](Screenshots/multiview-key.png)

SuperSource boxes are drawn too, with their borders and crops:

![The Program window of the multiview, showing two SuperSource boxes](Screenshots/multiview-supersource.png)

### Audio and cameras

Controllers that open the Audio page get live level meters ten times a second, on Fairlight and classic mixers alike; they follow gain, faders and on/AFV state.

![ATEM Software Control's Audio page with live Fairlight level meters](Screenshots/software-control-audio.png)

The Camera page lists the simulated cameras. Changing a camera setting (lens, video, colour correction) is reported back to every controller, as a switcher does once the camera confirms it.

![ATEM Software Control's Camera page](Screenshots/software-control-camera.png)

### Streaming and recording

Live Stream and Record go through the same states as on a switcher (starting, on air or recording, stopping), the durations count up, and the disk's recording time counts down. Nothing is written or streamed.

![Live Stream on air, with the duration counting](Screenshots/software-control-stream.png)

![ISO recording with the duration counting, while streaming is on air](Screenshots/software-control-record.png)

### HyperDeck

The decks in the model's recording can have their clip chosen and play, stop, shuttle, jog, cue and loop, with the time elapsed and remaining counting as they play.

![ATEM Software Control's HyperDeck panel playing a clip](Screenshots/software-control-hyperdeck.png)

### Settings

Settings dialogs write to the switcher state and are sent back to every controller, such as the video standard:

![ATEM Software Control's General settings](Screenshots/software-control-settings.png)

and the multiview: each window's source, labels, audio meters and safe area, the layout, and borders. The multiview window in the simulator follows them.

![ATEM Software Control's Multiview settings](Screenshots/software-control-settings-multiview.png)

The rest of what the simulator does (macros, the startup state, flying keys, clocks, resets, still capture, clip upload and more) is listed under **Features** and described in the sections below. The media pool and the multiview window are pictured under **Media pool** and **Multiview**.

## Features

- **15 switcher models**, from the ATEM Mini to the Constellation 8K. Each replays the state a real switcher sent when ATEM Software Control connected, so ATEM Software Control shows that model's M/E blocks, inputs, keyers, media pool and multiviews.
- **Media pool**: accepts still uploads, marks the slot as used, and shows the decoded image in the simulator window.
- **Know your switcher**: a photo of the model you picked, its video inputs' connectors (such as "1–4 HDMI, 5–8 SDI") and, under **Ports and Buttons**, Blackmagic Design's labelled drawing of its connectors and buttons, in the simulator window and on the control page. The pictures load from Blackmagic Design's website, so they need an internet connection. The website has no photo or drawing of the Television Studio HD, and no drawing of the Mini.
- **Factory input names**: inputs and outputs have the names a new switcher gives them (Camera 1, CAM1 …), matching the numbered buttons on its panel.
- **Simulator window**: shows the Mac's IP addresses with a Copy button for connecting from other devices, the media pool stills, each input's picture, and the multiview settings. **Program View**, **Preview View** and **Aux View** open those outputs full size in windows of their own. The window sizes itself to show every section, up to the screen's height, whenever the content changes (another model, stills arriving); beyond that it scrolls.
- **Windows and Linux**: a [control page in the web browser](#on-windows-and-linux) powers the switcher, picks its model and takes video and image files for inputs, and the outputs show in the browser too. Windows has a ready-to-run download.
- **Browser view**: any device on the network can open the multiviews, program, preview and auxes in a web browser at `http://<IP address>:9910` (see below).
- **Multiview**: follows layout, program/preview swap, window sources, audio meters, safe area, labels, borders and border colour, and draws each multiview in a window of its own (see below).
- **Switching**: Cut and Auto swap program and preview and take or drop the keyers selected for the next transition. Auto and the T-bar run frame by frame at the model's frame rate, for the rate of the chosen style (mix, dip, wipe, DVE, or a stinger's clip length). Choosing a style or changing its rate shows straight away in ATEM Software Control's transition rate, as on a switcher. A wipe or DVE transition with flip-flop on runs the other way each time. Preview transitions, fade to black (and cutting straight to or from black), and downstream keyer Auto and Tie work too.
- **Tally**: tally by input and by source follows M/E 1 as a switcher's does: program (with preview during a transition, keys and downstream keys on air, and SuperSource's sources) and preview, so ATEM Software Control's Camera page and other tally users see which cameras are on air.
- **Settings**: every settings command with a matching state message in Sofie atem-connection (57 of them, plus a few written by hand because atem-connection lays them out by protocol version or doesn't pair them with their state message: SuperSource box settings, video mode, audio follow video, Fairlight input configuration and level, and the media pool's split between clips; and, read from Blackmagic's own switcher library because atem-connection doesn't have them, mix-minus output mode, talkback mute settings, loudness, the talkback microphone gain, tally configuration, still names, an upstream key's type and fill together, Fairlight analog input level, mic power and -20 dB pad, Fairlight aux output and aux output input settings, the down-converted HD and multiview video modes, auto video mode, colorimetry, fade to black and DSK tally override enables, SuperSource cascade, aux shadow and its source substitutions, the 3G-SDI output level, the serial PTZ baud rate, VISCA camera name, address and enable, the serial port's function, streaming down-conversion, low latency, RTMP authentication and SRT extensions, the camera control flush interval, each input's camera model and VISCA device, and remote sources (discoverable, the internet address and port, and each source's name, key, enabled and linked input); transitions, keyers, downstream keys, SuperSource boxes and borders, audio and Fairlight mixers, input names, aux outputs, media players and more) changes the switcher's state and is sent back to every controller, as on a real switcher.
- **Macros**: record a macro (with timed pauses and user waits), run it, loop it, stop it, continue it after a user wait, rename it and delete it. Running a macro replays the commands sent while it recorded, as if a controller had sent them. Macro files use Blackmagic's step format, which the simulator reads and writes for the common steps: program and preview input, cut, auto, transition style and the mix, dip, wipe and DVE rates, upstream key on air, type and fill and key sources, downstream key on air, auto, tie, rate and sources, fade to black and its rate, aux source, SuperSource box on and source, media player source, play, pause, loop and go to the start, classic audio input mix and gain and master gain, Fairlight input gain, fader and mix and master fader, running another macro, pauses and user waits. A macro uploaded as a file (as ATEM Software Control does when it restores a switcher's settings) runs those steps and downloads again unchanged; any other steps are skipped, and the macro is marked as having unsupported operations. A macro recorded in the simulator downloads as a file of its common steps, so ATEM Software Control saves it with the switcher's settings.
- **Recording and streaming**: on models that record or stream, Record and On Air go through the same states as on a switcher (starting, recording or streaming, stopping), the durations count up once a second, the disk's recording time counts down, and the record disk can be switched. Models recorded without a disk get a 10-hour disk named "Simulator". A recorded file name with characters a file name can't have (the Mini Extreme ISO's "File 00:06:11") has them replaced with "-", since ATEM Software Control disables REC until the name is valid. Nothing is actually written or streamed.
- **Audio level meters**: controllers that open the audio page get level meters ten times a second, on Fairlight and classic audio mixers. Every source carries a simulated signal around -18 dBFS; meters follow gain and faders, and the master sums the sources that are on air, and goes silent with fade to black if it follows it.
- **Audio on-air lights**: a source is on air when it's on, or follows video (AFV) and its video is on program, also through a key or another M/E. A Fairlight input set to dual mono has two mono sources with their own settings.
- **Clip upload**: clips upload frame by frame as from ATEM Software Control, are announced and named, download again for thumbnails (a cancelled download stops), and play in media players: a playing player advances a frame each frame at the model's frame rate, stops on the last frame or loops, and reports its position to controllers, and media player windows of the multiview show the frame it's on. A clip can't be longer than the media pool split gives its slot: the upload is refused past that length, and shortening the split clears a clip that no longer fits. A clip's audio is accepted and announced with its name, and can be renamed and cleared, but the sound isn't kept.
- **Still capture and clearing**: Capture Still stores program, as the multiview window draws it, in the first free still slot, named "Capture" and the slot number as a switcher names it. Stills can be renamed. Stills and clips can be cleared, one at a time or the whole media pool at once, and clips renamed.
- **Camera control**: setting or adjusting a camera parameter (lens, video, colour correction …) from the Camera page is reported back to every controller with its new value, as a switcher does once the camera confirms it. Values aren't limited to each parameter's range, and the test pictures don't change with them.
- **State that lasts**: a controller that connects later, or ATEM Software Control after a restart, gets the current state, not the recording.
- **Flying keys**: an upstream key's DVE settings can be stored as keyframe A or B (and cleared again), and the key runs to A, B, full screen or off screen in a direction, frame by frame over its DVE rate.
- **Clocks**: the switcher's timecode free runs or follows the time of day, can be set and is reported when a controller asks. On models with a display clock, it counts down, counts up or shows the time of day, and can be started, stopped and reset.
- **Resets**: resetting a Fairlight input's or the master's equaliser or dynamics, an advanced chroma key's adjustments, a source's peak levels, an input's names, or an audio routing output's source puts back what the model's recording has, which stands in for the switcher's defaults.
- **Remote sources**: ATEM Software Control's Remote Source Setup works: sources can be added (with a new key when none is given) and removed, renamed, given a new key, turned on and off and linked to an input, and Internet Setup's address and port change and Auto Detect probes. Nothing streams: a linked input keeps its test picture, and the probe always finds the switcher unreachable, as recorded.
- **VISCA cameras**: in ATEM Software Control's VISCA Camera Setup, IP cameras can be added, turned on and off and removed, and given to inputs under Camera Control (removing a camera takes it off its inputs). The address you type is really pinged from the computer running the simulator, so the add dialog warns about an address nothing answers, as with a switcher; an address another camera has is a conflict. Nothing speaks VISCA, so cameras stay disconnected.
- **HyperDeck control**: decks the model's recording has connected (the Mini Extreme ISO G2's has a HyperDeck Studio Mini with 12 clips) can have their disk and clip chosen, play at normal or shuttle speeds frame by frame at the deck's frame rate, stop, record, cue to a time and jog. At a clip's end a deck loops, stops (single clip, or the last clip) or goes on to the next clip. With auto roll on, cutting the deck's input to program starts it playing. The deck's IP address, input and auto roll settings can be changed. Decks don't produce a picture: their input shows the usual test picture.
- **Startup state**: File › Save Startup State in ATEM Software Control saves the switcher's settings for that model, and the simulator starts from them (instead of the recording) until File › Clear Startup State. They are kept in `~/Library/Application Support/AtemSimulator/Startup State`.
- **Network discovery**: advertises itself over Bonjour like a real switcher, so it appears in ATEM Software Control's list of switchers on the network.
- **No Xcode needed**: builds with the Command Line Tools and runs natively on Apple Silicon and Intel Macs.

## Requirements

- [ATEM Software Control](https://www.blackmagicdesign.com/support/family/atem-live-production-switchers), already installed, on the same computer or another Mac or Windows computer on the network. The bundled models were checked with version 11.0.2.
- The Mac app: macOS 13 or later.
- The Windows download: 64-bit Windows 10 or 11.
- To build from source: Swift 5.9 or later. On a Mac the Xcode Command Line Tools are enough (`xcode-select --install`); Linux and Windows need the Swift toolchain from [swift.org](https://www.swift.org/install/).

## Download

Download `ATEM-Simulator-1.4.2.zip` from the [Releases](https://github.com/jabez4jc/Blackmagic-Design-ATEM-Simulator/releases) page, unzip it and drag **ATEM Simulator** to Applications. It runs on Apple Silicon and Intel Macs with macOS 13 or later.

The app isn't signed with an Apple Developer ID or notarized (that takes a paid Apple Developer Program membership), so macOS blocks the first launch with "Apple could not verify ATEM Simulator is free of malware". To open it anyway, once:

- **macOS 15 or later**: try to open it, then go to System Settings › Privacy & Security, scroll down to Security and click **Open Anyway**.
- **macOS 13 and 14**: Control-click the app, choose **Open**, then click **Open**.
- **Or in Terminal**: `xattr -dr com.apple.quarantine "/Applications/ATEM Simulator.app"`

macOS then asks to let it find devices on your local network, which is how controllers on other Macs reach it, and for camera access the first time an input shows a camera.

**On Windows**, download `ATEM-Simulator-Windows-1.4.2.zip`, unzip it and double-click **ATEM Simulator.exe**: it opens its [control page](#on-windows-and-linux) in your web browser. `ReadMe.txt` in the zip covers choosing a model, the first-launch warning (it isn't code signed, so click **More info**, then **Run anyway**) and connecting. It needs 64-bit Windows 10 or 11, and nothing else installed.

To build the app yourself, run `Scripts/make-app.sh`. It writes `dist/ATEM Simulator.app` and a zip of it, using only the Command Line Tools. `Scripts/make-icon.swift` draws the icon.

## Getting started

To run it from source instead:

```sh
swift run -c release AtemSimulator
```

On Windows or Linux, see [On Windows and Linux](#on-windows-and-linux) instead.

The simulator window opens, sized to show all its sections, and the simulator starts listening on UDP port 9910 on every network interface.

- **ATEM Software Control** lists it under **ATEM Switchers on Network** as "*model* Simulator", for example "ATEM Mini Extreme ISO Simulator". Pick it there, or enter an IP address.
- **On the same Mac**, click **Open ATEM Software Control**, shown when it's installed: it opens connected to the simulator. This changes the switcher address it saved to `127.0.0.1`; if it's already running, it only comes to the front.
- **Other apps on the same Mac** can connect to `127.0.0.1`.
- **Apps on other devices** can connect to this Mac's local network IP address. While the simulator is on, its window shows each of the Mac's addresses with a **Copy** button.

Several apps can be connected at once, as with a real switcher.

### On Windows and Linux

`AtemSimulatorHeadless` runs the switcher without the Mac app, on Windows, Linux or macOS, and is controlled from a web browser. Started, it opens its **control page**, `http://127.0.0.1:9910/control`, where you:

- turn the simulator on and off, and pick the switcher model;
- see this computer's IP addresses, with Copy buttons, for connecting ATEM Software Control from other computers;
- open ATEM Software Control, when it's installed on this computer (Windows or Mac). On Windows, enter `127.0.0.1` in it if it doesn't connect by itself. Other computers never get this button;
- drop a video or image file on an input (or choose one) to show it instead of the test picture, and clear it again. The simulator keeps a copy, so the original can be moved;
- open each multiview, program, preview and aux (see [In a web browser](#in-a-web-browser)), and see the media pool's stills.

![The control page, with a still and two video files on inputs 2, 3 and 5](Screenshots/control-page.png)

The model and input files are saved, so the next start comes back the same. Starting it while it's already running opens the running one's page.

Changes are only taken from the computer the simulator runs on, unless that computer ticks **Let other computers change these settings**; other computers can always open the outputs. Changes also have to come from the simulator's own page, so another website open in the same browser can't make them.

Off macOS it isn't advertised on the network, so connect ATEM Software Control to `127.0.0.1` or to the computer's IP address.

Started from a terminal, it also takes the model and input files on the command line, which are saved the same way:

```sh
swift run -c release AtemSimulatorHeadless "ATEM Mini Pro ISO"
swift run -c release AtemSimulatorHeadless --list    # the models
swift run -c release AtemSimulatorHeadless --input 3=talk.mp4 --input 4=logo.png --no-browser
```

The simulator only serves input files; the browser page plays them, so any format the browser plays works (MP4 with H.264 everywhere). An open output page also does the drawing the simulator needs: **Capture Still** stores program as the page renders it, inputs' files included, and a chroma key's sample box takes its colour from the page's picture. Keep an output page open while you use them: with none open, a capture is mid grey and sampling leaves the key colour as it is.

On Windows the switcher and the browser view use Winsock sockets of their own, because SwiftNIO's Windows sockets close on a routine "try again" result ([apple/swift-nio#3708](https://github.com/apple/swift-nio/pull/3708)). Every CI build checks it on Windows. Releases include it packaged with the Swift runtime (see [Download](#download)), so it runs without Swift installed.

### Network discovery

On a Mac, while it's on, the simulator registers a Bonjour `_blackmagic._tcp` service on port 9910, with the TXT record fields real switchers publish: `class=AtemSwitcher`, `name`, `device name`, `protocol version`, `release version` and `unique id`. Each model gets its own stable `unique id`, so changing the model looks like a different switcher. To see the advertisement, run `dns-sd -B _blackmagic._tcp`.

### Taking macros to a real switcher

Macros can be built in the simulator and then restored onto a real switcher with ATEM Software Control:

1. Start the simulator as the same model as the real switcher, so input numbers and features match.
2. Connect ATEM Software Control to the simulator and record the macros.
3. Choose File › Save As. The switcher's settings, macros included, are saved as an XML file in Blackmagic's usual format.
4. Connect ATEM Software Control to the real switcher, and save its current settings with File › Save As as a backup.
5. Choose File › Restore, pick the saved file, and restore only the macros. Restoring everything would also replace the switcher's other settings with the simulator's.

Only the common macro steps listed under **Features** are saved. Other commands made while recording run in the simulator but are left out of the file. Restored macros replace the macros in the same slots. Media player steps pick a media pool slot by number, so the real switcher needs the same stills and clips in those slots. Restoring the simulator's macros back into the simulator has been checked, but a restore onto real hardware hasn't, so run each macro once on the real switcher before relying on it.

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

Stills are decoded as 10-bit BT.709 studio-range YUV, the format ATEM uses.

![ATEM Software Control's Media page with a still uploaded to slot 1, which is also the still on media player 1](Screenshots/software-control-media.png)

ATEM Software Control downloads each still, and the middle frame of each clip, to draw the Media page thumbnails. An uploaded still comes back exactly as it was sent. The example still and clip that come with the ATEM Mini Extreme ISO G2 are listed by name only, without image data, so their thumbnails are plain colour placeholders.

## Multiview

Change multiview settings in ATEM Software Control. The simulator applies each change and sends the new state to every connected controller, as a real switcher does. The **Multiview** section of the simulator window shows each multiview's layout, whether program and preview are swapped, and the source in each window.

![The multiview window, with the uploaded still on Media Player 1](Screenshots/multiview-window.png)

Click **Open Multiview** to see a multiview as the switcher's multiview output would show it, in a window of its own: the configured layout, each window's label, and red and green tally borders, all following ATEM Software Control's settings. Inputs show moving test pictures named after the input; program and preview follow cuts, transitions and fade to black: a mix crossfades, a dip goes through its dip source, a wipe opens its pattern (with its symmetry, position, softness and border, backwards when reversed), a DVE transition swooshes, spins, squeezes or pushes in its direction (its graphic effects sweep round or across behind their keyed graphic), and a stinger plays its media player's uploaded clip, from its preroll frame, over the cut at its trigger point; keys the transition takes on or off go with the background (they wipe with a wipe, cut at a stinger's trigger point, come in after a dip's midpoint, move with their picture in a DVE transition (hidden where the other picture covers it) and mix otherwise, under a wipe's border and the stinger), and a preview transition runs on preview; aux and clean feed windows show what's routed to them; media players show the still they're set to if it was uploaded to the simulator; colour generators, colour bars and black look as they should. Upstream keys on air are drawn on program (and on preview when the next transition will take them on): a DVE key in its box, a pattern key through its pattern (any of the 18, with size, symmetry, softness, position and invert), a chroma key with its key colour removed, and a luma key cut by its key source's level with its clip, gain, invert and pre-multiplied settings. Downstream keys are drawn on program, fading with their transition, but not on clean feeds. Downstream keys and SuperSource art in front are keyed the same way, and a media player's key source is its uploaded still's transparency, so a pre-multiplied media player key shows the still as it was made. SuperSource shows its boxes over its art, or under its keyed art. A DVE key's border and masked edges are drawn, as are SuperSource boxes' border and crop, and a mask limits where a luma, chroma, pattern or downstream key shows. A chroma key follows its hue or sampled colour, foreground, background, key edge, spill, flare and colour adjustments; while ATEM Software Control's sample box is on, preview shows the fill with the box, and the key colour is taken from under it. To try it, put a camera, video file or still of a green screen on the key's fill. Sources keyed on air get a red tally. Other sources (recording status …) show a panel with their name.

Click **Program View** to see the program output full size in a window of its own, as on a program monitor: program of the first M/E with its keys, downstream keys and fade to black. It's the same picture Capture Still takes. **Preview View** does the same for preview, as the multiview's preview window shows it, and **Aux View** for an aux output, showing whatever is routed to it, the whole multiview included (a menu picks the aux on models with more than one).

Under **Inputs** in the simulator window, any input can show a camera on this Mac or a video file (looping, muted) instead of its test picture, everywhere the input appears, including still captures. The choices are kept between launches. The first time an input uses a camera, macOS asks for camera access.

Each model starts from the multiview settings in its recording, and replies use that model's message layout. ATEM Mini has no multiview.

### In a web browser

While the simulator is on, it also serves its outputs to web browsers on TCP port 9910 (the switcher protocol is UDP 9910, so the two don't clash). Open `http://<IP address>:9910` on any device on the network, such as a tablet or a second computer used as a monitor; the simulator window shows the link. A menu picks the output (each multiview, program, preview or an aux) and the address remembers it (`#program`, `#aux2`, `#multiview1`), so a bookmark opens straight to it. The bar hides when the mouse rests; double-click or **Full screen** for a clean picture.

![Multiview 1 in a web browser, with the still and video files from the control page on cameras 2, 3 and 5](Screenshots/browser-multiview.png)

The page draws the same picture as the multiview windows, with uploaded stills and clip frames (sent at up to 960 and 640 pixels wide) and the video files chosen under **Inputs**, which each browser plays for itself (muted and looping, so not frame for frame in step with the app). A camera on an input only shows in the app; the page shows that input's test picture. The page works in current Safari, Chrome, Edge and Firefox.

## Limitations

- The simulator sends no video over the network; its pictures are only drawn in the multiview window. Keys are approximations (see Multiview), and shadows, border softness and bevel aren't drawn. DVE transitions move in straight lines, without a switcher's motion curves.
- Changes last until the simulator restarts, unless saved as the startup state. Macro steps, uploaded stills and clips aren't part of the startup state.
- Macros are kept through restarts, one file a model in `~/Library/Application Support/AtemSimulator/Macros` on a Mac (in the user's application data folder on Windows and Linux), as a switcher keeps them; commands recorded in the simulator that the macro file format doesn't cover are lost then. Only the common macro steps listed above are read and written: other steps in an uploaded macro don't run, and other commands recorded in the simulator run but are left out of its download.
- A setting the recording has no state message for is kept and sent from then on, but a controller that connects later gets it after the recorded state.
- Each model can only do what its recording shows it has. ATEM Software Control enables some settings only after the switcher has reported them, and no recording has: Disable Timecode for all Outputs, the USB connection's function, M/E shadows and arming, converted and SD down-converted output modes, extended input port types, external audio control, and Blackmagic Cloud streaming destinations. They stay greyed out or absent, as on a switcher without them. Most recordings come from older firmware, so features added since are missing until a newer recording is added. A message the simulator can't take from a recording is never made up: ATEM Software Control drops the connection on one it doesn't expect.
- Apart from the switcher pictures, which load from Blackmagic Design's website, nothing outside the computer running the simulator is reached. Remote sources and VISCA cameras can be set up but never connect: a linked remote source and a VISCA camera's input keep their test picture, cameras stay disconnected, and the internet probe always finds the switcher unreachable, as recorded. The VISCA address ping is real, from that computer. Decks don't produce a picture.
- There's no sound: clip audio uploads are announced and can be renamed and cleared, but the sound isn't kept.
- Some commands are accepted and change nothing, as nothing a controller sees would change: setting the time of day (the clocks follow the computer's), pausing streaming, camera control flush timing, and scanning for serial VISCA cameras (there are none).
- After a stinger, its media player is cued back to the clip's first frame; whether a switcher cues to the start or to the preroll frame isn't known.
- When a multiview window's source changes, its audio-meter and safe-area capability flags stay as recorded; a real switcher updates them.
- Multiview changes are checked with `SimulatorCheck` (below), not yet from ATEM Software Control's multiview settings. Switching and a macro run have been watched in ATEM Software Control 11.0.2 while another controller drove the simulator. Media pool uploads and thumbnails have been checked from ATEM Software Control 11.0.2's Media page, and audio meters from its Audio page, both Fairlight and the classic mixer (Television Studio HD). Its Camera page shows the simulated cameras and follows camera control changes made by another controller. Recording (REC and STOP) and streaming (ON AIR and OFF) have been run from its Output panel on the Mini Extreme ISO. Its HyperDeck panel (on the Mini Extreme ISO G2) lists the deck's clips and shows the clip's length, time elapsed and time remaining; Play, Stop and Next Clip work from it. Save Startup State and Clear Startup State have been used from its File menu, and the saved state came back after restarting both apps. Macros recorded in the simulator with every common step were saved with File › Save As and showed every step; edited and restored with File › Restore, it ran in the simulator. On the Mini Extreme ISO G2 these Settings have been used from it: General (network discovery, Internet Setup's address, port and Auto Detect), Sources (Remote Source Setup: add, new key, on and off, rename, remove; linking a remote source to an input), Camera Control (VISCA Camera Setup: add with the address ping, on and off, remove; each input's VISCA camera and camera type) and Audio (the analog inputs' −20 dB pad); so have the Chroma tab and SuperSource's Art border on its Palettes. Clip audio, the audio routing reset, the stinger preroll and keys moving with DVE transitions are checked by `SimulatorCheck` or offscreen renders only. On Windows and Linux the simulator passes `SimulatorCheck` on every CI build, but hasn't yet been used there with ATEM Software Control.

## Checking the simulator

```sh
swift run -c release -Xswiftc -enable-testing SimulatorCheck
```

Drives the simulator over UDP with Swift-Atem's controller and checks the following. CI runs it on macOS, Linux and Windows for every push.

- every bundled recording loads, with factory input names, and the simulator's state replays it byte for byte;
- a 1080p still upload is reassembled, decoded and announced back, using the same exchange ATEM Software Control uses;
- downloading that still returns the uploaded data, and a recorded clip frame returns a placeholder;
- multiview source, layout and overlay changes are applied and broadcast, and the parts a change doesn't cover are left alone;
- settings commands, including SuperSource box position, source and border, the media pool split (and clips kept within it), video mode, Fairlight audio follow video and an input's level, Cut, a 10-frame Auto, fade to black and its cut, downstream key Auto, an input rename and resetting the name behave as on a switcher;
- the timecode can be set and read back, the display clock counts down, stops and resets, key 1 flies to full screen and back to a stored keyframe, a Fairlight equaliser reset puts back the recorded gain, and the startup state is saved and cleared;
- a macro records a preview change, a 5-frame pause and a cut, replays them when run, downloads as those steps, and can be renamed;
- an uploaded macro file downloads unchanged, reports its unknown step as unsupported, runs its program, downstream key rate and SuperSource box changes, then runs another macro;
- recording and streaming start, count up and stop, and the audio bitrates can be set;
- audio meters are sent about ten times a second for every source only after a controller asks, and stop when it asks;
- masks, crops and borders reach what the multiview draws, and a chroma key samples and removes its key colour;
- multiview windows are placed as the switcher places them, for 10- and 16-window models;
- a still capture fills the first free slot and can be cleared, and camera control parameters can be set and adjusted;
- a 3-frame clip uploads frame by frame, is named, and its frames download again;
- the control page powers the switcher, changes its model and keeps input files (also sent over a real socket, written to disk as they arrive), refuses changes without the page's header, for another host name or from other computers until allowed, and keeps its settings;
- a controller that connects afterwards gets the changed state, including the renamed macro and 600 camera parameters (more separate messages than one packet each could carry, which once got new controllers of a Constellation 8K dropped).

Quit the app first, because both use UDP port 9910, and quit ATEM Software Control too: it connects to the check's switcher and locks the media pool, which makes the upload check fail.

## Adding a recording

Recordings come from switchers in use. After adding one, run `Scripts/restore-factory-state.py`: it puts back a new switcher's input names, program and preview, keys, transitions and SuperSource boxes, and removes the owner's macros, stills, stream key, and the names of their recordings, disks and HyperDeck clips. `SimulatorCheck` fails until it's done.

## Regenerating the settings table

`Sources/Simulation/Generated/Commands.swift` maps each settings command's fields to its state message. It is generated from Sofie atem-connection's command definitions (commands whose layout depends on the protocol version are in `SettingCommand.handWritten` instead):

```sh
git clone https://github.com/Sofie-Automation/sofie-atem-connection
Scripts/generate-commands.py sofie-atem-connection
```

## Credits

- The project began in 2018 as a fork of [Dev1an/Atem-Simulator](https://github.com/Dev1an/Atem-Simulator) by Damiaan Dufaux, with contributions from Todd Eichel; it has since been rewritten from scratch. Its original history is in that repository.
- [Swift-Atem](https://github.com/Dev1an/Swift-Atem) by Damiaan Dufaux (MIT). [Vendor/Swift-Atem](Vendor/Swift-Atem) is a copy of 2.0.0-alpha.2 with fixes; its README lists them.
- Switcher recordings from [Sofie atem-connection](https://github.com/Sofie-Automation/sofie-atem-connection)'s test fixtures (MIT, commit `de1156f`); the licence is in [Sources/Simulation/Recordings](Sources/Simulation/Recordings). Renamed inputs and outputs have their factory names back.
- The switcher photos and drawings are Blackmagic Design's, shown from its website and not included here.
- ATEM and ATEM Software Control are products of Blackmagic Design. This project isn't affiliated with Blackmagic Design.

## Licence

MIT: see [LICENSE](LICENSE). Vendored code and recordings keep their own MIT licences, listed above.
