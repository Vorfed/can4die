# CAN4DIE

A simple Bash menu tool for working with a CAN bus on Linux. It wraps `can-utils` and `iproute2` commands into an interactive terminal menu.

## Screenshot

<img width="437" height="467" alt="image" src="https://github.com/user-attachments/assets/908312d0-6cfe-4328-bcfa-070347d1de7b" />

## Features

- Bring the interface up/down at 250k or 500k bitrate
- Change the CAN interface at runtime (not locked to `can0`)
- Sniff and log CAN traffic
- Replay a candump log, with live progress and the ability to resume from where you stopped
- Random / sequential fuzzing with wildcard payload patterns
- DoS flood via `cangen`, with a configurable DLC remembered between runs
- Background tasks that send a frame on a repeating interval
- Toggleable color output, saved to `~/.can4dierc`

## Requirements

- Linux with a CAN interface (real or `vcan`)
- Root privileges
- `can-utils` and `iproute2`

```bash
sudo apt install can-utils iproute2
```

## Usage

```bash
chmod +x can4die.sh
sudo ./can4die.sh
```

The script brings `can0` up at 500k on start. Everything else is chosen from the menu, including switching to a different interface. `Ctrl+C` stops a running action (sniff, dump, replay, fuzz, DoS) and returns to the menu.

## Configuration

Defaults at the top of the script if you want to change them:

```bash
IFACE="can0"
DOS_DLC=8
LAST_BITRATE=500000
```

Color preference persists across runs in `~/.can4dierc`.

## License

MIT
