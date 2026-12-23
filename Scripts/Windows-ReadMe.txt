ATEM Simulator for Windows

Pretends to be a Blackmagic Design ATEM switcher, so ATEM Software Control can be used
without the hardware. You control it from a page in your web browser, which also shows
the multiview, program, preview and auxes.

Run it
  Double-click "ATEM Simulator.exe". A console window opens (it shows what the simulator
  is doing; closing it stops the simulator) and so does the control page in your browser:
  http://127.0.0.1:9910/control

  On the control page you can:
  - turn the simulator on and off and pick the switcher model;
  - see this computer's IP addresses, to connect from other computers;
  - open ATEM Software Control, if it's installed on this computer;
  - drop a video or image file on an input to show it instead of the test picture;
  - open the multiview, program, preview and auxes, and see the media pool.

  The model and input files are remembered for next time. Double-clicking again while it's
  running just opens the control page.

First launch
  The program isn't code signed, so Windows may say "Windows protected your PC". Click
  More info, then Run anyway. When Windows Firewall asks, allow it on private networks,
  so ATEM Software Control on other computers can reach it.

Connect
  In ATEM Software Control (the control page can open it), connect to 127.0.0.1 on this
  computer, or to the address the control page shows from another one. It isn't listed
  under Switchers on Network.
  Keep an output page (Multiview, Program...) open while using input files, Capture Still
  or a chroma key's sample box: the page does that drawing.

  Only this computer can change settings, unless you tick "Let other computers change
  these settings" on its control page. Other computers can always see the outputs.

Needs 64-bit Windows 10 or 11. Everything it needs is in this folder; keep the files together.

More: https://github.com/jabez4jc/Blackmagic-Design-ATEM-Simulator
