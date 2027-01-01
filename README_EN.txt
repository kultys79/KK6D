KK6D V1.0 — DIY six-axis 3D controller
====================================

Start with Documentation/KK6D_V1_Manual_EN.pdf.
The manual covers the parts list, printing, assembly, wiring diagrams,
magnet polarity and software setup.
Polish manual: Documentation/KK6D_V1_Instrukcja_PL.pdf.

CONTENTS
STL — complete print-ready models; x3 means three copies.
3MF — two-colour P11 and P12 models.
Software — Pico 2 firmware, KK6D Live (English/Polish), Fusion add-in.
Documentation — both manuals, wiring diagrams and editable draw.io files.
Diagnostics — optional raw CSV data collectors (Polish UI).
              They do not automatically generate a calibration profile.

PRINT AND ASSEMBLY
Use the supplied print orientations. P01 and P12 form the split USB
port frame. Import white lettering as parts of the matching cover
or use the supplied 3MF models. The P14 ring is optional; remove it
if it restricts motion. The complete split USB frame still requires
a print test.

SETUP
1. Install CircuitPython for Pico 2 and the Adafruit libraries as
   described in the PDF.
2. Copy Software/Pico/code.py to CIRCUITPY.
3. Run Software/Live/START.cmd on Windows, select Pico's COM port,
   connect and click Zero with the knob released.
4. Run the Fusion add-in from Software/Fusion and enable Send to
   Fusion 360 and the button functions in Live.
F1 = sensor zero, HOME = isometric view / fit, F2 = rotation lock.
RZ and TZ can be disabled independently.

CALIBRATION
The supplied reference profile is intended for the sensor and magnet
layout shown in the manual. Check each motion and the signed readings.
Mechanical and magnetic differences may require a new profile.
Zero compensates the resting position; it does not learn all six axes.
