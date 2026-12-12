# Tonregler für macOS

**Deutsch** · [English](#english)

**Nur für macOS.** Lautstärke je App, direkt aus dem Dock: Ein Klick aufs Symbol klappt das Feld auf.

![Tonregler eingeklappt und mit ausgeklappter Ausgabewahl](bilder/tonregler.png)

*Bild mit Beispieldaten.*

## Funktionen
- Lautstärke je App von 0 bis 200 %, Einrasten bei 50, 100 und 150 %
- Gesamtregler, auch für Ausgänge ohne eigene Lautstärke (z. B. HDMI-Monitore)
- Ausgabegerät direkt im Feld wechseln
- Knopf zum Zurücksetzen auf 100 %
- Elgato Wave XLR: Drehknopf und Regler laufen mit (gleiche Skala wie der LED-Ring)
- Kein Treiber, keine Installation im System: nutzt die Core-Audio-Abgriffe von macOS. Apps auf 100 % bleiben unberührt, aufgezeichnet wird nichts.

## Installieren
Gebraucht werden macOS 14.4 oder neuer und die kostenlosen Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/alexanderblut/Tonregler.git
cd Tonregler
bash bauen.sh
open ~/Applications/Tonregler.app
```

Beim ersten Verstellen fragt macOS, ob die App den Systemton aufnehmen darf. Das ist nötig, um den Ton einer App zu regeln.

Optional: `bash signatur-einrichten.sh` legt ein eigenes Zertifikat im Schlüsselbund an, damit die Erlaubnis nach einem Neubau erhalten bleibt.

Im Dock: Rechtsklick aufs Symbol → „Optionen“ → „Im Dock behalten“ und „Bei der Anmeldung öffnen“.

## Grenzen
- Getestet nur auf macOS 26 mit Apple Silicon.
- Regelt ganze Apps, keine einzelnen Browser-Tabs.
- Über 100 % werden laute Spitzen begrenzt; der Gewinn ist bei bereits lautem Material klein.
- Nutzt nicht dokumentierte macOS-Funktionen (Berechtigungsabfrage, Zuordnung von Hilfsprozessen). Ein System-Update kann das brechen.
- Die Oberfläche ist auf Deutsch.

---

## English

**For macOS only.** Per-app volume, right from the Dock: click the icon and a panel pops up above it.

### Features
- Volume per app from 0 to 200 %, detents at 50, 100 and 150 %
- Master slider, also for outputs without their own volume control (e.g. HDMI monitors)
- Switch the output device inside the panel
- One-click reset to 100 %
- Elgato Wave XLR: the hardware knob and the slider stay in sync (same scale as the LED ring)
- No driver, nothing installed into the system: uses macOS Core Audio process taps. Apps at 100 % are left untouched, nothing is recorded.

### Install
Requires macOS 14.4 or later and the free Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/alexanderblut/Tonregler.git
cd Tonregler
bash bauen.sh
open ~/Applications/Tonregler.app
```

The first time you change a volume, macOS asks whether the app may record system audio. This is needed to adjust an app's sound.

Optional: `bash signatur-einrichten.sh` creates a personal code-signing certificate in your keychain so the permission survives rebuilds.

Keep it in the Dock: right-click the icon → Options → Keep in Dock and Open at Login.

### Limitations
- Only tested on macOS 26 on Apple Silicon.
- Controls whole apps, not single browser tabs.
- Above 100 % loud peaks are limited, so the gain is small for material that is already loud.
- Relies on undocumented macOS functions (permission check, mapping helper processes). A system update may break this.
- The interface is in German.

## Lizenz / License
[MIT](LICENSE) © Alexander Blut
