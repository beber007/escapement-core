# The console over Bluetooth, on the ULX3S's ESP32

The ESP32 of the ULX3S passes the console between the FPGA and a web page, over
Bluetooth LE. It has the name and the service of the Pico W's console, so
[Escapement Forth's page](https://beber007.github.io/escapement-forth/) connects to it
in the same way. The [Forth of `sw/forth`](../sw/forth/README.md) runs on the SoC, and
knows nothing of the radio but one pin.

On 2026-12-30, on a ULX3S v3.1.8, from Chrome on a MacBook near the board. The
bitstream, with nextpnr's `--seed 2`, the Forth and the firmware were built from the sources
of the commit that added this directory, but for the firmware of the first trial:

- **A page that comes back.** After `34635804 output`, the pins of LEDs 1 to 6, a word
  toggled them every 100 ms. The page showed them, was closed, came back 29 s later and
  showed them again, the word having missed no run. The firmware was a variant,
  without the call to `Advertise` as a page leaves: `StayVisible` alone brought it back.
  With that commit's own firmware, this was not tried again.
- **The load**, with that commit's own firmware. After `34635804 output`, a word on each of
  the four periods for 45 s: `34635804 toggle` every 10 ms, `1 drop` every 1, 100 and
  1000 ms. That gave 10,018 bytes/s, 87 % of the UART. A test page asked for the trace and
  the slots each second, and received the session's 471,455 bytes, the lines typed before
  and after the 45 s among them. A script read the same output on the USB port, its DTR
  released so that Bluetooth kept the console: the bytes were the same, and the page had
  them 19 ms later on the median and 51 at most. The page and the script are not in this
  repository. The Forth dropped no event. Past the UART's 11,520 bytes/s it drops some,
  and tells the page where; the ESP32 would tell nothing if its 32 KiB filled.

A connection that fails as it begins was not reproduced: `StayVisible` is for it.

## The wires

| FPGA | ESP32 | |
|---|---|---|
| `wifi_rxd`, K3 | GPIO 3, UART0's RX | the console's output; held low while the USB port's DTR is raised |
| `wifi_txd`, K4 | GPIO 1, UART0's TX | the console's input |
| `wifi_linked`, N3 | GPIO 27 (17 on a board v3.0.x) | high while a page is connected and listens |

The USB comes first: the console is over Bluetooth only while the USB port's DTR is
released ([`fpga/soc_link.v`](../fpga/soc_link.v)). A terminal raises it as it opens the
port, which disconnects a page that listens. OpenOCD leaves it raised once it quits:
`openFPGALoader -b ulx3s --detect` releases it ([fpga/README.md](../fpga/README.md), "The
console"). While no page listens, the FPGA does not listen to the ESP32, whose ROM
writes its log on the same line as it starts.

There is no pairing, as on the Pico W: anyone near can connect, and use the Forth.

The serial line has no flow control. If the radio is held up for more than 2.8 s, some of
the console's output is lost.

## Build

It needs [ESP-IDF](https://docs.espressif.com/projects/esp-idf/en/v6.1.1/esp32/get-started/),
v6.1.1 here:

```sh
. <ESP-IDF>/export.sh
idf.py -C esp32 -DLINKED_GPIO=27 build   # a board v3.1.x
idf.py -C esp32 -DLINKED_GPIO=17 build   # a board v3.0.x
```

The build directory keeps the pin last given: name it when the board changes.

## Load

The ESP32's flash is reached over the USB port, through the FPGA. For a v3.1.x:

1. `make -C fpga passthru-prog` loads a bitstream that wires the USB port to the ESP32,
   lost at power off.
2. **Keep what the ESP32 holds first.** Boards are shipped with a firmware there:
   `esptool --port PORT -b 230400 read-flash 0 ALL esp32-before.bin`, 13 minutes for the
   16 MB of the board here (2026-12-29). At 460,800 baud the read failed.
3. `idf.py -C esp32 -p PORT -b 230400 flash`.
4. `make -C fpga prog` puts the SoC back.

The ESP32 also shares the FPGA's JTAG pins. This firmware leaves them alone. The SoC's
bitstream lets the ESP32 start whatever it holds: if another firmware holds these pins, the
board can no longer be programmed over USB, and the jumper J3 turns the ESP32 off. What the
firmware of a new board does there was not tried.
