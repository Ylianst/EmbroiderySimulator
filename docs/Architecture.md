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

## Embroidery module

`emulator/embroidery_module.dart` validates full 16 MiB SRMV01.48/SRMV03.01
images and creates a separate CPU with module boot/application flash. Captured
RAM and PC-card windows are omitted. Boot storage is 32 KiB mirrored across
128 KiB; the V1 application is 1 MiB mirrored across 2 MiB, while V3 uses
2 MiB. Aliases are materialized for direct instruction fetches and updated
when the flash model programs them. The sewing-machine data flash, keypad,
EEPROM, digital-input latch and motor are not attached to this board.

`emulator/hoop.dart` decodes X/Y phase writes on PADR/PBDR and drives active-low
P8 home sensors. Y's direction is inverted relative to X. The selected hoop
determines the Y sensor's three identification windows. Geometry and outline
dimensions are inherited inferences, not physical measurements. Resetting the
module forgets its phase indices without relocating the carriage.

One worker owns both CPUs while running. The controller pauses through the
existing acknowledgement path to attach, restart or detach a module, without
resetting the sewing machine or replacing its TCP listener. Relative cycle
origins are recorded at attachment; the newly reset module never catches up
through the machine's earlier execution history. Origins and board state
survive pause/resume and isolate transfer. Module-only restart establishes new
origins while preserving the hoop position.

The scheduler advances whichever CPU is behind. Native batches are capped at
128 states plus the final instruction, as well as each CPU's existing device
deadlines; MMIO and stepper writes still go through Dart. Both boards use one
extra external instruction-fetch state while connected, matching the reference
pair's timeout behavior. Detachment restores the machine's previous setting.
Standalone native batching is unchanged. Serial timing retains the shared
SCI model's existing approximation: receive may become visible up to one
character early, because transmit callbacks fire at character start.

SCI0 hooks forward bytes directly to the opposite receiver and retain machine
transmit events for diagnostics. No serial bytes are routed through display
frames to reach the other CPU. SCI1 continues to use the host relay, and its
acknowledgement wait freezes the entire pair. Hooks are installed inside the
worker and removed before returning both CPUs; native memory backing is also
disposed before isolate transfer. A halt on either side stops the pair and
identifies the failing processor.

Module display frames contain detached position, sensor, movement and link
statistics. Hoop-selection/clear-trace inputs use the acknowledged worker input
path. Loading errors are reported separately without stopping a healthy sewing
machine. Power-off, machine image replacement, cold restart and shutdown discard
the module session; its image selection remains separate from its powered state.
The last module-image path is a separate application preference and never causes
automatic launch.

The Embroidery tab can move into a `desktop_multi_window` window with its own
Flutter engine. `state/embroidery_window.dart` mirrors display frames, module
state and appearance over window method channels, polling at 50 ms intervals
without overlapping requests. Module actions are forwarded to the main
window's existing controller; the secondary engine never boots another CPU or
opens its own TCP listener. Closing the secondary window restores the tab
without disconnecting the module. On Windows, secondary windows use a normal
window close, not `windowManager.destroy()`, which quits the application's
message loop. The runners register plugins in each secondary engine, and
`window_manager` 0.5.2 supplies the per-engine Windows plugin state required for
safe multi-window use.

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

The module stepper/sensor decode, phase tables and inferred hoop dimensions are
adapted from the local `sim_embroiderymodule/lib/hoop.dart`. Its `images.dart`
and paired entry point document the firmware pairing check and board setup;
`sim_h83003/lib/cpu_pair.dart` supplies the direct-SCI, cycle-coordinated
reference design. These are vendored/adapted locally, not runtime path
dependencies. The same upstream licensing caveat applies.

The machine photograph, application icon and visual design originate from
EmbroideryCommunicator, originally at `D:\Code\EmbroideryCommunicator`. Its
Apache-2.0 license is retained in the repository's `LICENSE` file. The application
shell is newly implemented around those visual conventions rather than copying
its serial/network session implementation.

Firmware, service manuals, memory dumps and reconstruction projects are not
included. The user supplies an image they are entitled to use. Runtime operation
is local and does not upload that image.
