#!/bin/bash
# ==============================================================================
# CAN4DIE - CAN Bus Fuzzing & Manipulation Tool
# ==============================================================================

# Colors (1 = on, 0 = off)
COLORS_ENABLED=0
RED=''
GREEN=''
YELLOW=''
CYAN=''
NC='' # No Color

# Persistent config file for user preferences (color toggle)
CONFIG_FILE="$HOME/.can4dierc"

function apply_colors() {
    if [ "$COLORS_ENABLED" -eq 1 ]; then
        RED='\033[0;31m'
        GREEN='\033[0;32m'
        YELLOW='\033[1;33m'
        CYAN='\033[0;36m'
        NC='\033[0m'
    else
        RED=''
        GREEN=''
        YELLOW=''
        CYAN=''
        NC=''
    fi
}

function load_color_preference() {
    if [ -f "$CONFIG_FILE" ]; then
        local saved
        saved=$(grep -m 1 '^COLORS_ENABLED=' "$CONFIG_FILE" 2>/dev/null | cut -d= -f2)
        if [[ "$saved" == "0" || "$saved" == "1" ]]; then
            COLORS_ENABLED="$saved"
        fi
    fi
}

function save_color_preference() {
    echo "COLORS_ENABLED=$COLORS_ENABLED" > "$CONFIG_FILE" 2>/dev/null
}

function toggle_colors() {
    if [ "$COLORS_ENABLED" -eq 1 ]; then
        COLORS_ENABLED=0
        apply_colors
        save_color_preference
        echo -e "[*] Terminal colors disabled."
    else
        COLORS_ENABLED=1
        apply_colors
        save_color_preference
        echo -e "${GREEN}[+] Terminal colors enabled.${NC}"
    fi
    sleep 1
}

load_color_preference
apply_colors

# Settings
IFACE="can0"
DOS_DLC=8
LAST_BITRATE=500000
declare -A BG_TASKS

# ==============================================================================
# Startup Checks
# ==============================================================================

# Must run as root
if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}[!] Please run as root (sudo ./can4die.sh).${NC}"
    exit 1
fi

# Check required tools
command -v ip >/dev/null 2>&1 || {
    echo -e "${RED}[!] 'iproute2' (ip command) is required but not installed. Aborting.${NC}";
    exit 1;
}
command -v cansend >/dev/null 2>&1 || {
    echo -e "${RED}[!] 'can-utils' is required but not installed. Please run: apt install can-utils${NC}";
    exit 1;
}

# Bring can0 up at 500k on startup
ip link set $IFACE down 2>/dev/null
ip link set $IFACE type can bitrate 500000 2>/dev/null
ip link set $IFACE up 2>/dev/null

# ==============================================================================
# UI
# ==============================================================================

function get_iface_status() {
    local status=$(ip -details link show $IFACE 2>/dev/null)
    if [[ $status == *"state UP"* ]]; then
        # Read bitrate from ip output
        local bitrate=$(echo "$status" | grep -oP 'bitrate \K\d+' 2>/dev/null)
        if [ -z "$bitrate" ]; then
            # Fallback if grep -P is not supported
            bitrate=$(echo "$status" | grep "bitrate" | awk '{print $2}')
        fi

        if [ -n "$bitrate" ]; then
            echo -e "${GREEN}UP (${bitrate} bps)${NC}"
        else
            echo -e "${GREEN}UP (bitrate unknown)${NC}"
        fi
    else
        echo -e "${RED}DOWN${NC}"
    fi
}

function show_banner() {
    clear
    echo -e "${CYAN}"
    cat << "EOF"
  ____    _    _   _ _  _   ____ ___ _____
 / ___|  / \  | \ | | || | |  _ \_ _| ____|
| |     / _ \ |  \| | || |_| | | | ||  _|
| |___ / ___ \| |\  |__   _| |_| | || |___
 \____/_/   \_\_| \_|  |_| |____/___|_____|
EOF
    echo -e "${NC}"
    echo -e "${YELLOW}CAN Bus Fuzzing & Manipulation Tool${NC}"
    echo "------------------------------------------------"
    echo -e "Interface: ${CYAN}${IFACE}${NC} | Status: $(get_iface_status)"
    echo "------------------------------------------------"

    if [ ${#BG_TASKS[@]} -gt 0 ]; then
        echo -e "${GREEN}--- Active Background Tasks ---${NC}"
        for pid in "${!BG_TASKS[@]}"; do
            if kill -0 $pid 2>/dev/null; then
                echo -e "PID: ${CYAN}$pid${NC} | Info: ${BG_TASKS[$pid]}"
            else
                unset BG_TASKS[$pid]
            fi
        done
        echo "------------------------------------------------"
    fi
}

# ==============================================================================
# Fuzzing
# ==============================================================================

# Replace '.' wildcards with random or sequential hex digits
function generate_data_frame() {
    local pattern="$1"
    local mode="$2"
    local seq_hex_str="$3"
    local result=""

    if [ "$mode" == "random" ]; then
        local rand_nib=""
        for (( i=0; i<${#pattern}; i++ )); do
            local ch="${pattern:$i:1}"
            if [ "$ch" == "." ]; then
                printf -v rand_nib "%X" $((RANDOM % 16))
                result="${result}${rand_nib}"
            else
                result="${result}${ch}"
            fi
        done
    else
        local seq_idx=0
        for (( i=0; i<${#pattern}; i++ )); do
            local ch="${pattern:$i:1}"
            if [ "$ch" == "." ]; then
                result="${result}${seq_hex_str:$seq_idx:1}"
                seq_idx=$((seq_idx + 1))
            else
                result="${result}${ch}"
            fi
        done
    fi
    echo "$result"
}

# Ask the user for a DLC (0-8). Returns the chosen DLC via stdout, or
# an empty string if empty input is allowed and given.
function prompt_dlc() {
    local prompt_text="$1"
    local default_val="$2"
    local allow_empty="$3"
    local user_val=""

    while true; do
        read -p "$prompt_text" user_val
        if [ -z "$user_val" ]; then
            if [ "$allow_empty" == "yes" ]; then
                echo ""
                return
            fi
            user_val="$default_val"
        fi

        if [[ "$user_val" =~ ^[0-8]$ ]]; then
            echo "$user_val"
            return
        else
            echo -e "${RED}[!] Invalid input. Must be between 0 and 8.${NC}" >&2
        fi
    done
}

# Ask the user for a payload pattern that matches a known DLC.
function prompt_pattern_for_dlc() {
    local dlc="$1"
    local expected_len=$((dlc * 2))
    local pattern=""

    while true; do
        read -p "Enter Data Pattern (use . per nibble, e.g., AABBC... or AA..BB..) [empty = full fuzz]: " pattern
        if [ -z "$pattern" ]; then
            pattern=""
            for ((i=0; i<dlc; i++)); do
                pattern="${pattern}.."
            done
        fi

        if [ ${#pattern} -ne $expected_len ]; then
            echo -e "${RED}[!] Pattern length (${#pattern} chars) does not match DLC ($dlc -> $expected_len chars). Please try again.${NC}"
        elif ! [[ "$pattern" =~ ^[0-9a-fA-F.]*$ ]]; then
            echo -e "${RED}[!] Invalid pattern. Use only Hex characters (0-9, A-F) and '.' wildcards.${NC}"
        else
            echo "$pattern"
            return
        fi
    done
}

# Ask the user for a payload pattern when no DLC has been set yet.
# The DLC is derived from the pattern length (echoed as "pattern|dlc").
function prompt_pattern_free() {
    local pattern=""

    while true; do
        read -p "Enter Data Pattern (use . per nibble, e.g., AABBC... or AA..BB..): " pattern
        if [ -z "$pattern" ]; then
            echo -e "${RED}[!] Pattern cannot be empty when DLC is not set. Please try again.${NC}"
        elif ! [[ "$pattern" =~ ^[0-9a-fA-F.]+$ ]]; then
            echo -e "${RED}[!] Invalid pattern. Use only Hex characters (0-9, A-F) and '.' wildcards.${NC}"
        elif [ $(( ${#pattern} % 2 )) -ne 0 ]; then
            echo -e "${RED}[!] Pattern length (${#pattern} chars) must be even (2 chars per byte). Please try again.${NC}"
        elif [ ${#pattern} -gt 16 ]; then
            echo -e "${RED}[!] Pattern length (${#pattern} chars) exceeds maximum CAN DLC (8 bytes -> 16 chars). Please try again.${NC}"
        else
            echo "${pattern}|$(( ${#pattern} / 2 ))"
            return
        fi
    done
}

# Fuzz CAN Bus menu
function fuzzing_engine() {
    echo -e "\n${GREEN}--- Fuzz CAN Bus ---${NC}"
    echo "[1] Random Fuzzing (Random IDs & Random Payload)"
    echo "[2] Sequential Fuzzing (Iterative IDs & Sequential Payload)"
    echo "[3] Return to Main Menu"
    read -p "Select logic: " f_opt

    if [[ "$f_opt" != "1" && "$f_opt" != "2" ]]; then
        return
    fi

    local mode="random"
    if [ "$f_opt" == "2" ]; then
        mode="seq"
    fi

    local start_id=""
    local start_dec=0
    while true; do
        read -p "Enter start ID (Hex, e.g., 000) [000]: " start_id
        start_id=${start_id:-000}
        if [[ "$start_id" =~ ^[0-9a-fA-F]+$ ]]; then
            start_dec=$((16#$start_id))
            if [ $start_dec -gt 536870911 ]; then
                echo -e "${RED}[!] CAN ID exceeds 29-bit limit (1FFFFFFF).${NC}"
            else
                break
            fi
        else
            echo -e "${RED}[!] Invalid format. Please use only Hex characters (0-9, A-F).${NC}"
        fi
    done

    local end_id=""
    local end_dec=0
    while true; do
        read -p "Enter end ID (Hex, e.g., 7FF) [7FF]: " end_id
        end_id=${end_id:-7FF}
        if [[ "$end_id" =~ ^[0-9a-fA-F]+$ ]]; then
            end_dec=$((16#$end_id))
            if [ $end_dec -gt 536870911 ]; then
                echo -e "${RED}[!] CAN ID exceeds 29-bit limit (1FFFFFFF).${NC}"
            elif [ $end_dec -lt $start_dec ]; then
                echo -e "${RED}[!] End ID ($end_id) must be >= Start ID ($start_id).${NC}"
            else
                break
            fi
        else
            echo -e "${RED}[!] Invalid format. Please use only Hex characters (0-9, A-F).${NC}"
        fi
    done

    # Determine DLC and payload pattern. Random fuzzing always has a DLC
    # (default 8). Sequential fuzzing may leave DLC unset and derive it
    # from the pattern the user types instead.
    local dlc=""
    local pattern=""

    if [ "$mode" == "random" ]; then
        dlc=$(prompt_dlc "Enter DLC (0-8) [8]: " "8" "no")
        pattern=$(prompt_pattern_for_dlc "$dlc")
    else
        dlc=$(prompt_dlc "Enter DLC (0-8) [empty = detect from pattern]: " "" "yes")
        if [ -n "$dlc" ]; then
            pattern=$(prompt_pattern_for_dlc "$dlc")
        else
            local result
            result=$(prompt_pattern_free)
            pattern="${result%%|*}"
            dlc="${result##*|}"
        fi
    fi

    read -p "Enter delay between frames in ms (leave empty for max speed): " delay_ms
    local delay_sec=""
    if [ -n "$delay_ms" ]; then
        # Convert ms to seconds
        delay_sec=$(awk "BEGIN {print $delay_ms/1000}")
    fi

    echo -e "${YELLOW}[*] Starting Fuzzing on $IFACE (Press Ctrl+C to stop)${NC}"
    echo "Mode: $mode | Range: $start_id - $end_id | DLC: $dlc | Pattern: $pattern"

    local curr_id_dec=$start_dec
    local wc_count=0
    for (( i=0; i<${#pattern}; i++ )); do
        if [ "${pattern:$i:1}" == "." ]; then
            wc_count=$((wc_count + 1))
        fi
    done
    local seq_nibbles=()
    for (( i=0; i<wc_count; i++ )); do
        seq_nibbles+=(0)
    done
    local seq_done=0
    local sent_count=0
    local stop_fuzzing=0

    # Stop loop on Ctrl+C
    trap 'stop_fuzzing=1' INT

    while [ $stop_fuzzing -eq 0 ]; do
        local target_id=""
        local target_data=""

        if [ "$mode" == "random" ]; then
            # Pick random ID in range
            local range=$((end_dec - start_dec + 1))
            if [ $range -le 0 ]; then range=1; fi
            local rand_val=$(( (RANDOM << 15) | RANDOM ))
            local rand_id_dec=$(( (rand_val % range) + start_dec ))
            if [ $rand_id_dec -gt 2047 ]; then
                target_id=$(printf "%08X" $rand_id_dec)
            else
                target_id=$(printf "%03X" $rand_id_dec)
            fi

            target_data=$(generate_data_frame "$pattern" "random" "")
        else
            local seq_hex_str=""
            local nib_hex=""
            for n in "${seq_nibbles[@]}"; do
                printf -v nib_hex "%X" "$n"
                seq_hex_str="${seq_hex_str}${nib_hex}"
            done

            # Format current sequential ID
            if [ $curr_id_dec -gt 2047 ]; then
                target_id=$(printf "%08X" $curr_id_dec)
            else
                target_id=$(printf "%03X" $curr_id_dec)
            fi
            target_data=$(generate_data_frame "$pattern" "seq" "$seq_hex_str")
        fi

        if [ $stop_fuzzing -ne 0 ]; then
            break
        fi

        # Send CAN frame
        cansend "$IFACE" "${target_id}#${target_data}"
        echo -e "${CYAN}[->] Sent: ${target_id}#${target_data}${NC}"
        sent_count=$((sent_count + 1))

        if [ "$mode" == "seq" ]; then
            if [ $wc_count -gt 0 ]; then
                local carry=1
                for (( i=wc_count-1; i>=0; i-- )); do
                    seq_nibbles[$i]=$(( seq_nibbles[$i] + 1 ))
                    if [ ${seq_nibbles[$i]} -gt 15 ]; then
                        seq_nibbles[$i]=0
                    else
                        carry=0
                        break
                    fi
                done
                if [ $carry -eq 1 ]; then
                    curr_id_dec=$((curr_id_dec + 1))
                fi
            else
                curr_id_dec=$((curr_id_dec + 1))
            fi

            if [ $curr_id_dec -gt $end_dec ]; then
                seq_done=1
                break
            fi
        fi

        # Wait between frames if delay is set
        if [ $stop_fuzzing -eq 0 ] && [ -n "$delay_sec" ]; then
            sleep "$delay_sec"
        fi
    done

    # Restore Ctrl+C behavior
    trap - INT
    if [ $stop_fuzzing -ne 0 ]; then
        echo -e "\n${YELLOW}[*] Fuzzing stopped by user.${NC}"
    elif [ $seq_done -ne 0 ]; then
        echo -e "\n${GREEN}[+] Sequential fuzzing complete (${sent_count} frames sent).${NC}"
    fi
    sleep 1
}

# ==============================================================================
# Menu Actions
# ==============================================================================

function set_can_up_250k() {
    echo -e "${YELLOW}[*] Setting $IFACE UP with 250k bitrate...${NC}"
    ip link set $IFACE down 2>/dev/null
    ip link set $IFACE type can bitrate 250000 2>/dev/null
    ip link set $IFACE up 2>/dev/null
    if [ $? -eq 0 ]; then
        LAST_BITRATE=250000
        echo -e "${GREEN}[+] Interface $IFACE is UP at 250k.${NC}"
    else
        echo -e "${RED}[!] Failed to configure $IFACE.${NC}"
    fi
    sleep 1
}

function set_can_up_500k() {
    echo -e "${YELLOW}[*] Setting $IFACE UP with 500k bitrate...${NC}"
    ip link set $IFACE down 2>/dev/null
    ip link set $IFACE type can bitrate 500000 2>/dev/null
    ip link set $IFACE up 2>/dev/null
    if [ $? -eq 0 ]; then
        LAST_BITRATE=500000
        echo -e "${GREEN}[+] Interface $IFACE is UP at 500k.${NC}"
    else
        echo -e "${RED}[!] Failed to configure $IFACE.${NC}"
    fi
    sleep 1
}

function change_can_interface() {
    echo -e "\n${GREEN}--- Change CAN Interface ---${NC}"
    read -p "Enter new interface name (current: $IFACE): " new_iface
    if [ -z "$new_iface" ]; then
        echo -e "${YELLOW}[*] No change made.${NC}"
        sleep 1
        return
    fi

    IFACE="$new_iface"
    echo -e "${YELLOW}[*] Switching to interface $IFACE (bitrate ${LAST_BITRATE})...${NC}"
    ip link set "$IFACE" down 2>/dev/null
    ip link set "$IFACE" type can bitrate "$LAST_BITRATE" 2>/dev/null
    ip link set "$IFACE" up 2>/dev/null
    if [ $? -eq 0 ]; then
        echo -e "${GREEN}[+] Interface $IFACE is UP at ${LAST_BITRATE} bps.${NC}"
    else
        echo -e "${RED}[!] Could not bring $IFACE up automatically. Check that it exists (ip link show) and use option 3 to retry.${NC}"
    fi
    sleep 1
}

function dump_can_messages() {
    echo -e "\n${GREEN}--- Dump CAN Messages ---${NC}"
    echo -e "${YELLOW}[*] Starting candump on $IFACE. Logs will be saved to the current directory.${NC}"
    echo -e "${YELLOW}[*] Press Ctrl+C to stop logging and return to menu.${NC}"
    trap 'echo -e "\n${YELLOW}[*] Dump stopped.${NC}"; trap - INT; return' INT
    candump -l "$IFACE"
    trap - INT
    sleep 1
}

function sequence_dos() {
    echo -e "\n${GREEN}--- DOS over CAN ---${NC}"

    local dos_id=""
    local id_mode="i"
    local eff_flag=""
    while true; do
        read -p "Enter Target CAN ID (Hex, e.g., 123) [empty = incremental]: " dos_id
        if [ -z "$dos_id" ]; then
            id_mode="i"
            break
        elif [[ "$dos_id" =~ ^[0-9a-fA-F]+$ ]]; then
            local id_dec=$((16#$dos_id))
            if [ $id_dec -gt 536870911 ]; then
                echo -e "${RED}[!] CAN ID exceeds 29-bit limit (1FFFFFFF).${NC}"
            else
                id_mode="$dos_id"
                if [ $id_dec -gt 2047 ]; then
                    eff_flag="-e"
                fi
                break
            fi
        else
            echo -e "${RED}[!] Invalid format. Please use only Hex characters (0-9, A-F).${NC}"
        fi
    done

    # DLC for DOS frames is configurable per run, defaulting to (and
    # remembering) the last value used.
    DOS_DLC=$(prompt_dlc "Enter DLC for DOS frames (0-8) [${DOS_DLC}]: " "$DOS_DLC" "no")

    local dos_duration=""
    while true; do
        read -p "Enter DOS duration in seconds (leave empty for continuous): " dos_duration
        if [ -z "$dos_duration" ]; then
            break
        elif [[ "$dos_duration" =~ ^[0-9]+([.][0-9]+)?$ ]] && awk "BEGIN {exit !($dos_duration > 0)}"; then
            break
        else
            echo -e "${RED}[!] Invalid duration. Enter a positive number of seconds.${NC}"
        fi
    done

    local target_desc="Incremental"
    if [ "$id_mode" != "i" ]; then
        target_desc="$id_mode"
    fi
    local dur_desc="Continuous"
    if [ -n "$dos_duration" ]; then
        dur_desc="${dos_duration}s"
    fi

    echo -e "${YELLOW}[*] Blasting sequential DOS frames on $IFACE (ID: $target_desc | DLC: $DOS_DLC | Duration: $dur_desc)...${NC}"
    echo -e "${YELLOW}[*] Press Ctrl+C to stop.${NC}"

    local stop_dos=0
    trap 'stop_dos=1' INT

    local rc=0
    if [ -n "$dos_duration" ]; then
        timeout "${dos_duration}s" cangen "$IFACE" $eff_flag -g 0 -p 10 -i -I "$id_mode" -D i -L "$DOS_DLC"
        rc=$?
    else
        cangen "$IFACE" $eff_flag -g 0 -p 10 -i -I "$id_mode" -D i -L "$DOS_DLC"
        rc=$?
    fi

    trap - INT
    if [ $stop_dos -ne 0 ] || [ $rc -eq 130 ]; then
        echo -e "\n${YELLOW}[*] DOS stopped by user.${NC}"
    elif [ -n "$dos_duration" ] && [ $rc -eq 124 ]; then
        echo -e "\n${GREEN}[+] DOS finished (${dos_duration}s elapsed).${NC}"
    elif [ $rc -ne 0 ]; then
        echo -e "\n${RED}[!] cangen exited with error (code $rc). Ensure $IFACE is UP.${NC}"
    fi
    sleep 1
}

function sniff_can_bus() {
    echo -e "\n${GREEN}--- Sniff CAN Bus ---${NC}"
    echo -e "${YELLOW}[*] Starting cansniffer on $IFACE. Press Ctrl+C to return.${NC}"
    trap 'echo -e "\n${YELLOW}[*] Sniffer stopped.${NC}"; trap - INT; return' INT
    cansniffer -c "$IFACE"
    trap - INT
    sleep 1
}

function is_iface_up() {
    local status
    status=$(ip -details link show "$IFACE" 2>/dev/null)
    [[ "$status" == *"state UP"* ]]
}

function toggle_can_iface() {
    if is_iface_up; then
        echo -e "${YELLOW}[*] Turning OFF $IFACE...${NC}"
        ip link set "$IFACE" down 2>/dev/null
        if [ $? -eq 0 ]; then
            echo -e "${GREEN}[+] Interface $IFACE is DOWN.${NC}"
        else
            echo -e "${RED}[!] Failed to bring down $IFACE.${NC}"
        fi
    else
        echo -e "${YELLOW}[*] Turning ON $IFACE...${NC}"
        ip link set "$IFACE" up 2>/dev/null
        if [ $? -ne 0 ]; then
            ip link set "$IFACE" type can bitrate "$LAST_BITRATE" 2>/dev/null
            ip link set "$IFACE" up 2>/dev/null
        fi
        if [ $? -eq 0 ]; then
            echo -e "${GREEN}[+] Interface $IFACE is UP.${NC}"
        else
            echo -e "${RED}[!] Failed to bring up $IFACE.${NC}"
        fi
    fi
    sleep 1
}

function replay_can() {
    echo -e "\n${GREEN}--- Replay CAN Log ---${NC}"
    # Allow tab completion for file path
    read -e -p "Enter path to the CAN log file (e.g., candump-YYYY-MM-DD.log): " logfile
    if [ -f "$logfile" ]; then
        local frame_lines=()
        mapfile -t frame_lines < <(awk '/^\(/ {print NR}' "$logfile")
        local total_lines
        total_lines=$(wc -l < "$logfile")
        local sent_idx=0
        local current_line=0
        local stop_replay=0

        echo -e "${YELLOW}[*] Replaying log $logfile on $IFACE...${NC}"
        echo -e "${YELLOW}[*] Press Ctrl+C to stop replay prematurely and see the current line.${NC}"

        trap 'stop_replay=1' INT
        exec 3< <(
            if command -v stdbuf >/dev/null 2>&1; then
                stdbuf -oL canplayer -v -I "$logfile"
            else
                canplayer -v -I "$logfile"
            fi
        )
        local cp_pid=$!

        while [ $stop_replay -eq 0 ] && IFS= read -r line <&3; do
            if [[ "$line" == ">>>>>>>>>"* ]] || [[ "$line" == "added "* ]]; then
                continue
            fi
            if [ "$sent_idx" -lt "${#frame_lines[@]}" ]; then
                current_line=${frame_lines[$sent_idx]}
            fi
            sent_idx=$((sent_idx + 1))
            echo "$line"
        done
        exec 3<&-
        wait "$cp_pid" 2>/dev/null
        local rc=$?
        trap - INT

        if [ $stop_replay -ne 0 ] || [ $rc -eq 130 ]; then
            if [ "$current_line" -gt 0 ]; then
                echo -e "\n${YELLOW}[*] Replay halted at line ${current_line}/${total_lines} (sent ${sent_idx} frames).${NC}"
            else
                echo -e "\n${YELLOW}[*] Replay halted before sending any frame (line 0/${total_lines}).${NC}"
            fi
            local back_to_menu=0
            trap 'back_to_menu=1' INT
            echo -e "${YELLOW}[*] Press Ctrl+C again to return to main menu.${NC}"
            while [ $back_to_menu -eq 0 ]; do
                sleep 1
            done
            trap - INT
            return
        elif [ $rc -ne 0 ]; then
            echo -e "\n${RED}[!] Replay failed (canplayer exited with code $rc).${NC}"
        else
            echo -e "${GREEN}[+] Replay complete (${total_lines} lines).${NC}"
        fi
    else
        echo -e "${RED}[!] File not found: $logfile${NC}"
    fi
    sleep 2
}

function background_tasks() {
    echo -e "\n${GREEN}--- Start Background Task ---${NC}"
    local can_id=""
    while true; do
        read -p "Enter CAN ID (Hex, e.g., 1A2): " can_id
        if [ -z "$can_id" ]; then return; fi
        if [[ "$can_id" =~ ^[0-9a-fA-F]+$ ]]; then
            local id_dec=$((16#$can_id))
            if [ $id_dec -gt 536870911 ]; then
                echo -e "${RED}[!] CAN ID exceeds 29-bit limit (1FFFFFFF).${NC}"
            elif [ $id_dec -gt 2047 ]; then
                printf -v can_id "%08X" "$id_dec"
                break
            else
                printf -v can_id "%03X" "$id_dec"
                break
            fi
        else
            echo -e "${RED}[!] Invalid CAN ID. Please use only Hex characters (0-9, A-F).${NC}"
        fi
    done

    local can_data=""
    while true; do
        read -p "Enter Data (Hex, e.g., AABBCC): " can_data
        if [ -z "$can_data" ]; then
            break
        elif ! [[ "$can_data" =~ ^[0-9a-fA-F]+$ ]]; then
            echo -e "${RED}[!] Invalid Data. Please use only Hex characters (0-9, A-F).${NC}"
        elif [ $(( ${#can_data} % 2 )) -ne 0 ]; then
            echo -e "${RED}[!] Data length (${#can_data} chars) must be even (2 chars per byte).${NC}"
        elif [ ${#can_data} -gt 16 ]; then
            echo -e "${RED}[!] Data length (${#can_data} chars) exceeds 8 bytes (16 chars).${NC}"
        else
            can_data="${can_data^^}"
            break
        fi
    done

    local interval_ms=""
    while true; do
        read -p "Enter Interval in ms [1000]: " interval_ms
        interval_ms=${interval_ms:-1000}
        if [[ "$interval_ms" =~ ^[0-9]+([.][0-9]+)?$ ]] && awk "BEGIN {exit !($interval_ms > 0)}"; then
            break
        else
            echo -e "${RED}[!] Invalid interval. Enter a positive number in ms.${NC}"
        fi
    done

    local delay_sec=$(awk "BEGIN {print $interval_ms/1000}")

    (
        while true; do
            cansend "$IFACE" "${can_id}#${can_data}" 2>/dev/null
            sleep "$delay_sec"
        done
    ) &

    local pid=$!
    BG_TASKS[$pid]="$IFACE | ID: $can_id | Data: $can_data | Interval: ${interval_ms}ms"
    echo -e "${GREEN}[+] Background task started with PID $pid${NC}"
    sleep 1
}

function kill_tasks() {
    echo -e "\n${GREEN}--- Kill Background Tasks ---${NC}"
    if [ ${#BG_TASKS[@]} -eq 0 ]; then
        echo -e "${YELLOW}[*] No active background tasks to kill.${NC}"
        sleep 2
        return
    fi

    read -p "Enter PID to kill (or type 'all'): " kpid
    if [ "${kpid,,}" == "all" ]; then
        for pid in "${!BG_TASKS[@]}"; do
            kill -9 $pid 2>/dev/null
            unset BG_TASKS[$pid]
        done
        echo -e "${GREEN}[+] All background tasks killed.${NC}"
    elif [ -n "${BG_TASKS[$kpid]}" ]; then
        kill -9 $kpid 2>/dev/null
        unset BG_TASKS[$kpid]
        echo -e "${GREEN}[+] Task $kpid successfully terminated.${NC}"
    else
        echo -e "${RED}[!] PID not found in active tasks list.${NC}"
    fi
    sleep 2
}

function reboot_system() {
    echo -e "${RED}[!] System is going down for reboot NOW!${NC}"
    sleep 1
    reboot
}

function cleanup() {
    for pid in "${!BG_TASKS[@]}"; do
        kill -9 $pid 2>/dev/null
    done
    echo -e "\n${GREEN}[+] CAN4DIE stopped cleanly. Goodbye!${NC}"
    exit 0
}

trap cleanup EXIT

# ==============================================================================
# Main Menu
# ==============================================================================

function main_menu() {
    while true; do
        show_banner
        echo -e "${GREEN}[1]${NC} Set CAN Interface UP with 250k"
        echo -e "${GREEN}[2]${NC} Set CAN Interface UP with 500k"
        if is_iface_up; then
            echo -e "${GREEN}[3]${NC} Turn OFF CAN Interface"
        else
            echo -e "${GREEN}[3]${NC} Turn ON CAN Interface"
        fi
        echo -e "${GREEN}[4]${NC} Change CAN Interface"
        echo -e "${GREEN}[5]${NC} Sniff CAN Bus"
        echo -e "${GREEN}[6]${NC} Dump CAN Messages"
        echo -e "${GREEN}[7]${NC} Replay CAN"
        echo -e "${GREEN}[8]${NC} Fuzz CAN Bus"
        echo -e "${GREEN}[9]${NC} DOS over CAN"
        echo -e "${GREEN}[10]${NC} Start Background Task"
        echo -e "${GREEN}[11]${NC} Kill Background Task(s)"
        echo -e "${GREEN}[12]${NC} Reboot System"
        echo -e "${GREEN}[13]${NC} Exit"
        local color_status="OFF"
        if [ "$COLORS_ENABLED" -eq 1 ]; then color_status="ON"; fi
        echo -e "${GREEN}[c]${NC} Toggle Colors (${CYAN}${color_status}${NC})"
        echo "------------------------------------------------"
        read -p "Select option: " main_opt

        case $main_opt in
            1) set_can_up_250k ;;
            2) set_can_up_500k ;;
            3) toggle_can_iface ;;
            4) change_can_interface ;;
            5) sniff_can_bus ;;
            6) dump_can_messages ;;
            7) replay_can ;;
            8) fuzzing_engine ;;
            9) sequence_dos ;;
            10) background_tasks ;;
            11) kill_tasks ;;
            12) reboot_system ;;
            13) break ;;
            c|C) toggle_colors ;;
            *) echo -e "${RED}[!] Invalid option. Try again.${NC}"; sleep 1 ;;
        esac
    done
}

# Start
main_menu
