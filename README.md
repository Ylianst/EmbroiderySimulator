# Embroidery Simulator

A desktop sewing-machine emulator with the familiar menus and tabs of
EmbroideryCommunicator. It runs the original Artista 180 firmware
using the H8/3003 CPU and peripheral models from sim_h83003, without exposing a
CPU debugger as the everyday interface.

## Run on Windows

Install Flutter and Visual Studio's **Desktop development with C++** workload.
The C++ compiler is needed for the native emulator, including desktop tests.

```powershell
Set-Location D:\Code\EmbroiderySimulator\src
flutter pub get
flutter run -d windows
```

Or build a standalone application:

```powershell
flutter build windows --release
```

Run `src\build\windows\x64\runner\Release\embroidery_simulator.exe`.
Keep the entire Release directory together, including its DLLs and data folder.
No neighboring source checkout is required to build or run this project.

The Flutter application, native build hook, assets and platform runners are all
inside `src`. The macOS and Linux runners are included, but those platforms
have not been validated on this Windows machine.

## Use

1. Select **Open image and power on** on the display.
2. Select a complete **16 MiB address-space memory dump**, or a **0x308000-byte
   compact flash image** containing the boot, application and data devices.
   Truncated and unknown-size files are rejected.
3. Wait for the real firmware to boot. Boot time depends on the host computer.
   Images opened through **File > Open Image...** (Ctrl+O) or the toolbar
   can instead be started using **Power on** on the display or toolbar.
4. Tap or drag on the LCD. Hold front-panel buttons, or use the plus/minus
   controls to rotate the stitch-length and stitch-width knobs.
5. For ordinary sewing, select **Straight stitch**, lower the presser foot,
   leave the bobbin winder off, and **hold the pedal button** at **Medium**
   (the default). Release to stop. Focused hold buttons also support Space and
   Enter. Other pedal positions and the handwheel are available as needed.
6. **Pause** freezes the CPU and mechanisms. **Resume** continues them.
   **Restart machine** performs a cold boot.

The General tab places the borderless LCD at the top left, capped at 2x its
original resolution (640 x 480). Startup and resume controls appear on the LCD
only while it is not running. The optional **View > Diagnostics** tab reports
emulator state and calibration information; the normal view omits file paths
and status text. Recent-image menu entries show filenames while retaining their
full paths for loading. Stitch width/length adjustments sit with the pedal and
presser-foot controls. The front-panel buttons move to their right on wide
windows and below the LCD when space is limited.
The dark application header keeps machine actions on the right,
matching EmbroideryCommunicator. **Help > About...** shows the
application icon, installed version/build, source attribution and licenses.
**Help > Check for Updates...** currently reports that no update feed is
configured; it does not claim that the application is up to date.

The source image is opened read-only and is never overwritten. Recent images,
appearance preferences and per-image serial EEPROM settings are kept in
application data, not beside the firmware. EEPROM is enabled automatically;
RAM and modified flash are not saved across cold boots. No firmware or memory
image is bundled or downloaded. An image path may also be supplied as the first
command-line argument.

## Connect EmbroideryCommunicator over TCP

1. Open **File > Settings**, enable **TCP server**, choose a port (default
   **8888**) and select **Apply**.
2. Load an image, **Power on**, and let the firmware boot.
3. In EmbroideryCommunicator, choose its **TCP** connection and connect to
   **127.0.0.1** using the same port.

The relay runs entirely in Dart; Node.js and a physical serial port are not
required. Requests use Communicator's framed relay protocol and pass through the
firmware's emulated **SCI1** serial interface, including character echoes.
They do not bypass the firmware to read or write host memory.

The listener is disabled by default and accepts only connections from this
computer, with one client at a time. It never listens while powered off.
Power-off, image replacement, restart and application exit disconnect clients.
Pause keeps the machine powered on and the listener available, but serial
operations require **Resume**. Changing the port or disabling the server also
disconnects the current client. Settings report connection and bind errors.

Memory reads/writes affect the emulated machine, so use care with writes.
The original image is never changed. Automated firmware flashing and
WebSocket/browser connections are not supported.

## Scope and limitations

- The LCD, touchscreen, buttons, knobs, pedal, presser-foot switch, bobbin winder
  and main motor use emulated hardware; screens are not canned images.
- Needle movement is a schematic view of the emulated shaft. It is not a
  calibrated physical simulation, fabric model or stitch-path renderer.
- Pedal positions are electrical zones of the existing hardware model. Their
  effect depends on the loaded firmware and machine state; they are not a
  guarantee of a particular sewing speed. On the tested V2.08 firmware,
  **Medium** produces continuous sewing; **Slow** can request positioning
  rather than continuous motion.
- Embroidery and PC Card tabs are retained, but clearly marked unavailable:
  embroidery-module and PC-card storage are not emulated in this first version.
- The initial interface is English. UI strings use Flutter ARB localization
  and additional languages can be added in `src\lib\l10n`.
- Physical serial access, automated firmware flashing, CPU debugging and automatic updates
  are intentionally not part of this application.

## Development

From `src`:

```powershell
flutter analyze
flutter test
```

The optional firmware integration test uses a local user-supplied dump. It is
skipped by default. To include it:

```powershell
flutter test --dart-define="FIRMWARE_TEST_IMAGE=D:\path\to\memory-image.bin"
```

It checks real cold boot, touch/panel input, pedal response, at least three
completed shaft revolutions during a pedal hold, separate EEPROM persistence
and unchanged source-image contents. TCP integration tests additionally exercise
real firmware serial reads and RAM write/readback. The dump is not copied into
the project.

Interoperability was also checked using EmbroideryCommunicator's actual
`RelayEngine` and `MachineController`: TCP connection, 115200 baud negotiation,
NMMV02.08 identification, RAM write/readback and sewing/module discovery.
The absent embroidery module is correctly reported as unavailable.

After adding or editing ARB messages, run `flutter gen-l10n`.

See [architecture and provenance](docs/Architecture.md) for the separation
between the UI and emulator backend.

BERNINA and Artista are trademarks of their respective owners. This project
is not affiliated with or endorsed by BERNINA.
