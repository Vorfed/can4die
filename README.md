# CAN4DIE

A simple Bash menu tool for working with a CAN bus on Linux. It wraps `can-utils` and `iproute2` commands into an interactive terminal menu.

## Screenshot

<img width="437" height="467" alt="image" src="https://github.com/user-attachments/assets/908312d0-6cfe-4328-bcfa-070347d1de7b" />

## Features

- Bring the interface up/down at 250k or 500k bitrate
- Sniff and log CAN traffic
- Replay a candump log
- Random / sequential fuzzing with wildcard payload patterns
- DoS flood via `cangen`
- Background tasks that send a frame on a repeating interval
- Toggleable color output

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

The script brings `can0` up at 500k on start. Everything else is chosen from the menu. `Ctrl+C` stops a running action (sniff, dump, replay, fuzz, DoS) and returns to the menu.

## Configuration

Edit these at the top of the script if needed:

```bash
IFACE="can0"
GLOBAL_DLC=8
LAST_BITRATE=500000
```

## License

MIT
