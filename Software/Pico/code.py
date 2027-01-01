"""Manipulator 3D – diagnostyka V0.2 (CircuitPython, Raspberry Pi Pico 2).
Zapisz jako code.py w katalogu glownym CIRCUITPY.
Biblioteki: adafruit_tca9548a, adafruit_tlv493d, adafruit_bus_device.
Pico 2: GP4 SDA, GP5 SCL; TCA9548A 0x70; TLV493D 0x5E na CH0,1,2.
Dane: CSV, milisekundy od startu i 9 skladowych pola w mT.
Nie wymaga magnesow do skanowania. Brak HID i kalibracji. Dodatkowe rekordy # BTN z maska 1=F1, 2=HOME, 4=F2.
Przyciski aktywne stanem niskim: GP6/GP7/GP8 do GND.
"""
import time
import board
import busio
import digitalio

try:
    import adafruit_tca9548a
    import adafruit_tlv493d
except ImportError as exc:
    while True:
        print("# Brak biblioteki w CIRCUITPY/lib:", exc)
        print("# Skopiuj adafruit_tca9548a, adafruit_tlv493d, adafruit_bus_device.")
        time.sleep(3)

CHANNELS = (0, 1, 2)
TCA_ADDR = 0x70
SENSOR_ADDR = 0x5E
PERIOD_S = 0.1

# Buttons are read with internal pull-ups. Poll between sensor frames, not
# only at 10 Hz. Keep machine-readable sensor CSV unchanged.
POLL_S = 0.005
DEBOUNCE_S = 0.025
BTN_HEARTBEAT_S = 0.100

class Buttons:
    def __init__(self):
        self.pins = []
        for gpio in (board.GP6, board.GP7, board.GP8):
            pin = digitalio.DigitalInOut(gpio)
            pin.switch_to_input(pull=digitalio.Pull.UP)
            self.pins.append(pin)
        now = time.monotonic()
        self.raw = [not pin.value for pin in self.pins]
        self.stable = self.raw[:]
        self.changed_at = [now] * 3
        self.last_sent = None

    def poll(self):
        now = time.monotonic()
        changed = False
        for i, pin in enumerate(self.pins):
            value = not pin.value
            if value != self.raw[i]:
                self.raw[i] = value
                self.changed_at[i] = now
            elif value != self.stable[i] and now - self.changed_at[i] >= DEBOUNCE_S:
                self.stable[i] = value
                changed = True
        if changed or self.last_sent is None or now - self.last_sent >= BTN_HEARTBEAT_S:
            mask = sum((1 << i) for i in range(3) if self.stable[i])
            print("# BTN,%d" % mask)
            self.last_sent = now

    def wait_until(self, deadline):
        while True:
            self.poll()
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return
            time.sleep(min(POLL_S, remaining))

def scan(bus):
    while not bus.try_lock():
        time.sleep(0.001)
    try:
        return bus.scan()
    finally:
        bus.unlock()

def print_addresses(addresses):
    return " ".join("0x%02X" % a for a in addresses) or "(brak)"

def start():
    buttons = Buttons()
    buttons.poll()
    # 100 kHz: conservative speed for initial wiring.
    i2c = busio.I2C(board.GP5, board.GP4, frequency=100000)
    while True:
        try:
            addresses = scan(i2c)
            print("# Magistrala GP4/GP5:", print_addresses(addresses))
            if TCA_ADDR in addresses:
                break
            print("# Nie wykryto TCA9548A 0x70; sprawdz zasilanie, A0-A2, RST, SDA, SCL.")
        except OSError as exc:
            print("# Blad magistrali:", exc)
        buttons.wait_until(time.monotonic() + 2)

    mux = adafruit_tca9548a.TCA9548A(i2c, address=TCA_ADDR)
    sensors = []
    statuses = []
    for ch in CHANNELS:
        try:
            channel = mux[ch]
            found = scan(channel)
            print("# CH%d I2C:" % ch, print_addresses([a for a in found if a != TCA_ADDR]))
            # Let the vendor driver initialise the sensor; only this channel is selected.
            sensor = adafruit_tlv493d.TLV493D(channel, address=SENSOR_ADDR)
            _ = sensor.magnetic
            sensors.append(sensor)
            statuses.append("CH%d OK" % ch)
        except (OSError, RuntimeError, ValueError) as exc:
            sensors.append(None)
            statuses.append("CH%d BLAD: %s" % (ch, exc))

    print("# " + " | ".join(statuses))
    print("ms,S1_X_mT,S1_Y_mT,S1_Z_mT,S2_X_mT,S2_Y_mT,S2_Z_mT,S3_X_mT,S3_Y_mT,S3_Z_mT")
    t0 = time.monotonic()
    next_sample = t0
    count = 0
    while True:
        buttons.poll()
        fields = []
        for sensor in sensors:
            buttons.poll()
            if sensor is None:
                fields.extend(["nan"] * 3)
                continue
            try:
                # Vendor library reports microteslas, convert to milliteslas.
                fields.extend("%.3f" % (x / 1000.0) for x in sensor.magnetic)
            except (OSError, RuntimeError, ValueError) as exc:
                fields.extend(["nan"] * 3)
                if count % 10 == 0:
                    print("# Blad odczytu:", exc)
        print(str(int((time.monotonic() - t0) * 1000)) + "," + ",".join(fields))
        count += 1
        if count % 50 == 0:
            print("# " + " | ".join(statuses))
        next_sample += PERIOD_S
        now = time.monotonic()
        if next_sample < now:
            next_sample = now
        else:
            buttons.wait_until(next_sample)

start()
