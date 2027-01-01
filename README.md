# KK6D V1.0 — DIY six-axis 3D controller

[English build manual (PDF)](Documentation/KK6D_V1_Manual_EN.pdf) · [Polska instrukcja (PDF)](Documentation/KK6D_V1_Instrukcja_PL.pdf) · [Licencja / License](LICENSE.txt)  · [Printables – 3D models](https://www.printables.com/model/1996150-kk6d-v10-diy-magnetic-6-dof-3d-mouse-for-cad) · [Pinterest – Project gallery](https://www.pinterest.com/kultys79/)

![KK6D V1.0 – retouched prototype photograph](Documentation/KK6D_cover.png)

KK6D is a 3D-printable magnetic controller for navigating 3D models. V1.0 is a working DIY prototype tested with Autodesk Fusion on Windows.

## Features

- Six degrees of freedom: three translations (TX, TY, TZ) and three rotations (RX, RY, RZ).
- Raspberry Pi Pico 2, three TLV493D magnetic sensors and a PCA9548A I²C multiplexer (HW-617).
- USB connection, English/Polish KK6D Live application, Fusion add-in and live axis diagnostics.
- Three physical buttons: F1 (sensor zero), HOME (isometric view / fit), F2 (rotation lock).
- Independently switchable RZ and TZ outputs.

## Build your own

1. Read the build manual for the complete parts list, 3D printing settings, assembly, magnet orientation and wiring.
2. Print the parts in [STL](STL/). Filenames with `x3` require three copies. Optional [3MF](3MF/) files provide two-colour covers.
3. Assemble and wire the hardware following the manual and [wiring diagrams](Documentation/).
4. Install CircuitPython and the required libraries for Pico 2, then copy [code.py](Software/Pico/code.py) onto CIRCUITPY.
5. On Windows run [START.cmd](Software/Live/START.cmd), choose the COM port, connect and click **Zero** with the knob released. Install and start the [Fusion add-in](Software/Fusion/) according to the manual.

## Important notes

- The calibration profile in V1.0 was measured on the author's own prototype. New builds may need individual calibration. Zero compensates the resting position; it does not learn all six axes.
- The [diagnostic tools](Diagnostics/) record raw data for movement and twist. They do not automatically generate a new calibration profile.
- The final split USB frame design has not yet been verified by a complete print test. The rest of the functioning prototype is shown above.
- Fusion on Windows has been tested. Compatibility with other CAD applications is not claimed for this release.

## License and improvements

Free to build, use personally or professionally, modify and share without charge under the terms in [LICENSE.txt](LICENSE.txt). Selling KK6D project files, printed parts, kits, finished devices or their derivatives requires prior written permission from the rights holder.

Improvements, remixes and bug reports are welcome through GitHub Issues and pull requests. Please identify changes and give credit to the KK6D project.

---

**PL:** Projekt manipulatora 3D KK6D. Zacznij od [polskiej instrukcji montażu](Documentation/KK6D_V1_Instrukcja_PL.pdf) lub [START_TUTAJ_PL.txt](START_TUTAJ_PL.txt). Dozwolone jest korzystanie prywatne i zawodowe, modyfikowanie oraz bezpłatne udostępnianie zgodnie z licencją. Sprzedaż wymaga uprzedniej pisemnej zgody.
