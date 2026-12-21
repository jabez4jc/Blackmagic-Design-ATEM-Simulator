ATEM Simulator for Windows

Pretends to be a Blackmagic Design ATEM switcher, so ATEM Software Control can be used
without the hardware. It runs in a console window; the multiview, program, preview and
auxes are shown in a web browser.

Run it
  Double-click "ATEM Simulator.exe" for an ATEM Mini Extreme ISO G2. For another model,
  open Command Prompt in this folder and run, for example:

    "ATEM Simulator.exe" "ATEM Mini Pro ISO"
    "ATEM Simulator.exe" --list                  (the models)
    "ATEM Simulator.exe" --input 3=talk.mp4       (a video or image on input 3)

  Press Ctrl-C, or close the window, to stop it.

First launch
  The program isn't code signed, so Windows may say "Windows protected your PC". Click
  More info, then Run anyway. When Windows Firewall asks, allow it on private networks,
  so ATEM Software Control on other computers can reach it.

Connect
  In ATEM Software Control, connect to 127.0.0.1 on this computer, or to its IP address
  from another one (run ipconfig to see it). It isn't found under Switchers on Network.
  For the outputs, open http://127.0.0.1:9910 in a browser (or http://<IP address>:9910).
  Keep a page open: it plays --input files, renders Capture Still and samples chroma key
  colours.

Needs 64-bit Windows 10 or 11. Everything it needs is in this folder; keep the files together.

More: https://github.com/jabez4jc/Blackmagic-Design-ATEM-Simulator
