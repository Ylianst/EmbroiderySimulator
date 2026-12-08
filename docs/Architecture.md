# Architecture and provenance

## Layout

- `src/lib/emulator`: vendored H8/3003 CPU, peripheral, memory and worker code.
- `src/lib/state/simulator_controller.dart`: machine lifecycle, image validation,
  input routing, state persistence and background-runner ownership.
- `src/lib/state/app_preferences.dart`: recent images, appearance and TCP settings.
- `src/lib/network`: Communicator-compatible framing, serial stack and TCP relay.
- `src/lib/ui`: application shell, LCD presentation and accessible machine controls.
- `src/lib/l10n`: ARB messages and generated Flutter localizations.
- `src/native` and `src/hook`: native C++ CPU and automatic desktop build hook.
- `src/test`: controller, firmware integration, preferences and UI tests.

## Execution and input

While running, an emulator worker owns the executing machine. The Flutter side
uses detached frames for the LCD and mechanism indicators. Inputs cross the
worker boundary using the existing emulator input messages, rather than changing
the running CPU's memory directly.

Touch coordinates are normalized within the LCD, mapped through the firmware's
calibration data, and injected into the paired ADC channels. Buttons drive the
scanned matrix or their individual pins; knob increments use quadrature inputs.
The motor and needle indicators follow the emulated machine, not a free-running
UI animation.

Power transitions and image replacement wait for the worker to stop. Held inputs
are released on pause, power transitions, tab changes and window focus loss.
The input image is immutable. Serial EEPROM is enabled automatically when an
application-data directory is supplied, with its settings stored separately per
image. RAM and modified flash are not persisted across cold boots.

## Virtual serial relay

The opt-in raw TCP listener binds to IPv4 loopback only. The controller starts
it after powering on and closes clients/listener before power-off, image
replacement, reset or shutdown. Pausing retains power/listening but serial
commands are refused while the CPU is stopped. Port conflicts are reported
without halting the emulated machine.

Communicator's 20-byte framed requests are serialized through a Dart serial
stack. It performs the machine's actual echoed-character commands, with bytes
injected into SCI1 through worker input messages. Time-sensitive SCI1 output is
delivered independently of the 32 ms display refresh. The worker yields after
transmitting until the host has processed its serial reader and queued any
reply; this preserves firmware handshake windows even at unrestricted speed.
Serial packets, display frames and the final worker result drain transmit
events exactly once, including actual UART baud metadata. Queued
serial input is not separately applied to the detached mirror while the worker
owns execution. Thus reads and writes are handled by firmware rather than a
host-side memory shortcut.

Only one client can drive the sequential protocol. Disconnecting cancels its
pending serial waits and discards queued requests before accepting another
session. Input buffers and request queues are bounded. The relay requires no
Node.js runtime, third-party serial driver or neighboring source checkout.
It does not advertise automated firmware-upload capabilities.

## Source provenance

The emulator implementation was copied from the local `sim_h83003` checkout,
originally at `D:\Code\sim_h83003`, and retains its source comments. This project
does not infer an upstream license grant where no license was supplied; verify
the emulator's licensing with its owner before redistributing this application.
The Dart relay protocol and serial stack also originate from `sim_h83003`'s
`emb_protocol.dart` and `emb_relay.dart`, adapted for managed desktop lifecycle
and current Communicator protocol compatibility.

The machine photograph, application icon and visual design originate from
EmbroideryCommunicator, originally at `D:\Code\EmbroideryCommunicator`. Its
Apache-2.0 license is retained in the repository's `LICENSE` file. The application
shell is newly implemented around those visual conventions rather than copying
its serial/network session implementation.

Firmware, service manuals, memory dumps and reconstruction projects are not
included. The user supplies an image they are entitled to use. Runtime operation
is local and does not upload that image.
