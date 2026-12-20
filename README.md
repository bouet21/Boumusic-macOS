# 🎵 Boumusic para macOS (Universal: High Sierra 10.13 → macOS 27)

[![Release](https://img.shields.io/github/v/release/bouet21/Boumusic-macOS?color=00F5D4&label=Versi%C3%B3n%20v1.0.2)](https://github.com/bouet21/Boumusic-macOS/releases/latest)
[![macOS](https://img.shields.io/badge/macOS-10.13%20High%20Sierra%20%E2%86%92%20macOS%2027-7B2CBF)](#)
[![Arch](https://img.shields.io/badge/Universal%20Binary-Intel%20x86__64%20%2B%20Apple%20Silicon%20arm64-00F5D4)](#)

**Boumusic para macOS** es una app **100% nativa en Objective-C + Cocoa (`AppKit` + `AVAudioEngine` + `Accelerate vDSP`)** compilada como **Universal Binary** sin Java, sin Electron y sin runtimes externos, diseñada para funcionar en **cualquier Mac desde macOS High Sierra 10.13 hasta macOS 27** (Intel y Apple Silicon M1/M2/M3/M4).

> 🌐 **Ecosistema Boumusic:** [Boumusic Desktop (Windows/Linux)](https://github.com/bouet21/Boumusic) • [Boumusic Mobile (Android 7–17)](https://github.com/bouet21/Boumusic-mobile) • [Boumusic Lite (iPod touch 2G iOS 4.2.1)](https://github.com/bouet21/Boumusic-ipod)

---

## ✨ Características principales

- **Universal Binary real (`x86_64` min `10.13` + `arm64` min `11.0`):** un único `.dmg` ultraligero (< 1 MB) que corre nativamente en Macs Intel antiguos (High Sierra, Mojave, Catalina, Big Sur...) y en Macs Apple Silicon modernos hasta **macOS 27**.
- **Motor de audio hardware `AVAudioEngine`:** soporta **MP3, M4A/AAC, FLAC, WAV, AIFF, ALAC**, búsqueda instantánea, modo aleatorio, repetir (Off / Todo / Uno), **Sleep Timer** y teclas multimedia del Mac (`MPRemoteCommandCenter` / `MPNowPlayingInfoCenter`).
- **Ecualizador gráfico de 10 bandas (`AVAudioUnitEQ`):** 32 Hz – 16 kHz con 7 presets (*Plano, Bass Boost, Electrónica, Rock, Pop, Vocal, Acústico*) y persistencia automática.
- **Visualizador FFT en tiempo real (24 bandas):** tap PCM pre-volumen con `Accelerate` (`vDSP_fft_zrip`) de 55 Hz a 13.5 kHz que reacciona incluso con el volumen al mínimo.
- **Biblioteca local + Playlists + Arrastrar y Soltar:** escaneo recursivo con lectura de carátulas y etiquetas `AVAsset`, Favoritos, buscador instantáneo, playlists y borrado directo a la Papelera desde el menú contextual / botón `⋯`.
- **Descargador integrado:** pega un enlace de **YouTube**, **Spotify** o escribe `Artista - Canción` (motor nativo sin dependencias + soporte automático de `yt-dlp` si lo tienes instalado).
- **Servidores de música:**
  - **FTP / FTPS** (cliente nativo RFC 959 con PASV, UTF-8, `MLSD` + `LIST` Unix/Windows y soporte FTPS TLS)
  - **Tailscale Funnel / Boumusic Server** (totalmente compatible con `boumusic_server.py`)
  - **Subsonic / Navidrome** (autenticación MD5 + salt nativa)
  - **WebDAV** (`PROPFIND` + descarga directa)
  - **SMB** (montaje nativo en Finder `/Volumes/`)
- **Discord Rich Presence nativo:** conexión directa al socket IPC local de Discord en macOS (`$TMPDIR/discord-ipc-0`) con el Application ID oficial de Boumusic (`1580709355861442592`).

---

## 📲 Instalación en macOS (10.13 → 27)

1. Descarga **`Boumusic-macOS-v1.0.0-Universal.dmg`** (o el `.zip`) desde [Releases](https://github.com/bouet21/Boumusic-macOS/releases/latest).
2. Abre el `.dmg` y arrastra **Boumusic** a la carpeta **Aplicaciones**.
3. **Importante (Gatekeeper de macOS):** al estar firmada ad-hoc (sin certificado de pago de Apple Developer), la primera vez que la abras:
   - Haz **clic derecho** sobre `Boumusic.app` → **Abrir** → **Abrir**, **o** ejecuta una sola vez en Terminal:
     ```bash
     xattr -cr /Applications/Boumusic.app
     ```

---

## 📦 Descargas directas (`v1.0.2`)

Todos los binarios se compilan automáticamente en GitHub Actions (`macOS Universal Binary: x86_64 min 10.13 + arm64 min 11.0`, linker clásico `-ld_classic` y verificación estricta de disponibilidad macOS 10.13):

| Archivo | Uso | Tamaño | SHA-256 |
| :--- | :--- | :---: | :--- |
| [**`Boumusic-macOS-v1.0.2-Universal.dmg`**](https://github.com/bouet21/Boumusic-macOS/releases/download/v1.0.2/Boumusic-macOS-v1.0.2-Universal.dmg) | Instalador recomendado (arrastrar a Aplicaciones) | 792 KB | `897185f0631e7311333f04aa87442d4c5072852fa7722d2bb3300db4ae6f5479` |
| [**`Boumusic-macOS-v1.0.2-Universal.zip`**](https://github.com/bouet21/Boumusic-macOS/releases/download/v1.0.2/Boumusic-macOS-v1.0.2-Universal.zip) | App portable comprimida (`Boumusic.app`) | 503 KB | `5d5cc47fa63582b7e851ced06c18cbcb4b60715e695220c7bb693313004b82bd` |

Verificación de hashes en [`SHA256SUMS.txt`](https://github.com/bouet21/Boumusic-macOS/releases/download/v1.0.2/SHA256SUMS.txt).

---

## 🛠️ Compilar desde código fuente (en macOS)

```bash
bash scripts/run_tests.sh
bash scripts/build_macos.sh
```

Genera `dist/Boumusic-macOS-v1.0.0-Universal.dmg`, `dist/Boumusic-macOS-v1.0.0-Universal.zip` y `dist/SHA256SUMS.txt`.

---

## 📄 Licencia

MIT License.
